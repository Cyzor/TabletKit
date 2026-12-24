#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Writes the synthetic PTH-860 misread traces in Tests/Fixtures/Traces.

An Intuos Pro sometimes reports a pen's serial, or its tool code, with some
1-bits read as 0, in frames it marks as good. These traces play those cases
through the decoder, over USB (report 0x10) and Bluetooth (0x80 containers).
Every frame is made up, the serials are plain bit patterns, and the
interfaces carry no report descriptor.

Sessions, each one pen entering, moving, and leaving:
  0  Pro Pen 2 A, stroke          clean, so the decoder knows A
  1  Pro Pen 2 A, hover           entry frame misread
  2  Pro Pen 2 A, stroke          every frame misread
  3  Pro Pen 2 A, stroke          one tip-down frame misread
  4  Pro Pen 2 B, stroke          another pen of the same model
  5  Art Pen, stroke with twist   clean
  6  Art Pen, stroke with twist   every frame's tool code misread
  7  Pro Pen 2 A, hover           clean

Usage: python3 -I make-pth860-misreads.py <output directory>
"""
import json
import os
import sys

VENDOR = 0x056A
PRO_PEN_2, ART_PEN = 0x0842, 0x0804
PEN_A, PEN_B, ART = 0x5A5A5A5A, 0x3C3C3C3C, 0x0F0F0F0F
FRAME_NS = 5_000_000  # 200 reports a second
GAP_NS = 400_000_000  # between sessions

# (pen serial, tool code, stroke?, misread)
# misread: None, ("entry", serial), ("all", serial), ("tip", serial),
# or ("code", tool code)
SESSIONS = [
    (PEN_A, PRO_PEN_2, True, None),
    (PEN_A, PRO_PEN_2, False, ("entry", 0x5A5A5A00)),
    (PEN_A, PRO_PEN_2, True, ("all", 0x1A5A5A5A)),
    (PEN_A, PRO_PEN_2, True, ("tip", 0x5A005A5A)),
    (PEN_B, PRO_PEN_2, True, None),
    (ART, ART_PEN, True, None),
    (ART, ART_PEN, True, ("code", 0x0800)),
    (PEN_A, PRO_PEN_2, False, None),
]

for serial, _, _, misread in SESSIONS:
    if misread and misread[0] != "code":
        value = misread[1]
        assert value & serial == value and value != serial, hex(value)
        assert value & PEN_B != value, "a misread of A must not fit B"


def frames(session):
    """One session's frames: (status, x, y, pressure, tilt x, tilt y,
    rotation, hover, serial, tool code)."""
    serial, code, stroke, misread = session
    out = []
    steps = 60 if stroke else 30
    tip_frames = [n for n in range(steps) if stroke and 15 <= n < 45]
    for n in range(steps):
        tip = n in tip_frames
        x = 20000 + n * 300
        y = 15000 + n * 120
        pressure = 0
        if tip:
            k = n - tip_frames[0]
            pressure = min(k, len(tip_frames) - 1 - k) * 250 + 400
        # Height falls to 4 on the way down and climbs back after the tip lifts.
        hover = 0 if tip else max(4, 40 - 3 * min(n, steps - 1 - n))
        rotation = (n * 15) % 1800 - 900 if code == ART_PEN else 0
        s, c = serial, code
        if misread:
            how, value = misread
            if how == "entry" and n == 0:
                s = value
            elif how == "all":
                s = value
            elif how == "tip" and tip_frames and n == tip_frames[len(tip_frames) // 2]:
                s = value
            elif how == "code":
                c = value
        out.append((tip, x, y, pressure, 10, -8, rotation, hover, s, c))
    return out


def le(value, size):
    return list((value & ((1 << (8 * size)) - 1)).to_bytes(size, "little"))


def usb_report(f):
    tip, x, y, pressure, tx, ty, rot, hover, serial, code = f
    b = [0] * 192
    b[0] = 0x10
    b[1] = 0x60 | (0x01 if tip else 0)
    b[2:5] = le(x, 3)
    b[5:8] = le(y, 3)
    b[8:10] = le(pressure, 2)
    b[10] = tx & 0xFF
    b[11] = ty & 0xFF
    b[12:14] = le(rot, 2)
    b[16] = hover
    b[17:21] = le(serial, 4)
    b[21:23] = le(code, 2)
    b[25:27] = le(code, 2)
    return b


def usb_exit(serial, code):
    b = [0] * 192
    b[0] = 0x10
    b[17:21] = le(serial, 4)
    b[21:23] = le(code, 2)
    return b


def bt_frame(f):
    tip, x, y, pressure, tx, ty, rot, hover, _, _ = f
    b = [0] * 14
    b[0] = 0xE0 | (0x01 if tip else 0)
    b[1:3] = le(x, 2)
    b[3:5] = le(y, 2)
    b[5:7] = le(pressure, 2)
    b[7] = tx & 0xFF
    b[8] = ty & 0xFF
    b[9:11] = le(rot, 2)
    b[13] = hover
    return b


def bt_container(chunk, serial, code):
    """Up to seven 14-byte frames, then the pen's serial and tool code."""
    b = [0] * 361
    b[0] = 0x80
    for i, frame in enumerate(chunk):
        b[1 + i * 14:15 + i * 14] = frame
    b[99:103] = le(serial, 4)
    b[103:105] = le(code, 2)
    return b


def attach(transport):
    usb = transport == "USB"
    return {
        "kind": "attach", "iface": 0, "vendorID": VENDOR,
        "productID": 0x0358 if usb else 0x0361,
        "usagePage": 0x01 if usb else 0xFF0D, "usage": 0x02 if usb else 0x01,
        "usagePairs": ([[0x01, 0x02], [0x01, 0x01], [0xFF0D, 0x01], [0xFF0D, 0x20], [0xFF0D, 0x39], [0xFF0D, 0x1013]]
                       if usb else [[0xFF0D, 0x01]]),
        "transport": transport,
        "product": "Intuos Pro L (PTH-860)" if usb else "Intuos Pro L (PTH-860) BT",
        "locationID": 0x01000000 if usb else 0x02000000,
        "maxInput": 192 if usb else 361, "maxOutput": 1 if usb else 361,
    }


def usb_sibling():
    """The PTH-860's vendor interface, which attaches before the pen's and
    which the pen interface waits for."""
    return {
        "kind": "attach", "iface": 1, "vendorID": VENDOR, "productID": 0x0358,
        "usagePage": 0xFF00, "usage": 0x05, "usagePairs": [[0xFF00, 0x05]],
        "transport": "USB", "product": "Intuos Pro L (PTH-860)",
        "locationID": 0x01000000, "maxInput": 44, "maxOutput": 1,
    }


def report(ns, b):
    return {"kind": "report", "iface": 0, "ns": ns, "bytes": bytes(b).hex()}


def write(path, rows):
    with open(path, "w") as f:
        for row in rows:
            f.write(json.dumps(row) + "\n")


def build(transport):
    rows = ([usb_sibling()] if transport == "USB" else []) + [attach(transport)]
    ns = 0
    for session in SESSIONS:
        fs = frames(session)
        if transport == "USB":
            for f in fs:
                ns += FRAME_NS
                rows.append(report(ns, usb_report(f)))
            ns += FRAME_NS
            rows.append(report(ns, usb_exit(fs[-1][8], fs[-1][9])))
        else:
            # The container's identity comes from the session's frames, so
            # a one-frame misread rides in the container that holds it.
            for i in range(0, len(fs), 7):
                chunk = fs[i:i + 7]
                odd = [f for f in chunk if (f[8], f[9]) != (session[0], session[1])]
                serial, code = (odd[0][8], odd[0][9]) if odd else (chunk[0][8], chunk[0][9])
                ns += FRAME_NS * len(chunk)
                rows.append(report(ns, bt_container([bt_frame(f) for f in chunk], serial, code)))
            ns += FRAME_NS
            exit_frame = [0x80] + [0] * 13
            rows.append(report(ns, bt_container([exit_frame], fs[-1][8], fs[-1][9])))
        ns += GAP_NS
    return rows


out = sys.argv[1]
os.makedirs(out, exist_ok=True)
write(os.path.join(out, "pth860-usb-misreads.jsonl"), build("USB"))
write(os.path.join(out, "pth860-bt-misreads.jsonl"), build("Bluetooth"))
