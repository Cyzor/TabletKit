// TabletKit — HID decoder layer for drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: MPL-2.0

import Foundation

// MARK: - Intuos5 pad report (Report ID 0x03)

/// Decode the Intuos5-family pad/ring report (Report ID 0x03, 10 bytes).
/// USB and the ACK-40401 wireless dongle send the same layout.
///
/// Confirmed on a PTH-850 over USB and through the dongle.
/// [0] 0x03 Report ID
/// [1] Constant 0x80 — role unknown
/// [2] bit 7 = ring active; bits 0–6 = ring position (0–71)
/// [3] Ring center button (0 = up, 1 = down) — inferred, not isolated in capture
/// [4] Keys 1–8 bitmask
/// [5] Mirrors byte[4]
/// [6–9] Reserved
package func decodeIntuos5PadReport(report: HIDReport) -> AuxButtons? {
    guard report.count >= 5 else { return nil }
    let keys = report[4]
    let ringByte = report[2]
    let ringActive = (ringByte & 0x80) != 0
    let ringPos = ringByte & 0x7F
    let ringButtonDown = report[3] != 0

    return AuxButtons(
        buttons: (0..<8).map { (keys & (1 << $0)) != 0 },
        touchRingActive: ringActive,
        touchRingButtonDown: ringButtonDown,
        touchRingPosition: ringActive ? ringPos : 0x7F)
}

// MARK: - Wireless status decoding (bit-0 protocol)

/// Decode wireless status for V1/Intuos3 dongles (ACK-4040 / basic protocol).
/// Protocol: report[1] bit 0 = connection state (1 = active, 0 = lost).
package func decodeWirelessReport(report: HIDReport) -> [DecodeResult] {
    guard report.count >= 2 else { return [] }
    if (report[1] & 0x01) != 0 { return [.wireless(.active)] }
    return [.wireless(.lost)]
}

