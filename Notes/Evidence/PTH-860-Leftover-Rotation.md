# PTH-860: Other Tools Repeat the Art Pen's Angle

Supports [Intuos Pro gen 2: leftover rotation](../Wacom-Intuos-Pro-Gen2-Protocol.md#leftover-rotation).

**Capture:** three tools on a PTH-860 over USB, one after another: an Art Pen,
a KC-100 mouse, and a Pro Pen 2. Serials appear as `xx`.

**What to look for:** bytes 12 and 13, the rotation, against bytes 21 and 22,
the tool code.

```
  time     tool        report                                                                             rotation
  0.02 s   Art Pen     10 60 db 67 00 d0 62 00 00 00 1f 0c 95 fe 00 00 24 xx xx xx xx 04 08 11 00 04 08    -363
  0.12 s   Art Pen     10 60 b1 68 00 b1 61 00 00 00 1b 0d 99 fe 00 00 3f xx xx xx xx 04 08 11 00 04 08    -359
  5.33 s   KC-100      10 60 56 af 00 b1 4b 00 00 00 f4 02 99 fe 00 00 3f xx xx xx xx 06 08 10 00 06 08    -359
 13.32 s   KC-100      10 60 69 bb 00 92 26 00 00 00 04 0a 99 fe 00 00 3f xx xx xx xx 06 08 10 00 06 08    -359
 15.09 s   Pro Pen 2   10 60 cf 9c 00 b6 42 00 00 00 04 0b 99 fe 00 00 3b xx xx xx xx 42 08 10 00 42 08    -359
```

The Art Pen left at -359. All 1,606 reports from the mouse and all 141 from
the Pro Pen 2 repeat that number, though both kept moving. In another capture
a Grip Pen repeated the last Art Pen's angle in 428 reports out of 428. With
no Art Pen used first, a Pro Pen 2 reads 0 throughout.

**What this doesn't show:** how long the angle stays. Nobody has checked
whether it survives unplugging the tablet.
