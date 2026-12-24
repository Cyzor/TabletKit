# ACK-40401 Dongle: Status and Leftovers

Supports [Wireless and battery](../Wacom-Wireless-and-Battery.md#ack-40401-dongle-status-report-0x80)
and [the 64-byte container](../Wacom-Consumer-Tablet-Protocols.md#the-64-byte-container-report-0x02).

**Capture:** a PTH-850 with a wireless module installed, through the dongle in
several sessions and once over its cable. The module's ID appears as `mm`, and
trailing zeros are left out.

## Link Status

**What to look for:** byte 1 is the link, byte 5 the battery, and bytes 6 and
7 the tablet's product ID, `0x0028`.

```
linked, charging     80 01 mm mm mm 9e 00 28 01 07 6d 00 01 00 d1 … 60
linked, on battery   80 01 mm mm mm 1f 00 28 01 07 6d 00 01 00 cc … 63
no tablet linked     80 00 mm mm mm 1f 00 28 01 07 6d 00 01
over the cable       c0 00 00 01 00 mm mm mm 9e 03
```

`9e` is the charging bit plus 30, and 30 × 100 / 31 is 97%. `1f` is 31, a full
battery. The third line is the trap: nothing is linked, yet the report still
names the tablet and its battery. The cable's report carries the same ID and
battery byte. An Intuos5 without a module sends `c0` and zeros, ending in `01`.

## Old Messages Past the Count

**What to look for:** the low three bits of byte 1 say how many 8-byte
messages follow. One does here.

```
02 01   02 90 58 e2 4e 1a 5a 00   04 20 c3 75 f1 04 52 00   05 20 d2 ab d3 08 4e 00
        finger 2, down            left over                 left over
```

Of 235 touch reports through the dongle, 232 carried leftovers like these, and
some were still marked as a finger down. None of 426 over USB did.
