#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""triage-discovery.py — first pass over a submitted device-capture file.

MockTab's *Collect Device Data…* flow produces a JSON file that users paste
into a device-support issue.  This tool reads one such file and prints a
Markdown triage report: what the device is, what its HID descriptor already
tells us about coordinate/pressure ranges, an inventory of its reports, how it
compares to the kernel and OpenTabletDriver, and a *draft* registry entry to
start from.

It reads two shapes (see MockTab/Driver/CaptureModels.swift):
  • discovery   — per-report varying/constant byte analysis.  The only shape
                  the app still emits.
  • calibration — guided capture; per-report field roles.  The guided flow was
                  retired, so no new file will have this shape; support stays
                  for captures submitted before then.
The two are told apart by structure, not by captureVersion, since the version
numbers evolve independently of the mode.

Nothing here decides support on its own — the draft entry is a starting point
for human review against real hardware, never a paste-and-ship artifact.

Usage:
    python3 tools/triage-discovery.py path/to/capture.json
    python3 tools/triage-discovery.py capture.json --no-upstream   # skip kernel/OTD
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path
from typing import Optional

import registry_lib as rl

# HID usage constants (Generic Desktop page 0x01, Digitizer page 0x0D).
UP_GENERIC_DESKTOP = 0x01
UP_DIGITIZER = 0x0D
USAGE_X = 0x30
USAGE_Y = 0x31
USAGE_TIP_PRESSURE = 0x30  # on the digitizer page

# Rough (reportID, length) → decoder-family hints.  Deliberately loose: a match
# is a lead to check against the decoder source, not a decision.  Lengths are
# the common ones seen in captures; None length means "any length with this ID".
DECODER_HINTS = [
    (0x10, None, "intuosV2 (pen position + pressure)"),
    (0x11, None, "intuosV2 (express keys / aux)"),
    (0x02, 10, "graphire / bamboo (pen)"),
    (0x02, None, "bamboo / vendor pen report"),
    (0x03, None, "bamboo (button / aux)"),
    (0x0F, None, "intuos3 (aux)"),
    (0x06, None, "intuos3 (pen)"),
    (0x21, None, "intuosV1/V2 touch (finger contacts)"),
    (0x0D, None, "intuosV1 (pen)"),
]


class TriageError(Exception):
    """A capture that cannot be triaged at all (unreadable / wrong shape)."""


# ── Loading and classification ───────────────────────────────────────────────

def load(path: Path) -> dict:
    try:
        text = path.read_text(encoding="utf-8")
    except FileNotFoundError:
        raise TriageError(f"no such file: {path}")
    # Submissions are often pasted with surrounding prose, a leading date, or a
    # ```json fence.  Decode the first JSON object in the file rather than
    # insisting the whole file be pure JSON.
    start = text.find("{")
    if start == -1:
        raise TriageError("no JSON object found in file")
    try:
        obj, _end = json.JSONDecoder().raw_decode(text[start:])
    except json.JSONDecodeError as e:
        raise TriageError(f"not valid JSON: {e}")
    if not isinstance(obj, dict):
        raise TriageError("top-level JSON is not an object")
    return obj


def classify(doc: dict) -> str:
    """Return 'discovery' or 'calibration' from structure, not version number."""
    if doc.get("mode") == "discovery":
        return "discovery"
    reports = doc.get("reports")
    if isinstance(reports, dict) and reports:
        sample = next(iter(reports.values()))
        if isinstance(sample, dict):
            if "varyingBytes" in sample:
                return "discovery"
            if "fields" in sample or "sampleAction" in sample:
                return "calibration"
    # Fall back to the version convention only as a last resort.
    return "discovery" if doc.get("captureVersion", 0) >= 3 else "calibration"


# ── Validation ────────────────────────────────────────────────────────────────

def parse_hex_id(raw) -> Optional[int]:
    if raw is None:
        return None
    try:
        return int(str(raw), 16) if str(raw).lower().startswith("0x") else int(str(raw))
    except ValueError:
        return None


def validate(doc: dict, kind: str) -> list[str]:
    """Return a list of human-readable problems ([] means clean)."""
    problems: list[str] = []
    dev = doc.get("deviceInfo")
    if not isinstance(dev, dict):
        problems.append("missing `deviceInfo` object")
        return problems  # nothing else is checkable

    vid = parse_hex_id(dev.get("vendorID"))
    pid = parse_hex_id(dev.get("productID"))
    if vid is None:
        problems.append(f"vendorID not parseable: {dev.get('vendorID')!r}")
    if pid is None:
        problems.append(f"productID not parseable: {dev.get('productID')!r}")
    elif pid == 0:
        problems.append("productID is 0x0000 — the device was not identified; "
                        "capture is not usable for a registry entry")
    if not dev.get("name"):
        problems.append("deviceInfo.name is empty")
    # captureVersion >= 7 records every interface, and the top-level block is
    # only the primary one's.  A tablet whose pen interface stays silent
    # pending a mode-switch write, while a secondary interface streams touch
    # data, is a usable capture with an empty top level — flagging it as
    # empty would condemn the exact file the multi-interface capture exists
    # to produce.
    if not doc.get("reports") and not any(
            isinstance(i, dict) and i.get("reports")
            for i in (doc.get("interfaces") or [])):
        problems.append("no `reports` captured")

    # Privacy: older captures may still carry a serial.  Flag it so it can be
    # scrubbed before the file is committed anywhere in the repo.
    if dev.get("serialNumber"):
        problems.append("SERIAL PRESENT — `deviceInfo.serialNumber` is set; "
                        "scrub it before committing this file (current app "
                        "builds no longer emit it)")
    return problems


# ── Descriptor-derived specifications ─────────────────────────────────────────

def descriptor_fields(doc: dict) -> list[tuple[str, dict]]:
    """Flatten the parsed HID descriptor to (report_key, field) pairs."""
    out = []
    desc = doc.get("hidReportDescriptor") or {}
    for rkey, rep in (desc.get("reports") or {}).items():
        for f in rep.get("fields", []) or []:
            out.append((rkey, f))
    return out


def find_axis(fields: list[tuple[str, dict]], usage_page: int,
              usage: int) -> Optional[dict]:
    for _rkey, f in fields:
        if f.get("usagePage") == usage_page and f.get("usage") == usage:
            return f
    return None


def physical_mm(field: Optional[dict]) -> Optional[float]:
    """Best-effort physical extent in mm from physicalMax + unitExponent.

    HID length units are centimeters; unitExponent scales the reported value by
    10**exp.  Returns None when the fields needed aren't present or the unit is
    not a length.  This is advisory — declared physical extents are frequently
    wrong, which is why the byte-level analysis exists to cross-check.
    """
    if not field:
        return None
    phys = field.get("physicalMax")
    if not phys:
        return None
    exp = field.get("unitExponent", 0) or 0
    # unitExponent is a 4-bit signed nibble in HID; values 8..15 are -8..-1.
    if exp > 7:
        exp -= 16
    cm = phys * (10 ** exp)
    mm = cm * 10.0
    # Guard against nonsense (e.g. unit not actually length): a tablet is
    # between ~1 cm and ~1.5 m on a side.
    return mm if 5.0 <= mm <= 1500.0 else None


def descriptor_section(doc: dict) -> list[str]:
    fields = descriptor_fields(doc)
    lines = ["## Descriptor-derived specifications", ""]
    if not fields:
        lines += ["_No parsed HID report descriptor in this capture "
                  "(pre-v3 file, or the device did not expose one)._", ""]
        return lines

    x = find_axis(fields, UP_GENERIC_DESKTOP, USAGE_X)
    y = find_axis(fields, UP_GENERIC_DESKTOP, USAGE_Y)
    p = find_axis(fields, UP_DIGITIZER, USAGE_TIP_PRESSURE)

    if not any((x, y, p)):
        lines += ["The descriptor is **opaque** — every field is on a "
                  "vendor-defined page or uses undefined usage codes. No "
                  "coordinate or pressure ranges can be read from it; rely on "
                  "the byte analysis and upstream sources below.", ""]
        return lines

    def row(label, f, mm=None):
        if not f:
            return f"| {label} | — | — | not in descriptor |"
        extra = f"{mm:.0f} mm" if mm else ""
        return (f"| {label} | {f.get('logicalMax')} | "
                f"{f.get('physicalMax', '')} | {extra} |")

    lines += [
        "| Axis | logicalMax (→ registry) | physicalMax | physical size |",
        "|------|------------------------:|------------:|---------------|",
        row("X (maxX)", x, physical_mm(x)),
        row("Y (maxY)", y, physical_mm(y)),
        row("Pressure (maxPressure)", p),
        "",
        "`logicalMax` values map straight onto the registry's `maxX` / `maxY` / "
        "`maxPressure`. Physical size is advisory — verify against the model's "
        "spec sheet.", "",
    ]
    return lines


# ── Report inventory ──────────────────────────────────────────────────────────

def guess_family(report_id: int, length: Optional[int]) -> Optional[str]:
    for rid, rlen, name in DECODER_HINTS:
        if rid == report_id and (rlen is None or rlen == length):
            return name
    return None


def report_inventory(doc: dict, kind: str) -> list[str]:
    lines = ["## Report inventory", ""]
    reports = doc.get("reports") or {}
    if not reports:
        lines += ["_none_", ""]
        return lines

    lines += ["| Report | len | samples | varying bytes | likely decoder |",
              "|--------|----:|--------:|---------------|----------------|"]
    varied_length = []
    for key in sorted(reports, key=lambda k: parse_hex_id(k) or 0):
        rep = reports[key]
        rid = rep.get("reportID", parse_hex_id(key))
        length = rep.get("length")
        if kind == "discovery":
            samples = rep.get("sampleCount", "")
            varying = rep.get("varyingBytes", [])
            varying_str = ", ".join(str(b) for b in varying) if varying else "—"
            # captureVersion >= 5 reports length variation instead of silently
            # analysing only the first sample's worth of bytes.
            if rep.get("lengthVaried"):
                length = f"{length}–{rep.get('maxLength', length)}"
                varied_length.append(key)
        else:
            samples = ""
            fields = rep.get("fields") or {}
            varying_str = ", ".join(sorted(fields)) if fields else "—"
        fam = guess_family(rid, length) or "—"
        lines.append(f"| {key} | {length} | {samples} | {varying_str} | {fam} |")
    lines.append("")
    if varied_length:
        lines.append("Reports with a length range (" + ", ".join(varied_length) +
                     ") arrived at more than one size; their `optionalBytes` "
                     "were present in only some samples and are neither "
                     "constant nor varying.")
        lines.append("")
    lines.append("Decoder guesses match on (report ID, length) only — confirm "
                 "against the matching file in "
                 "`TabletKit/Sources/TabletKit/Decoders/` before trusting one.")
    lines.append("")
    return lines


def byte_ranges_section(doc: dict, kind: str) -> list[str]:
    """Per-byte observed ranges — the strongest hint at what a byte carries.

    Only emitted for captureVersion >= 5, which added `byteStats`.  A byte that
    swept 0–255 is a pressure or coordinate low byte; one that only ever took
    two values is a flag field.  Earlier captures listed a *truncated, sorted*
    sample of values, so their apparent maximum was meaningless.
    """
    if kind != "discovery":
        return []
    reports = doc.get("reports") or {}
    rows = []
    for key in sorted(reports, key=lambda k: parse_hex_id(k) or 0):
        stats = reports[key].get("byteStats") or {}
        for idx in sorted(stats, key=lambda i: int(i)):
            st = stats[idx]
            if not isinstance(st, dict):
                continue
            rows.append((key, int(idx), st.get("min"), st.get("max"),
                         st.get("distinctCount")))
    if not rows:
        return []

    lines = ["## Observed byte ranges", ""]
    lines += ["| Report | byte | min | max | distinct |",
              "|--------|-----:|----:|----:|---------:|"]
    for key, idx, lo, hi, n in rows:
        lines.append(f"| {key} | {idx} | {lo} | {hi} | {n} |")
    lines.append("")
    lines.append("A byte reaching 255 with many distinct values is a likely "
                 "pressure/coordinate byte; two or three distinct values "
                 "suggests a button or flag field.")
    lines.append("")
    return lines


def discriminated_byte_ranges_section(doc: dict, kind: str) -> list[str]:
    """Byte ranges re-split by byte 1 — captureVersion >= 6's
    `byteStatsByDiscriminator`.

    The section above aggregates every sample of a report ID into one
    histogram per byte position. If that report ID actually carries more than
    one packet shape sharing one ID and length — an ordinary coordinate
    report and a tool-change/aux report, on the Wacom IntuosV1 family and
    similar protocols — the aggregate range for a coordinate byte can look
    far wider than the pen's real travel, because a handful of tool-change
    samples (carrying serial/type bytes at the same positions) got folded in
    with thousands of real position samples. This reads the app's own
    pre-split buckets instead of re-deriving anything: each bucket is every
    sample where byte 1 held one particular value, so a genuine coordinate
    sweep and a tool-change packet's fixed fields no longer share a row.

    Present only when the app judged byte 1 to behave like a status/type
    field (2 to 16 distinct values); absent for a report where byte 1 never
    varied, or varied too much to be a plausible discriminator — see
    `CaptureEngine.discriminatorMaxDistinct`.
    """
    if kind != "discovery":
        return []
    reports = doc.get("reports") or {}
    lines = []
    for key in sorted(reports, key=lambda k: parse_hex_id(k) or 0):
        by_disc = reports[key].get("byteStatsByDiscriminator") or {}
        if not by_disc:
            continue
        lines.append(f"## Byte ranges by packet type — report {key}")
        lines.append("")
        lines.append(
            "Byte 1 (the byte right after the report ID) took "
            f"{len(by_disc)} distinct values across this report's samples — "
            "plausibly a packet-type/status field, not more coordinate data. "
            "Each row below is the byte ranges for samples sharing one byte-1 "
            "value; compare against the un-split ranges above.")
        lines.append("")
        lines.append("| Byte 1 | samples | byte | min | max | distinct |")
        lines.append("|-------:|--------:|-----:|----:|----:|---------:|")
        for disc in sorted(by_disc):
            bucket = by_disc[disc]
            n = bucket.get("sampleCount")
            stats = bucket.get("byteStats") or {}
            for idx in sorted(stats, key=lambda i: int(i)):
                st = stats[idx]
                lines.append(
                    f"| 0x{disc} | {n} | {idx} | {st.get('min')} | "
                    f"{st.get('max')} | {st.get('distinctCount')} |")
        lines.append("")
    return lines


def arrival_gaps_section(doc: dict, kind: str) -> list[str]:
    """Inter-arrival gap histogram per report ID — captureVersion >= 14's
    `arrivalGaps`.

    Everything else in a capture describes what a report *contained*. This
    describes when it arrived. The reason it exists: a Bluetooth tablet whose
    touch stream stalls for a few hundred ms right before a finger lifts
    starves the momentum path, so a two-finger scroll doesn't coast — and
    nothing about report contents shows it. The bucket row shows the shape
    (one high-bucket count = a clean dropout; a spread across the middle =
    gradual thinning). The longest-gaps row shows where in the session the
    big gaps fell.
    """
    if kind != "discovery":
        return []
    reports = doc.get("reports") or {}
    blocks = []
    for key in sorted(reports, key=lambda k: parse_hex_id(k) or 0):
        gaps = reports[key].get("arrivalGaps") or {}
        edges = gaps.get("bucketEdgesMs") or []
        buckets = gaps.get("buckets") or []
        if not edges or not buckets:
            continue
        labels = ([f"<{edges[0]:g}"]
                  + [f"{edges[i]:g}–{edges[i + 1]:g}" for i in range(len(edges) - 1)]
                  + [f"≥{edges[-1]:g}"])

        def row(bkts):
            return " | ".join(f"{lab}: {n}" for lab, n in zip(labels, bkts) if n)

        blocks.append(f"## Report {key} arrival gaps (ms)")
        blocks.append("")
        blocks.append(row(buckets) or "_all gaps below the smallest bucket edge_")
        blocks.append("")
        in_g = gaps.get("inGestureBuckets")
        idle = gaps.get("idleBuckets")
        if in_g is not None or idle is not None:
            blocks.append(f"- **contact down at both ends** (mid-gesture stall): "
                          f"{row(in_g) if in_g else '_none_'}")
            blocks.append(f"- **contact off at one/both ends** (idle or lift boundary): "
                          f"{row(idle) if idle else '_none_'}")
            blocks.append("")
        longest = gaps.get("longestGaps") or []
        if longest:
            blocks.append("| longest gap (ms) | ended at session +ms |")
            blocks.append("|-----------------:|---------------------:|")
            for g in longest:
                ms, at = g.get("ms"), g.get("endedAtSessionMs")
                if ms is not None and at is not None:
                    blocks.append(f"| {ms:.1f} | {at:.0f} |")
            blocks.append("")
    return blocks


def tool_codes_section(doc: dict) -> list[str]:
    """Wacom tool codes seen during collection, when the capture recorded any."""
    codes = doc.get("observedToolCodes")
    if not codes:
        return []
    lines = ["## Tools observed", "", ", ".join(f"`{c}`" for c in codes), ""]
    if any(str(c).lower() == "0x080a" for c in codes):
        lines += ["The eraser tool code (`0x080A`) appeared, so this device "
                  "reports the eraser as a distinct tool.", ""]
    return lines


def touch_pipeline_section(doc: dict) -> list[str]:
    """Where decoded touch contacts died inside the app.

    captureVersion >= 8.  A capture used to record only what the device sent,
    which answers nothing when well-formed contacts arrive and produce no
    visible response.  These two blocks localize that to one stage without
    another round trip to the reporter.
    """
    pipe = doc.get("touchPipeline")
    settings = doc.get("touchSettings")
    if not pipe and not settings:
        return []

    lines = ["## Touch pipeline", ""]

    if settings:
        area = (f"x={settings.get('areaX')} y={settings.get('areaY')} "
                f"w={settings.get('areaWidth')} h={settings.get('areaHeight')}")
        lines += [
            "| Setting | Value |",
            "|---|---|",
            f"| Enable Finger Touch | **{settings.get('touchEnabled')}** |",
            f"| Tap to Click | {settings.get('tapToClick')} |",
            f"| Two-Finger Scroll | {settings.get('twoFingerScroll')} |",
            f"| Pinch Zoom | {settings.get('pinchZoom')} |",
            f"| Sensitivity | {settings.get('sensitivity')} |",
        ]
        # captureVersion >= 11. A silent defaults-only knob: 0 means the onset
        # window is off, which makes "a palm moved the cursor" expected.
        onset_ms = settings.get("touchOnsetDelayMs")
        if onset_ms is not None:
            lines.append(f"| Touch onset delay (ms) | {onset_ms} |")
        lines += [
            f"| Touch area | {area} |",
            "",
        ]

    if not pipe:
        return lines

    decoded = pipe.get("framesDecoded", 0)
    contacts = pipe.get("contactsDecoded", 0)
    tracked = pipe.get("framesTracked", 0)
    intents = sum(pipe.get(k, 0) for k in
                  ("pointerMoves", "scrolls", "zooms", "rotates", "taps"))
    lines += [
        "| Stage | Count |",
        "|---|---:|",
        f"| Frames decoded | {decoded} |",
        f"| Contacts decoded | {contacts} |",
        f"| Dropped: touch disabled | {pipe.get('framesTouchDisabled', 0)} |",
        f"| Dropped: no injection snapshot | {pipe.get('framesNoSnapshot', 0)} |",
        f"| Dropped: pen arbitration | {pipe.get('framesPenBusy', 0)} |",
        f"| Dropped: palm filter (contacts) | {pipe.get('contactsPalmRejected', 0)} |",
        f"| Dropped: outside touch area (contacts) | {pipe.get('contactsOffArea', 0)} |",
        f"| Frames reaching gesture tracker | {tracked} |",
        f"| Intents posted | {intents} |",
        "",
    ]

    # Observed coordinate extents vs the registry ceilings. Touch pointer
    # motion is relative and scaled by coordinate/touchMax, so a ceiling above
    # the reachable range shrinks every gesture by that ratio — invisible in
    # the stage counts above, which all look healthy while the cursor falls
    # short of the screen edge.
    lo_x, hi_x = pipe.get("observedMinX"), pipe.get("observedMaxX")
    lo_y, hi_y = pipe.get("observedMinY"), pipe.get("observedMaxY")
    if hi_x is not None and hi_y is not None:
        lines += [
            "",
            "### Observed coordinate range",
            "",
            "| Axis | Min | Max |",
            "|---|---:|---:|",
            f"| X | {lo_x} | {hi_x} |",
            f"| Y | {lo_y} | {hi_y} |",
            "",
            "Compare each max against the registry's `touchMaxX`/`touchMaxY`. "
            "**Only meaningful if the capture traced all four edges** — an "
            "under-swept axis reads low for a reason that has nothing to do "
            "with the sensor.",
            "",
        ]

    # captureVersion >= 11. A slow full-surface swipe that dips below the
    # sensor's contact threshold re-lands as a new sequence and re-pays the
    # onset delay — the "swipe covers only part of the screen" report. A high
    # re-armed fraction next to a large single-contact drag is that pattern.
    entered = pipe.get("onsetWindowsEntered", 0)
    rearmed = pipe.get("onsetWindowsReArmedWithin", 0)
    longest_drag = pipe.get("longestSingleContactDragMs", 0)
    if entered:
        lines += [
            "",
            "### Onset windows",
            "",
            "| Metric | Count |",
            "|---|---:|",
            f"| Sequences (onset windows entered) | {entered} |",
            f"| Re-armed within 250 ms of a teardown | {rearmed} |",
            f"| Longest single-contact drag (ms) | {longest_drag} |",
            "",
        ]
        if rearmed and entered and rearmed / entered >= 0.3:
            lines.append(
                f"**Note:** {rearmed}/{entered} sequences re-armed quickly — a "
                "single drag is being chopped into segments, each re-paying the "
                "onset delay. Expected to feel like the cursor falling short on a "
                "slow full-surface swipe.")
            lines.append("")

    # captureVersion >= 12. The per-component tallies can't distinguish one
    # sequence running pinch and rotate together from two separate
    # single-component sequences; these two can. Late joins are components that
    # opened after the sequence had already committed.
    pinch = pipe.get("twoFingerResolvedPinch", 0)
    rot = pipe.get("twoFingerResolvedRotate", 0)
    both = pipe.get("twoFingerResolvedBoth", 0)
    late = pipe.get("twoFingerLateJoins", 0)
    if pinch or rot:
        lines += [
            "",
            "### Two-finger gesture resolution",
            "",
            "| Metric | Count |",
            "|---|---:|",
            f"| Sequences resolving to pan | {pipe.get('twoFingerResolvedPan', 0)} |",
            f"| Sequences with a pinch component | {pinch} |",
            f"| Sequences with a rotate component | {rot} |",
        ]
        # The concurrency counters land in v12. On an older file they are
        # simply absent, and a missing count is not a zero — reporting "never
        # together" from a v11 capture would be inventing a finding.
        if doc.get("captureVersion", 0) >= 12:
            lines += [
                f"| Sequences running both at once | {both} |",
                f"| Components joining after commit | {late} |",
                "",
            ]
            if both == 0 and pinch and rot:
                lines.append(
                    "**Note:** pinch and rotate each fired, but never together in "
                    "one sequence — the user has to lift and restart to switch "
                    "between them. On a trackpad the two are continuous and "
                    "concurrent.")
                lines.append("")
        else:
            lines += [
                "",
                "*(Pre-v12 capture: whether any single sequence ran pinch and "
                "rotate together isn't recorded, so the two tallies above can't "
                "be read as concurrent or exclusive.)*",
                "",
            ]

    # The verdict line. Each branch names one stage, in pipeline order, so the
    # first thing that went wrong is the thing reported.
    if decoded == 0:
        lines.append("**Verdict:** the decoder produced no touch frames at all. "
                     "The problem is at or above decode \u2014 check that the touch "
                     "interface is registered and that its report reaches the "
                     "right decoder.")
    elif pipe.get("framesTouchDisabled", 0) >= decoded:
        lines.append("**Verdict:** every frame was dropped because "
                     "**Enable Finger Touch is off**. Not a defect \u2014 the "
                     "setting needs turning on.")
    elif pipe.get("framesPenBusy", 0) >= decoded:
        lines.append("**Verdict:** every frame was dropped by **pen arbitration** "
                     "(`InputInjector.touchPenConfirmedBusy`). If the pen was not "
                     "in use, proximity is latching or thrashing on the pen "
                     "interface \u2014 check `penProximityEnters`/`Exits` against a "
                     "healthy device's rate.")
    elif pipe.get("contactsOffArea", 0) >= contacts and contacts:
        lines.append("**Verdict:** every contact projected **outside the touch "
                     "area**. Either the crop rect excludes where fingers "
                     "landed, or the registry's `touchMaxX`/`touchMaxY` are "
                     "wrong for this device.")
    elif tracked and not intents:
        lines.append("**Verdict:** contacts reached the gesture tracker but it "
                     "committed to no gesture. The fault is in "
                     "`TouchStateTracker`, not in decode or arbitration.")
    elif intents:
        lines.append(f"**Verdict:** the pipeline posted {intents} intents \u2014 "
                     "touch injection ran. A reported failure is downstream of "
                     "MockTab (event routing, or the target app).")
    lines.append("")
    return lines


def bluetooth_link_section(doc: dict) -> list[str]:
    """RSSI/link-quality summary for a Bluetooth capture. captureVersion >= 13;
    absent entirely on USB or when the address guess never resolved a paired
    device — either is normal, not a decode problem, so this renders nothing
    rather than a block of blanks."""
    link = doc.get("bluetoothLink")
    if not link:
        return []
    lines = ["", "### Bluetooth signal", ""]
    if link.get("addressLikelyWrong"):
        lines += [
            "**Warning:** the address used to find this device disagreed with "
            "its own connection state at least once during the session — the "
            "numbers below may describe the wrong device entirely. Treat them "
            "as unreliable rather than correcting for them.",
            "",
        ]
    lines += ["| Metric | Value |", "|---|---:|"]
    # Captures before version 26 carry the address.
    if "addressCandidate" in link:
        lines.append(f"| Address used (best-effort match) | `{link['addressCandidate']}` |")
    lines += [
        f"| Samples | {link.get('sampleCount', 0)} |",
        f"| Samples where the device read as disconnected | {link.get('disconnectedSampleCount', 0)} |",
    ]
    rssi_avg = link.get("rssiAvg")
    if rssi_avg is not None:
        lines.append(
            f"| RSSI (golden-range, min/avg/max) | {link.get('rssiMin')} / "
            f"{rssi_avg:.1f} / {link.get('rssiMax')} |")
    raw_avg = link.get("rawRSSIAvg")
    if raw_avg is not None:
        lines.append(
            f"| Raw RSSI (min/avg/max) | {link.get('rawRSSIMin')} / "
            f"{raw_avg:.1f} / {link.get('rawRSSIMax')} |")
    lines.append("")
    lines.append(
        "RSSI near 0 is close to the controller's target range; strongly "
        "negative values mean a weak link. A weak or fluctuating signal here "
        "alongside choppy cursor motion points at range/interference rather "
        "than the pacing or batching logic.")
    lines.append("")
    return lines


# ── Upstream cross-reference ──────────────────────────────────────────────────

def secondary_interfaces_section(doc: dict, kind: str) -> list[str]:
    """Per-interface analysis for captures that recorded more than one.

    captureVersion >= 7.  A tablet whose pen and touch data arrive on separate
    HID interfaces is recorded on all of them at once; the primary interface's
    data is what every section above already read, out of the top-level
    `reports`.  This runs the same inventory and byte-range passes over each of
    the others, since the interface holding the undecoded traffic is routinely
    not the primary one — that is the entire reason the capture covers both.

    An interface that recorded nothing is called out rather than skipped: a
    listened-to interface that stayed silent for the whole session is what a
    device sitting in a reduced boot mode looks like, and it points at a
    mode-switch write rather than at a decoding problem.
    """
    interfaces = doc.get("interfaces")
    if not isinstance(interfaces, list) or len(interfaces) < 2:
        return []

    lines = ["## Interfaces", "",
             "This capture covers more than one HID interface. The sections "
             "above describe the primary one.", ""]
    for iface in interfaces:
        if not isinstance(iface, dict):
            continue
        role = "primary" if iface.get("isPrimary") else "secondary"
        label = (f"usage page `{iface.get('usagePage', '?')}` "
                 f"usage `{iface.get('usage', '?')}`")
        count = iface.get("sampleCount", 0)
        # From captureVersion 33 the primary's reports sit only at the top level.
        reports = iface.get("reports")
        if reports is None and iface.get("isPrimary"):
            reports = doc.get("reports")
        lines.append(f"- {label} ({role}) — {count} events, "
                     f"{len(reports or {})} report IDs")
    lines.append("")

    for iface in interfaces:
        if not isinstance(iface, dict) or iface.get("isPrimary"):
            continue
        label = (f"usage page `{iface.get('usagePage', '?')}` "
                 f"usage `{iface.get('usage', '?')}`")
        lines += [f"### Secondary interface — {label}", ""]
        if not iface.get("reports"):
            lines += ["- ⚠ recorded nothing for the whole session. The driver "
                      "was listening, so this is the device staying silent — "
                      "consistent with an interface that needs a mode-switch "
                      "feature write before it reports.", ""]
            continue
        # Same passes as the primary, over this interface's own reports and
        # its own descriptor — `descriptorReadable` in these summaries was
        # judged against that descriptor, not the primary's.
        sub = {
            "mode": doc.get("mode"),
            "captureVersion": doc.get("captureVersion"),
            "reports": iface.get("reports"),
            "hidReportDescriptor": iface.get("hidReportDescriptor"),
        }
        lines += report_inventory(sub, kind)
        lines += byte_ranges_section(sub, kind)
        lines += discriminated_byte_ranges_section(sub, kind)
    return lines


def upstream_section(pid: Optional[int]) -> list[str]:
    lines = ["## Upstream cross-reference", ""]
    if pid is None:
        lines += ["_no PID to look up_", ""]
        return lines
    try:
        kernel = rl.parse_kernel()
    except FileNotFoundError:
        kernel = None
    try:
        otd = rl.parse_otd()
    except (FileNotFoundError, ValueError):
        otd = None

    if kernel is None and otd is None:
        lines += ["_upstream clones not present "
                  "— run with them checked out for kernel/OTD comparison._", ""]
        return lines

    k = (kernel or {}).get(pid)
    o = (otd or {}).get(pid)
    lines += ["| Source | name | maxX | maxY | maxPressure |",
              "|--------|------|-----:|-----:|------------:|"]
    if k:
        lines.append(f"| kernel | {k['name']} | {k['maxX']} | {k['maxY']} | "
                     f"{k['maxPressure']} |")
    if o:
        lines.append(f"| OTD | {o['name']} | {o['maxX']} | {o['maxY']} | "
                     f"{o['maxP']} |")
    if not k and not o:
        lines.append("| — | not found in kernel or OTD | | | |")
    lines.append("")
    return lines


# ── Draft registry entry ──────────────────────────────────────────────────────

def draft_entry(doc: dict, pid: Optional[int]) -> list[str]:
    lines = ["## Draft registry entry", ""]
    if pid is None or pid == 0:
        lines += ["_no usable PID — cannot draft an entry_", ""]
        return lines

    fields = descriptor_fields(doc)
    x = find_axis(fields, UP_GENERIC_DESKTOP, USAGE_X)
    y = find_axis(fields, UP_GENERIC_DESKTOP, USAGE_Y)
    p = find_axis(fields, UP_DIGITIZER, USAGE_TIP_PRESSURE)

    kernel = None
    try:
        kernel = rl.parse_kernel().get(pid)
    except FileNotFoundError:
        pass
    otd = None
    try:
        otd = rl.parse_otd().get(pid)
    except (FileNotFoundError, ValueError):
        pass

    warnings: list[str] = []

    def pick(desc_field, kernel_key, otd_key, label):
        # Precedence follows the project convention (see Extending-Support.md):
        # the Linux kernel is most authoritative, then OTD, and the device's own
        # descriptor last — many tablets also expose a low-resolution generic
        # digitizer whose declared ranges are nothing like the real ones.
        desc_val = desc_field.get("logicalMax") if desc_field else None
        chosen = None
        if kernel and kernel.get(kernel_key):
            chosen = kernel[kernel_key]
        elif otd and otd.get(otd_key):
            chosen = otd[otd_key]
        elif desc_val:
            chosen = desc_val
        else:
            chosen = 0
        # Flag the generic-digitizer-fallback signature so a reviewer doesn't
        # trust a descriptor number that upstream contradicts.
        if desc_val and chosen and abs(desc_val - chosen) > max(1, chosen * 0.1):
            warnings.append(
                f"{label}: descriptor says {desc_val} but upstream says {chosen} "
                f"— descriptor likely a generic-digitizer fallback; using {chosen}.")
        return chosen

    max_x = pick(x, "maxX", "maxX", "maxX")
    max_y = pick(y, "maxY", "maxY", "maxY")
    max_p = pick(p, "maxPressure", "maxP", "maxPressure")
    name = doc.get("deviceInfo", {}).get("name", "Unknown")
    captured = (doc.get("capturedAt") or "")[:10]

    for w in warnings:
        lines.append(f"- ⚠ {w}")
    if warnings:
        lines.append("")

    lines += [
        "```swift",
        "        .init(",
        f'            productID: 0x{pid:04X}, name: {rl.swift_string(name)},'
        f'  // ⚠ from submitted capture {captured}',
        f"            format: .REVIEW, maxX: {max_x}, maxY: {max_y}, "
        f"maxPressure: {max_p},",
        "            buttonCount: 0, hasTouchRing: false, hasEraser: false,",
        "            seizeUSB: false, initSteps: [.featureReport([0x02, 0x02])],",
        "            confidence: .reported),",
        "```",
        "",
        "`parser` is left as `.REVIEW` on purpose — the report inventory above "
        "suggests a family, but the decoder must be confirmed against real "
        "hardware. Fill in button count, touch, and eraser from the capture and "
        "the model's spec sheet. See `TabletKit/Extending-Support.md`.",
        "",
    ]
    return lines


# ── Report assembly ───────────────────────────────────────────────────────────

def build_report(doc: dict, path: Path, do_upstream: bool) -> str:
    kind = classify(doc)
    dev = doc.get("deviceInfo", {})
    vid = parse_hex_id(dev.get("vendorID"))
    pid = parse_hex_id(dev.get("productID"))
    problems = validate(doc, kind)

    lines = [
        f"# Capture triage — {dev.get('name', '(unnamed)')}",
        "",
        f"- File: `{path.name}`",
        f"- Kind: **{kind}** (captureVersion {doc.get('captureVersion', '?')})",
        f"- VID/PID: `{dev.get('vendorID')}` / `{dev.get('productID')}`",
        f"- Transport: {dev.get('transport', 'unknown')}",
        "",
        "## Validation",
        "",
    ]
    if problems:
        lines += [f"- ⚠ {p}" for p in problems] + [""]
    else:
        lines += ["- ✓ no problems found", ""]

    # Identity vs our own registries.
    lines += ["## Identity", ""]
    if pid is not None:
        wac = rl.resolve_spec(rl.parse_registry(), pid) if vid == rl.WACOM_VID else None
        if wac:
            lines.append(f"- Already in the Wacom registry as **{wac['name']}** "
                         f"(line {wac['line']}, confidence `{wac['confidence']}`). "
                         f"This capture may confirm or correct it.")
        elif vid == rl.WACOM_VID:
            lines.append("- Wacom VID, **not** in the registry — a genuine new "
                         "entry candidate.")
        else:
            lines.append(f"- Non-Wacom VID `0x{vid:04X}` — check "
                         "`VendorDeviceRegistry` for recognition-only coverage; "
                         "decoding a new vendor is a larger effort than a "
                         "registry entry.")
    lines.append("")

    lines += descriptor_section(doc)
    lines += report_inventory(doc, kind)
    lines += byte_ranges_section(doc, kind)
    lines += discriminated_byte_ranges_section(doc, kind)
    lines += arrival_gaps_section(doc, kind)
    lines += tool_codes_section(doc)
    lines += secondary_interfaces_section(doc, kind)
    lines += touch_pipeline_section(doc)
    lines += bluetooth_link_section(doc)
    if do_upstream:
        lines += upstream_section(pid)
    lines += draft_entry(doc, pid)
    return "\n".join(lines)


def main() -> int:
    ap = argparse.ArgumentParser(
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("capture", type=Path, help="path to a capture JSON file")
    ap.add_argument("--no-upstream", action="store_true",
                    help="skip the kernel/OTD cross-reference")
    args = ap.parse_args()

    try:
        doc = load(args.capture)
        report = build_report(doc, args.capture, do_upstream=not args.no_upstream)
    except TriageError as e:
        print(f"triage failed: {e}", file=sys.stderr)
        return 2

    print(report)
    return 0


if __name__ == "__main__":
    sys.exit(main())
