#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Writes the synthetic CTL-4100WL Bluetooth trace in Tests/Fixtures/Traces.

Report 0x81 containers at 30 a second, each with three pen frames, the
ExpressKey bitmap (byte 44), and the battery (byte 45). Like the tablet,
every container repeats the keys and the battery, pen in range or not.

In order: the pen hovers in, draws a stroke, and hovers; ExpressKeys 1 to 4
are each pressed and released; the battery starts charging; key 2 is
pressed, the pen leaves with it held, and key 2 is released with the pen
away; the charge rises a percent.

Every frame is made up, the serial is a plain bit pattern, and the
interface carries no report descriptor.

Usage: python3 -I make-ctl4100-bt.py <output directory>
"""
import json
import os
import sys

FRAME_NS = 33_333_333
HOVER, DOWN, AWAY = 0xE0, 0xE1, 0x00


def container(frames, keys, battery):
    b = bytearray(51)
    b[0] = 0x81
    for i, (status, x, y, pressure, hover) in enumerate(frames):
        o = 1 + 8 * i
        b[o] = status
        b[o + 1:o + 3] = x.to_bytes(2, "little")
        b[o + 3:o + 5] = y.to_bytes(2, "little")
        b[o + 5:o + 7] = pressure.to_bytes(2, "little")
        b[o + 7] = hover
    b[33:37] = (0x0A0A0A0A).to_bytes(4, "little")  # pen serial
    b[41:43] = (0x0862).to_bytes(2, "little")  # tool ID
    b[44] = keys
    b[45] = battery
    return b


rows = [{
    "kind": "attach", "iface": 0, "vendorID": 0x056A, "productID": 0x0377,
    "usagePage": 0xFF0D, "usage": 0x01, "usagePairs": [[0xFF0D, 0x01]],
    "transport": "Bluetooth", "product": "Wacom Intuos BT S",
    "locationID": 0x03000000, "maxInput": 361, "maxOutput": 361,
}]
ns = 0
x, y = 4000, 3000
battery = 21  # percent, not charging


def emit(frames, keys=0):
    global ns
    ns += FRAME_NS
    rows.append({"kind": "report", "iface": 0, "ns": ns,
                 "bytes": bytes(container(frames, keys, battery)).hex()})


def move(n, dx, dy, status, pressure=0, keys=0):
    global x, y
    for _ in range(n):
        frames = []
        for _ in range(3):
            x += dx // 3
            y += dy // 3
            frames.append((status, x, y, pressure if status == DOWN else 0,
                           0x3A if status == HOVER else 0x10))
        emit(frames, keys)


def away(n, keys=0):
    for _ in range(n):
        emit([(AWAY, 0, 0, 0, 0)] * 3, keys)


move(15, 60, 30, HOVER)
move(30, 90, 20, DOWN, pressure=2400)
move(15, 30, -40, HOVER)
for key in range(4):
    move(9, 0, 0, HOVER, keys=1 << key)
    move(6, 0, 0, HOVER)
battery = 0x80 | 21  # starts charging
move(15, 0, 0, HOVER)
move(6, 0, 0, HOVER, keys=0x02)
emit([(0x80, x, y, 0, 0)] * 3, 0x02)  # the pen leaves, key 2 still held
away(15, keys=0x02)
away(15)
battery = 0x80 | 22
away(15)

out = sys.argv[1]
os.makedirs(out, exist_ok=True)
with open(os.path.join(out, "ctl4100-bt.jsonl"), "w") as f:
    for row in rows:
        f.write(json.dumps(row) + "\n")
