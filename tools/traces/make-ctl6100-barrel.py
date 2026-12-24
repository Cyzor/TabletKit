#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Writes the synthetic CTL-6100 barrel-button trace in Tests/Fixtures/Traces.

The pen of a CTL-6100 over USB, report 0x10 (status bit 0x01 tip, 0x02
lower button, 0x04 upper button). In order, each case on a row of its own:
  1  lower button pressed and released while hovering
  2  lower button pressed while hovering, tip down and up, then released
  3  tip down, upper button pressed and released in contact, tip up
  4  lower button held while the pen goes silent for 3.5 s, back in range
     still held, then released
  5  the same with the upper button
  6  a press while hovering and a release in contact, then the reverse
Then the pen leaves. Every frame moves a little, so each change lands at a
position of its own.

Every frame is made up, the serial is a plain bit pattern, and the
interface carries no report descriptor.

Usage: python3 -I make-ctl6100-barrel.py <output directory>
"""
import json
import os
import sys

FRAME_NS = 7_500_000
PEN, SERIAL = 0x0862, 0x2D2D2D2D

rows = [{
    "kind": "attach", "iface": 0, "vendorID": 0x056A, "productID": 0x0375,
    "usagePage": 0xFF0D, "usage": 0x01, "usagePairs": [[0xFF0D, 0x01]],
    "transport": "USB", "product": "Wacom CTL-6100",
    "locationID": 0x05000000, "maxInput": 192, "maxOutput": 1,
}]
ns = 0
x, y = 6000, 4000
first = True


def frame(status, pressure, hover):
    b = bytearray(27)
    b[0] = 0x10
    b[1] = status
    b[2:5] = x.to_bytes(3, "little")
    b[5:8] = y.to_bytes(3, "little")
    b[8:10] = pressure.to_bytes(2, "little")
    b[16] = hover
    b[17:21] = SERIAL.to_bytes(4, "little")
    b[21:23] = b[25:27] = PEN.to_bytes(2, "little")
    return b


def rep(tip=False, lower=False, upper=False, n=1):
    global ns, x, first
    for _ in range(n):
        status = 0x60 | (0x01 if tip else 0) | (0x02 if lower else 0) | (0x04 if upper else 0)
        b = frame(status, 1800 if tip else 0, 0x3E if first else 0x30)
        first = False
        ns += FRAME_NS
        rows.append({"kind": "report", "iface": 0, "ns": ns, "bytes": bytes(b).hex()})
        x += 6


def gap(seconds):
    global ns
    ns += int(seconds * 1e9)


def next_row():
    global x, y
    x, y = 6000, y + 900


rep(n=60)
rep(lower=True, n=40); rep(n=40); next_row()                                # 1
rep(lower=True, n=30); rep(tip=True, lower=True, n=30)                      # 2
rep(lower=True, n=30); rep(n=40); next_row()
rep(n=20); rep(tip=True, n=20); rep(tip=True, upper=True, n=30)             # 3
rep(tip=True, n=20); rep(n=40); next_row()
rep(lower=True, n=30); gap(3.5); rep(lower=True, n=30); rep(n=40); next_row()  # 4
rep(upper=True, n=30); gap(3.5); rep(upper=True, n=30); rep(n=40); next_row()  # 5
rep(lower=True, n=20); rep(tip=True, lower=True, n=20); rep(tip=True, n=20)    # 6
rep(n=30)
rep(tip=True, n=20); rep(tip=True, lower=True, n=20); rep(lower=True, n=20); rep(n=40)
ns += FRAME_NS
rows.append({"kind": "report", "iface": 0, "ns": ns, "bytes": bytes(frame(0x00, 0, 0)).hex()})

out = sys.argv[1]
os.makedirs(out, exist_ok=True)
with open(os.path.join(out, "ctl6100-barrel.jsonl"), "w") as f:
    for row in rows:
        f.write(json.dumps(row) + "\n")
