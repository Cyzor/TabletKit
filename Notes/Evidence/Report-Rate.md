# Report Rate

Supports [Xencelabs protocol](../Xencelabs-Protocol.md),
[Intuos 10-byte format](../Wacom-Intuos-10-Byte-Protocol.md), and
[Intuos Pro gen 2](../Wacom-Intuos-Pro-Gen2-Protocol.md).

## Xencelabs Pen Display 24 and Cintiq 24HD

**Capture:** slow strokes on each pen display over USB, logging the time
each report arrived. The Cintiq test used an ordinary pen and an
Art Pen.

**What to look for:** the gap between reports, in milliseconds.

Xencelabs Pen Display 24, pen report `0x02` (bytes after 11 left out):

```
  gap      report
 4.97 ms   02 a0 ea 6b 63 86 00 00 21 00 00 00 …
 4.99 ms   02 a0 79 6b ea 86 00 00 21 00 00 00 …
 5.09 ms   02 a0 1b 6b 54 87 00 00 21 00 00 00 …
 4.11 ms   02 a0 8a 6a ec 87 00 00 21 00 00 00 …
 4.84 ms   02 a0 14 6a 73 88 00 00 21 00 00 00 …
```

Cintiq 24HD, ordinary pen:

```
  gap      report
 7.00 ms   02 e0 0a 8e 57 d3 00 3f d2 6c
 7.99 ms   02 e0 0a 8a 57 d5 00 3f d2 6c
 7.07 ms   02 e0 0a 86 57 d7 00 3f d2 6a
 6.98 ms   02 e0 0a 89 57 d8 00 3f d2 68
 7.05 ms   02 e0 0a 8b 57 d9 00 3f d2 68
```

| Device | Average gap | Position updates per second |
| --- | --- | --- |
| Xencelabs Pen Display 24 | 4.9 ms | about 200 |
| Cintiq 24HD, ordinary pen | 7.2 ms | about 140 |
| Cintiq 24HD, Art Pen | 9.1 ms | about 65 |

With an Art Pen, the Cintiq mixes rotation packets (`0xEA`) in with
position packets (`0xE0` and `0xE1`). About 4 in 10 reports carry only the
pen's rotation.

**What this doesn't show:** how long a stroke takes to reach the screen.
Drawing felt more responsive on the Cintiq, under both MockTab and the
vendor drivers, even though the Xencelabs sends position more often. The
delay must come from somewhere else, likely smoothing inside the tablet or
the display itself. (unverified)

## Intuos5 L and Intuos Pro L

**Capture:** a pen and a KC-100 mouse on a PTH-850, over USB and through the
ACK-40401 dongle, and a pen on a PTH-860 over USB and Bluetooth.

**What to look for:** the average time per report, and how many samples a
report carries. A Bluetooth report has seven slots; count those with bits
`0x80` and `0x20` set.

| Tablet and link | Average gap | Samples per report | Samples per second |
| --- | --- | --- | --- |
| PTH-850, USB | 5.0 ms | 1 | 200 |
| PTH-850, dongle | 5.0 ms | 1 | 198 |
| PTH-860, USB | 5.0 ms | 1 | 200 |
| PTH-860, Bluetooth | 11.4 ms | 2 or 3 | 196 |

The mouse reports as often as the pen.

A wireless link doesn't cost samples, only even spacing. Over USB most gaps
on the PTH-850 run 4 to 6 ms. The dongle delivers every 4 ms, so a sample
waits its turn and the gaps come out as 4 or 8. Bluetooth waits longer and
sends what it has.
