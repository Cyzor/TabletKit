# Wacom Wireless Links and Battery Reporting

How each wireless Wacom tablet connects, and where its battery level
appears. Byte layouts for the pen data itself are on the protocol pages.
Confidence labels: **observed** · **kernel** · **unverified**.

## Transports

| Tablet | Link | Pen data | Confidence |
| --- | --- | --- | --- |
| Intuos5, Intuos Pro gen 1, some Bamboos | ACK-40401 USB dongle (PID `0x0084`), proprietary 2.4 GHz | Same reports as USB, relayed by the dongle | observed (PTH-850) |
| Intuos4 Wireless (PTK-540WL) | Bluetooth Classic | 2–3 packed 10-byte frames | kernel |
| Intuos Pro gen 2 (PTH-x60) | Bluetooth Classic | Packed frames, report `0x80` | observed |
| Intuos (CTL-4100WL/6100WL) | Bluetooth | Packed frames, report `0x81` | observed |
| Intuos Pro gen 3 (PTK-x70) | Bluetooth LE | Report `0x1A` | observed |
| ExpressKey Remote | Own USB receiver (PID `0x0331`) | Report `0x11` | observed (ring mode) |

The PTH-x60 also advertises a Bluetooth LE identity, which serves Wacom's
paper-notes mode, not tablet input. (kernel)

A tablet reachable over both its cable and a dongle or Bluetooth shows up
as two devices with different product IDs. Pick one rather than merging
their streams. (observed, PTH-850 with the ACK-40401)

## Battery

| Tablet | Where | Encoding | Confidence |
| --- | --- | --- | --- |
| Intuos Pro gen 2 (Bluetooth) | Report `0x80` (361-byte form), `[284]` | Bit 7 charging, bits 0–6 percent | observed |
| Intuos CTL-x100WL (Bluetooth) | Report `0x81`, `[45]` | Bit 7 charging, bits 0–6 percent | observed |
| Intuos Pro gen 3 (Bluetooth LE) | Report `0x1B`, `[1]`, once per second | Bit 7 charging, bits 0–6 percent | observed |
| ExpressKey Remote | Report `0x11`, `[7]` | Bit 7 charging, bits 0–6 percent | kernel |
| ACK-40401 dongle | Report `0x80`, `[5]` | Bits 0–5 × 100 / 31; bit 7 charging | observed (PTH-850) |
| The tablet on that dongle, over USB | Report `0xC0`, `[8]` | The same | observed (PTH-850) |
| Intuos4 Wireless | Last byte of reports `0x03`/`0x04` | Bits 0–2 index `1, 15, 30, 45, 60, 70, 85, 100`; bit 3 charging; bit 4 external power | kernel |

On the gen 3, raw values with bit 7 set (`0xCC`, `0xE4`) only appear while
charging, and the remaining bits never exceed 100. That is what settles the
split. (observed)

## ACK-40401 Dongle Status, Report `0x80`

32 bytes, twice a second, whether or not a tablet is linked. (observed,
PTH-850; [evidence](Evidence/ACK-40401-Status.md))

| Offset | Field |
| --- | --- |
| 1 | Bit 0: a tablet is linked. `0x90` is sometimes set too, meaning unknown |
| 2–4 | ID of the wireless module in the tablet |
| 5 | Battery, as above |
| 6–7 | The tablet's USB product ID, big-endian |
| 14, 31 | Vary while linked, 0 otherwise; perhaps signal strength (unverified) |

**Read `[1]` first.** With no tablet linked, the dongle keeps repeating the
last one's IDs and battery level. The computer sees the dongle either way, so
a connected dongle doesn't mean a connected tablet. The module runs on its
own battery and sleeps when the tablet sits unused. (observed)

While the tablet charges, the level stays at 97% whatever the real charge.
(observed)

TabletKit's gen 2 decoder tests whole values of `[1]` instead: `0x02`
active, `0x05` lost, `0x06` low battery. Their source is unknown, and the
dongle has never sent them.

## Tablet Status over USB, Report `0xC0`

A tablet that takes the kit also reports it over its cable: 10 bytes, every
six seconds. ([evidence](Evidence/ACK-40401-Status.md))

| Offset | Field | Confidence |
| --- | --- | --- |
| 5–7 | ID of the wireless module, as above; 0 without one | observed |
| 8 | Battery, as above | observed |
| 8 | Bit 6: the touch switch is off (2013 and 2015 Intuos) | kernel |
| 9 | Bit 1: a wireless module is installed | observed |

Each module has its own ID. Leave it out of any capture you share, as you
would a serial number.

## Unverified

- Intuos4 Wireless and the Graphire Bluetooth: kernel only.

## Tests

These TabletKit tests check the layouts above, many with frames from real captures:

- [`BLEReportDecodingTests`](../Tests/TabletKitTests/Decoders/BLEReportDecodingTests.swift)
- [`IntuosV2BTDecoderTests`](../Tests/TabletKitTests/Decoders/IntuosV2BTDecoderTests.swift)
- [`IntuosV3DecoderTests`](../Tests/TabletKitTests/Decoders/IntuosV3DecoderTests.swift)
- [`ExpressKeyRemoteDecoderTests`](../Tests/TabletKitTests/Decoders/ExpressKeyRemoteDecoderTests.swift)
