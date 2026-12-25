# Wacom Pen Tool Codes

Every Wacom pen reports a tool code (what kind of pen) and a serial (which
pen). Where each sits in a report depends on the protocol; see the protocol
pages. This page lists only codes seen on hardware and the rules that hold
across them. For the full list of pens, see libwacom's stylus database
(`data/wacom.stylus` in the libwacom repository).

## Codes Seen on Hardware

| Code | Pen | Seen on |
| --- | --- | --- |
| `0x0802` / `0x080A` | Grip Pen, tip / eraser | Intuos5, Intuos Pro, PTH-860 |
| `0x1802` / `0x180A` | Grip Pen, tip / eraser (full ID `0x10802` / `0x1080A`) | Intuos4 through PTK-870, Cintiqs |
| `0x0823` / `0x082B` | Intuos3 Grip Pen, tip / eraser | PTZ-930, Cintiq 21UX, Cintiq 12WX |
| `0x0806` | KC-100 mouse | PTH-850, PTH-860 |
| `0x0842` | Pro Pen 2 (KP-504E) | PTH-660, PTH-860, PTK-870 |
| `0x1804` / `0x180C` | Art Pen, tip / eraser (full ID `0x10804` / `0x1080C`) | Intuos4 through PTK-870, Cintiqs |
| `0x1902` / `0x190A` | Airbrush, tip / eraser (full ID `0x10902`) | PTH-850, PTH-651 |
| `0x1A02` | Inking Pen (full ID `0x12802`) | PTH-850, PTH-651 |
| `0x1C02` / `0x1C0A` | Classic Pen, tip / eraser (full ID `0x14802`) | PTH-850, PTH-651 |
| `0x0200` | Pro Pen 3 | PTK-870 |
| `0x0204` | Art Pen 2 | PTK-870 |
| `0x0206` | Lite Pen (ACP-502) | CTK-4120, CTK-6120 (public recordings) |
| `0x1002` | UD Pen, no serial | PTK-870 |
| `0x8822` / `0x882A` | GD-series Grip Pen, tip / eraser | GD-0608-U |
| `0x1E02` | Pro Pen (KP-503E) | Cintiq 27QHD (DTK-2700), two units |

The last two are 16-bit packings of wider IDs and depend on how the decoder
folds the bits; see "Width" below.

## Rules

**Eraser bit.** For most pens bit 3 (`0x0008`) marks the eraser end: the
same pen body reports `0x0802` tip and `0x080A` eraser, with the same
serial. The GD-0608-U pen is the same: tip and eraser share a serial and
differ only in that bit. Prefer the report's own eraser and invert status bits
wherever a protocol provides them. (observed)

**`0x1108` isn't a code.** Older notes and code list it as a second Art Pen.
It is the same Art Pen over Bluetooth, `04 08 11 00`, read one byte late.

**Rotation.** Only the Art Pen family reports barrel rotation. Other tools can
leave a steady angle in the field, such as the [last Art
Pen's](Wacom-Intuos-Pro-Gen2-Protocol.md#leftover-rotation) on an Intuos Pro
gen 2, so gate on the tool code. Where a driver can miss the tool code
(Bluetooth on the [PTK-x70](Wacom-Intuos-Pro-Gen3-Protocol.md)), use the
protocol's "no reading" value instead. (observed)

**Pro Pen 3** has no eraser end and three side-switch positions. The Lite Pen
has no eraser end and two side buttons.

**Serials.** The serial identifies a physical pen and is the same for both
ends. Both fields read 0 out of proximity on the Intuos Pro gen 3.
(observed)

## Art Pen Generations

| Full ID | Pen | libwacom group |
| --- | --- | --- |
| `0x804` | Art Pen (Intuos4 era) | intuos4 |
| `0x10804` | Art Pen (Pro Pen 2 generation) | propengen2 |
| `0x204` | Art Pen 2 (Pro Pen 3 generation) | propen3 |

Every Art Pen seen so far reads `0x10804`. (observed)

On an Intuos Pro gen 3, one Art Pen of unknown generation loses rotation and
tracking at about a quarter of the hover height another reaches; the same pen
works through the full range on a PTH-860. (observed)

## Width

A pen's full ID has 20 bits, and TabletKit's tool code has 16. The 10-byte
reports spread the ID across nibbles (see the [Intuos 10-byte
page](Wacom-Intuos-10-Byte-Protocol.md#tool-enter-packet)); the Intuos Pro gen
2 and gen 3 send it whole, in the [four bytes after the
serial](Wacom-Intuos-Pro-Gen2-Protocol.md#tool-id). TabletKit folds both the
same way, `((ID >> 4) & 0xFF00) | (ID & 0x0FFF)`, so `0x10804` is `0x1804` and
`0x16802` is `0x1E02` on every tablet. These aren't libwacom's numbers, so
compare codes only within one convention.

Two kinds of ID keep their low 16 bits on the newer tablets: those outside the
`0x0800` family, such as the UD Pen, and those with bit 15 set. Folded, the Pro
Pen 3D (`0x08842`) would be a Pro Pen 2.

Full IDs matter for more than names. On a PTH-860, the Grip Pen `0x00802` packs
its side buttons into the pressure value, and the Grip Pen `0x10802` doesn't.
(observed)

## Tests

These TabletKit tests check the codes above, many with frames from real captures:

- [`IntuosV2BTDecoderTests`](../Tests/TabletKitTests/Decoders/IntuosV2BTDecoderTests.swift)
- [`IntuosV2USBDecoderTests`](../Tests/TabletKitTests/Decoders/IntuosV2USBDecoderTests.swift)
- [`IntuosV3DecoderTests`](../Tests/TabletKitTests/Decoders/IntuosV3DecoderTests.swift)
- [`IntuosV1DecoderTests`](../Tests/TabletKitTests/Decoders/IntuosV1DecoderTests.swift)
- [`CintiqV1DecoderTests`](../Tests/TabletKitTests/Decoders/CintiqV1DecoderTests.swift)
