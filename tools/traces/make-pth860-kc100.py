#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Writes the synthetic KC-100 mouse trace in Tests/Fixtures/Traces.

A KC-100 cordless mouse on a PTH-860 over USB. Its position comes in report
0x10 with tool code 0x0806; its buttons come separately, as 4-byte report
0x01 on the same interface. While the mouse moves: left, right, and middle
clicks, then the left button held across several position reports. Then
the mouse leaves.

Every frame is made up, the mouse's serial is a plain bit pattern, and the
interfaces carry no report descriptor.

Usage: python3 -I make-pth860-kc100.py <output directory>
"""
import json
import os
import sys

FRAME_NS = 5_000_000
MOUSE, SERIAL = 0x0806, 0x6A6A6A6A


def attach(iface, page, usage, pairs, max_input):
    return {
        "kind": "attach", "iface": iface, "vendorID": 0x056A, "productID": 0x0358,
        "usagePage": page, "usage": usage, "usagePairs": pairs, "transport": "USB",
        "product": "Intuos Pro L (PTH-860)", "locationID": 0x04000000,
        "maxInput": max_input, "maxOutput": 1,
    }


def position(x, y, status=0x60):
    b = [0] * 192
    b[0] = 0x10
    b[1] = status
    b[2:5] = list(x.to_bytes(3, "little"))
    b[5:8] = list(y.to_bytes(3, "little"))
    b[16] = 12
    if status:
        b[17:21] = list(SERIAL.to_bytes(4, "little"))
        b[21:23] = b[25:27] = list(MOUSE.to_bytes(2, "little"))
    return bytes(b)


rows = [
    # The vendor interface first: the pen interface waits for it.
    attach(1, 0xFF00, 0x05, [[0xFF00, 0x05]], 44),
    attach(0, 0x01, 0x02, [[0x01, 0x02], [0x01, 0x01], [0xFF0D, 0x01], [0xFF0D, 0x20],
                           [0xFF0D, 0x39], [0xFF0D, 0x1013]], 192),
]
ns = 0
x, y = 30000, 20000


def emit(b):
    global ns
    ns += FRAME_NS
    rows.append({"kind": "report", "iface": 0, "ns": ns, "bytes": b.hex()})


def move(n):
    global x, y
    for _ in range(n):
        x += 40
        y += 15
        emit(position(x, y))


def buttons(mask):
    emit(bytes([0x01, mask, 0x00, 0x00]))


move(20)
for mask in (0x01, 0x02, 0x04):  # left, right, middle clicks
    buttons(mask)
    move(10)
    buttons(0x00)
    move(10)
buttons(0x01)  # left held while the mouse moves
move(40)
buttons(0x00)
move(10)
emit(position(x, y, status=0x00))  # the mouse leaves

out = sys.argv[1]
os.makedirs(out, exist_ok=True)
with open(os.path.join(out, "pth860-kc100.jsonl"), "w") as f:
    for row in rows:
        f.write(json.dumps(row) + "\n")
