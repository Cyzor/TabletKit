// TabletKit — HID decoder layer for drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: MPL-2.0

import Foundation

/// Decoder for Wacom's "PL" report family — the PL-400 through PL-800 LCD
/// pen displays (roughly 1998–2005), the direct ancestors of the Cintiq
/// line. PL-550 and PL-800 are literally the Cintiq 15X and 18SX under
/// their internal model numbers.
///
/// The report layout and the eraser rule below were learned from the Linux
/// kernel's `wacom_pl_irq()`.
///
/// Report ID 2 (`WACOM_REPORT_PENABLED`), 8 bytes:
///   [0]   report ID: 0x02
///   [1]   bit 6 = in-proximity/data-ready; bits 1..0 = X bits 15..14
///   [2]   X bits 13..7
///   [3]   X bits 6..0
///   [4]   bit 6 = pressure extra bit (>255-level models only)
///         bit 5 = eraser / button-2, session-classified — see below
///         bit 4 = side button 1 (stylus button 1)
///         bit 3 = tip switch
///         bit 2 = pressure extra bit (always used)
///         bits 1..0 = Y bits 15..14
///   [5]   Y bits 13..7
///   [6]   Y bits 6..0
///   [7]   pressure, bits 6..0; the assembled value's top bit is inverted
///
/// No Bluetooth/mode-switch handshake exists for this family — confirmed
/// against the kernel's BT query path (no `PL` case) and its
/// `mode_report` gate (unset for every `PL`-typed feature-table entry).
/// USB-only; the `[0x02, 0x02]` feature-report init is used the same way
/// every other Intuos/Cintiq-era device uses it, and is hardware-confirmed
/// specifically for PL-800 (a real macOS diagnostic capture backs it; see
/// the design doc). Provisional for the other seven PIDs sharing this
/// decoder until each is confirmed individually.
///
/// **Eraser or button 2.** Byte 4 bit 5 means two things. As the pen enters
/// range it marks the eraser end, and that holds until the pen leaves. After
/// a pen has entered, the same bit is its second side button. If a tool that
/// entered as the eraser later clears the bit, it was the pen all along.
package struct WacomPLDecoder: TabletReportDecoder {

    /// Creates a decoder. ``DeviceDecoder`` keeps one per device, with its state.
    public init() {}

    /// Decodes one report. See ``TabletReportDecoder/decode(report:spec:state:deviceFamily:)``.
    public func decode(
        report: HIDReport,
        spec: DigitizerSpec,
        state: inout State,
        deviceFamily: DeviceFamily
    ) -> [DecodeResult] {
        guard report.count >= 8, report[0] == 0x02 else { return [] }

        let status1 = report[1]
        let status4 = report[4]
        let inProximity = (status1 & 0x40) != 0
        let eraserBit = (status4 & 0x20) != 0

        if !inProximity {
            guard state.prevInProximity else { return [] }
            state.prevInProximity = false
            let exitEraser = state.isEraser
            state.isEraser = false
            return [
                .pen(
                    TabletPoint(
                        x: state.lastX, y: state.lastY,
                        maxX: spec.maxX, maxY: spec.maxY,
                        pressure: 0, maxPressure: spec.maxPressure,
                        tiltX: 0, tiltY: 0, rotation: 0.0,
                        penButton1: false, penButton2: false,
                        eraser: exitEraser, inProximity: false, hoverDistance: 0))
            ]
        }

        var results: [DecodeResult] = []
        if !state.prevInProximity {
            // Classify once, at entry. This is the only moment eraserBit
            // means "this tool is the eraser" rather than "button 2 was
            // pressed" — see the type doc comment.
            state.prevInProximity = true
            state.isEraser = eraserBit
            results.append(
                .toolEnter(
                    ToolIdentity(
                        serial: 0,
                        toolCode: eraserBit ? 0x080A : 0x0802,
                        isEraser: eraserBit,
                        isMouse: false)))
        } else if state.isEraser && !eraserBit {
            // Not the eraser after all. Name the pen, or the host keeps the
            // eraser's settings until the pen leaves.
            state.isEraser = false
            results.append(.toolEnter(ToolIdentity(serial: 0, toolCode: 0x0802, isEraser: false, isMouse: false)))
        }

        let x = Int(report[3]) | (Int(report[2]) << 7) | (Int(status1 & 0x03) << 14)
        let y = Int(report[6]) | (Int(report[5]) << 7) | (Int(status4 & 0x03) << 14)

        // Byte 7 and bit 2 of byte 4 make an 8-bit number; the 512-level
        // models add bit 6 as a ninth. Its top bit is inverted: a resting
        // pen reads as half the range until that bit is flipped.
        var pressure = Int(report[7] & 0x7F) << 1
        if (status4 & 0x04) != 0 { pressure |= 1 }
        if spec.maxPressure > 255 {
            pressure <<= 1
            if (status4 & 0x40) != 0 { pressure |= 1 }
            pressure ^= 0x100
        } else {
            pressure ^= 0x80
        }

        state.lastX = x
        state.lastY = y

        // Once classified pen, bit 5 activity is a second stylus button,
        // not eraser — never surfaced as eraser again this session.
        let button2 = !state.isEraser && eraserBit

        results.append(
            .pen(
                TabletPoint(
                    x: x, y: y, maxX: spec.maxX, maxY: spec.maxY,
                    pressure: pressure, maxPressure: spec.maxPressure,
                    tiltX: 0, tiltY: 0, rotation: 0.0,
                    penButton1: (status4 & 0x10) != 0,
                    penButton2: button2,
                    eraser: state.isEraser, inProximity: true, hoverDistance: 0)))
        return results
    }
}

extension WacomPLDecoder {
    /// What this decoder remembers between reports.
    package struct State: DecoderState {
        /// Last X, held for frames that carry no position.
        package var lastX: Int = 0
        /// Last Y, held for frames that carry no position.
        package var lastY: Int = 0
        /// Whether the last report had the pen in range.
        package var prevInProximity: Bool = false
        /// Whether the eraser end is in range, held through weak frames.
        package var isEraser: Bool = false

        package init() {}
    }
}
