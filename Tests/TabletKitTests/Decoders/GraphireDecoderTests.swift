// TabletKit — HID decoder layer for drawing tablets
// SPDX-FileCopyrightText: 2026 TabletKit contributors
// SPDX-License-Identifier: MPL-2.0
//
// Graphire decoder fixtures (Graphire 3 and 4, Bamboo, PenPartner).
//
// Most tests build their reports from the byte-layout comments in
// GraphireDecoder.swift and the input-wacom wacom_graphire_irq source. The
// contact tests replay reports from public hid-devices recordings of a
// Graphire 3 (CTE-430) and a Bamboo (MTE-450).
//
// Report IDs covered:
//   • 0x02 — pen/eraser/mouse report, 8 bytes (LE16 X/Y, 10-bit pressure,
//             mouse wheel, hover distance, G4 pad buttons in d[7])
//   • 0x03 — the same over Bluetooth on the Graphire Wireless (CTE-630BT),
//             with 9-bit pressure, pad buttons, and battery in d[7]
import XCTest
@testable import TabletKit

final class GraphireDecoderTests: XCTestCase {

    // Graphire 4 — 2 pad buttons, maxPressure=511
    private let graphire4 = DigitizerSpec(
        maxX: 10206, maxY: 7422, maxPressure: 511,
        buttonCount: 2, hasTilt: false, hasDualRings: false,
        isPenDisplay: false, ringSlotCount: 0)

    // PenPartner — no pad, maxPressure=255
    private let penPartner = DigitizerSpec(
        maxX: 5040, maxY: 3780, maxPressure: 255,
        buttonCount: 0, hasTilt: false, hasDualRings: false,
        isPenDisplay: false, ringSlotCount: 0)

    private func decode(
        _ bytes: [UInt8], state: inout GraphireDecoder.State,
        spec: DigitizerSpec? = nil, family: DeviceFamily = .graphire
    ) -> [DecodeResult] {
        var decoder = GraphireDecoder()
        let s = spec ?? graphire4
        return HIDReport.withReport(bytes) { report in
            decoder.decode(
                report: report,
                spec: s, state: &state, deviceFamily: family)
        }
    }

    /// Build a minimal valid 8-byte 0x02 report.
    private func makePen(
        status: UInt8,
        xLow: UInt8 = 0, xHigh: UInt8 = 0,
        yLow: UInt8 = 0, yHigh: UInt8 = 0,
        byte6: UInt8 = 0,   // pressure LSB / wheel
        byte7: UInt8 = 0    // pressure[1:0] & 0x03 / pad / distance
    ) -> [UInt8] {
        [0x02, status, xLow, xHigh, yLow, yHigh, byte6, byte7]
    }

    // MARK: - Report gating

    func testWrongReportIDReturnsEmpty() {
        var st = GraphireDecoder.State()
        // report[0]=0x01 — decoder requires 0x02
        let b: [UInt8] = [0x01, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
        XCTAssertTrue(decode(b, state: &st).isEmpty)
    }

    func testTooShortReturnsEmpty() {
        var st = GraphireDecoder.State()
        XCTAssertTrue(decode([0x02, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00], state: &st).isEmpty)
    }

    // MARK: - Coordinate decode (LE16)

    func testLE16XYDecoded() {
        var st = GraphireDecoder.State()
        // X = 0x1234 = 4660 (low byte first), Y = 0x5678 = 22136
        let b = makePen(status: 0x80, xLow: 0x34, xHigh: 0x12, yLow: 0x78, yHigh: 0x56)
        let r = decode(b, state: &st)
        let pen = r.first { if case .pen = $0 { return true }; return false }
        guard case .pen(let pt) = pen else { return XCTFail("expected .pen") }
        XCTAssertEqual(pt.x, 0x1234)
        XCTAssertEqual(pt.y, 0x5678)
    }

    // MARK: - Pressure (10-bit pen path)

    func test10BitPressureAssembled() {
        var st = GraphireDecoder.State()
        // rawPressure = d[6] | ((d[7] & 0x03) << 8)
        // d[6]=0xFF, d[7]=0x01 → 0xFF | (0x01 << 8) = 0x1FF = 511
        let b = makePen(status: 0x81, byte6: 0xFF, byte7: 0x01)
        let r = decode(b, state: &st)
        let pen = r.first { if case .pen = $0 { return true }; return false }
        guard case .pen(let pt) = pen else { return XCTFail() }
        XCTAssertEqual(pt.pressure, 511)
    }

    func testPressureCappedAtMaxPressure() {
        var st = GraphireDecoder.State()
        // PenPartner: maxPressure=255; d[6]=0xFF, d[7]=0x03 → raw=0x3FF=1023, capped to 255
        let b = makePen(status: 0x81, byte6: 0xFF, byte7: 0x03)
        let r = decode(b, state: &st, spec: penPartner)
        let pen = r.first { if case .pen = $0 { return true }; return false }
        guard case .pen(let pt) = pen else { return XCTFail() }
        XCTAssertEqual(pt.pressure, 255)
    }

    // MARK: - Tool enter

    func testToolEnterEmittedForPenOnFirstProximity() {
        var st = GraphireDecoder.State()
        // toolField = (status >> 5) & 0x03; status=0x80 → toolField=0 → pen
        let b = makePen(status: 0x80)
        let r = decode(b, state: &st)
        let enter = r.first { if case .toolEnter = $0 { return true }; return false }
        guard case .toolEnter(let id) = enter else { return XCTFail("expected .toolEnter") }
        XCTAssertEqual(id.toolCode, 0x0802)
        XCTAssertFalse(id.isEraser)
        XCTAssertFalse(id.isMouse)
    }

    func testToolEnterForEraser() {
        var st = GraphireDecoder.State()
        // toolField = 1 → status bits 6:5 = 0b01 → status = 0x80 | 0x20
        let b = makePen(status: 0x80 | 0x20)
        let r = decode(b, state: &st)
        let enter = r.first { if case .toolEnter = $0 { return true }; return false }
        guard case .toolEnter(let id) = enter else { return XCTFail("expected .toolEnter") }
        XCTAssertEqual(id.toolCode, 0x080A)
        XCTAssertTrue(id.isEraser)
    }

    func testToolEnterForMouseWithWheel() {
        var st = GraphireDecoder.State()
        // toolField = 2 (mouse w/wheel) → status bits 6:5 = 0b10 → status = 0x80 | 0x40
        let b = makePen(status: 0x80 | 0x40)
        let r = decode(b, state: &st)
        let enter = r.first { if case .toolEnter = $0 { return true }; return false }
        guard case .toolEnter(let id) = enter else { return XCTFail("expected .toolEnter") }
        XCTAssertEqual(id.toolCode, 0x0007)
        XCTAssertTrue(id.isMouse)
    }

    /// Status bits 0–2 are left, right, and middle, as in the kernel.
    func testMouseButtonsLeftRightMiddle() {
        for (bit, left, right, middle) in [(UInt8(0x01), true, false, false), (0x02, false, true, false),
                                           (0x04, false, false, true)] {
            var st = GraphireDecoder.State()
            let b = makePen(status: 0x80 | 0x40 | bit)
            guard case .pen(let pt)? = decode(b, state: &st).first(where: {
                if case .pen = $0 { return true }; return false
            }) else { return XCTFail() }
            XCTAssertEqual(pt.penButton1, left, "bit 0x\(String(bit, radix: 16)) left")
            XCTAssertEqual(pt.penButton2, right, "bit 0x\(String(bit, radix: 16)) right")
            XCTAssertEqual(pt.mouseMiddleButton, middle, "bit 0x\(String(bit, radix: 16)) middle")
        }
    }

    // MARK: - Mouse wheel

    func testMouseWheelPositiveByte() {
        var st = GraphireDecoder.State()
        // Graphire 1–3 (no pad): d[6]=0x01 → -(signed)1 = -1
        let b = makePen(status: 0x80 | 0x40, byte6: 0x01)
        let r = decode(b, state: &st, spec: penPartner)
        let pen = r.first { if case .pen = $0 { return true }; return false }
        guard case .pen(let pt) = pen else { return XCTFail() }
        XCTAssertEqual(pt.mouseWheelDelta, -1)
    }

    func testMouseWheelNegativeByte() {
        var st = GraphireDecoder.State()
        // d[6]=0xFF → -(signed)-1 = +1
        let b = makePen(status: 0x80 | 0x40, byte6: 0xFF)
        let r = decode(b, state: &st, spec: penPartner)
        let pen = r.first { if case .pen = $0 { return true }; return false }
        guard case .pen(let pt) = pen else { return XCTFail() }
        XCTAssertEqual(pt.mouseWheelDelta, 1)
    }

    /// Graphire 4 and Bamboo Fun mice send the wheel in d[7] bits 0–2 and
    /// leave d[6] for distance.
    func testG4MouseWheelFromByte7() {
        for (byte7, expected) in [(UInt8(0x01), -1), (0x07, 1), (0x00, 0)] {
            var st = GraphireDecoder.State()
            let b = makePen(status: 0x80 | 0x40, byte6: 0x2A, byte7: byte7)
            guard case .pen(let pt)? = decode(b, state: &st).first(where: {
                if case .pen = $0 { return true }; return false
            }) else { return XCTFail() }
            XCTAssertEqual(pt.mouseWheelDelta, expected, "d[7]=0x\(String(byte7, radix: 16))")
        }
    }

    // MARK: - Hover distance

    func testHoverDistanceFromByte7Low6Bits() {
        var st = GraphireDecoder.State()
        // Padless models only: d[7] & 0x3F; 0x2A → 42. Pad models carry button bits there.
        let b = makePen(status: 0x80, byte7: 0x2A)
        let r = decode(b, state: &st, spec: penPartner)
        let pen = r.first { if case .pen = $0 { return true }; return false }
        guard case .pen(let pt) = pen else { return XCTFail() }
        XCTAssertEqual(pt.hoverDistance, 0x2A)
    }

    // MARK: - Proximity exit

    func testProximityExitEmitsCachedCoords() {
        var st = GraphireDecoder.State()
        // Enter at known position.
        _ = decode(makePen(status: 0x80, xLow: 0x34, xHigh: 0x12, yLow: 0x78, yHigh: 0x56), state: &st)
        XCTAssertTrue(st.prevInProximity)

        // Exit: prox bit (0x80) clear.
        let exit = makePen(status: 0x00)
        let r = decode(exit, state: &st)
        let pen = r.first { if case .pen = $0 { return true }; return false }
        guard case .pen(let pt) = pen else { return XCTFail("expected exit .pen") }
        XCTAssertFalse(pt.inProximity)
        XCTAssertEqual(pt.x, 0x1234)
        XCTAssertEqual(pt.y, 0x5678)
        XCTAssertEqual(pt.pressure, 0)
    }

    // MARK: - G4 pad buttons

    func testG4PadBothButtonsSet() {
        var st = GraphireDecoder.State()
        // d[7]: bit 6=BTN_BACK, bit 7=BTN_FORWARD → 0xC0 sets both
        let b = makePen(status: 0x00, byte7: 0xC0)
        let r = decode(b, state: &st, spec: graphire4)
        let auxResult = r.first { if case .aux = $0 { return true }; return false }
        guard case .aux(let aux) = auxResult else { return XCTFail("expected .aux") }
        XCTAssertTrue(aux.buttons[0])   // BTN_BACK (0x40)
        XCTAssertTrue(aux.buttons[1])   // BTN_FORWARD (0x80)
    }

    /// The pad reads while the mouse is on the tablet; its wheel is d[7]
    /// bits 0–2, below the pad's.
    func testG4PadWhileMouseInRange() {
        var st = GraphireDecoder.State()
        let r = decode(makePen(status: 0x80 | 0x40, byte7: 0xC0 | 0x01), state: &st, spec: graphire4)
        guard case .aux(let aux)? = r.first(where: { if case .aux = $0 { return true }; return false })
        else { return XCTFail("expected .aux") }
        XCTAssertEqual(Array(aux.buttons.prefix(2)), [true, true])
        guard case .pen(let pt)? = r.first(where: { if case .pen = $0 { return true }; return false })
        else { return XCTFail("expected .pen") }
        XCTAssertEqual(pt.mouseWheelDelta, -1)
    }

    func testG4PadSingleButtonBack() {
        var st = GraphireDecoder.State()
        // Only bit 6 set
        let b = makePen(status: 0x00, byte7: 0x40)
        let r = decode(b, state: &st, spec: graphire4)
        let auxResult = r.first { if case .aux = $0 { return true }; return false }
        guard case .aux(let aux) = auxResult else { return XCTFail("expected .aux") }
        XCTAssertTrue(aux.buttons[0])
        XCTAssertFalse(aux.buttons[1])
    }

    /// The bytes a CTE-440 sent rolling its wheel up (0x08) and down (0x38),
    /// from a public OpenTabletDriver report (#5313), and the extremes of the
    /// signed 3-bit step.
    func testG4PadWheelSteps() {
        for (byte7, expected) in [(UInt8(0x08), 1), (0x38, -1), (0x18, 3), (0x20, -4), (0x00, 0)] {
            var st = GraphireDecoder.State()
            let r = decode(makePen(status: 0x00, byte7: byte7), state: &st, spec: graphire4)
            let steps = r.compactMap { result -> Int? in
                if case .wheel(index: 0, let delta) = result { return delta }
                return nil
            }
            XCTAssertEqual(steps, expected == 0 ? [] : [expected], "d[7]=0x\(String(byte7, radix: 16))")
        }
    }

    /// The wheel shares d[7] with the buttons and the pen's pressure bits.
    func testG4PadWheelLeavesButtonsAndPressure() {
        var st = GraphireDecoder.State()
        // Pen touching, pressure high bits 0b11, BTN_FORWARD, wheel up.
        let r = decode(makePen(status: 0x81, byte6: 0xFF, byte7: 0x80 | 0x08 | 0x03), state: &st, spec: graphire4)
        guard case .aux(let aux)? = r.first(where: { if case .aux = $0 { return true }; return false })
        else { return XCTFail("expected .aux") }
        XCTAssertEqual(aux.buttons, [false, true])
        guard case .pen(let pt)? = r.first(where: { if case .pen = $0 { return true }; return false })
        else { return XCTFail("expected .pen") }
        XCTAssertEqual(pt.pressure, 511)
        XCTAssertTrue(r.contains { if case .wheel(index: 0, delta: 1) = $0 { return true }; return false })
    }

    /// A four-button model's buttons share the wheel's bits; a short report
    /// from one must not turn into wheel steps.
    func testNoWheelFromFourButtonModels() {
        let bambooFun = DigitizerSpec(
            maxX: 14760, maxY: 9225, maxPressure: 511,
            buttonCount: 4, hasTilt: false, hasDualRings: false,
            isPenDisplay: false, ringSlotCount: 0)
        var st = GraphireDecoder.State()
        let r = decode(makePen(status: 0x00, byte7: 0x38), state: &st, spec: bambooFun)
        XCTAssertFalse(r.contains { if case .wheel = $0 { return true }; return false })
    }

    func testNoPadOnPenPartner() {
        var st = GraphireDecoder.State()
        // PenPartner has buttonCount=0 → no pad even when not in proximity
        let b = makePen(status: 0x00, byte7: 0xC0)
        let r = decode(b, state: &st, spec: penPartner)
        let auxResult = r.first { if case .aux = $0 { return true }; return false }
        XCTAssertNil(auxResult, "PenPartner should produce no pad event")
    }
    // MARK: - WACOM_MO (Bamboo Fun CTE-650) — real capture, issue #20

    // CTE-650: 4 pad buttons + ring, 9-byte reports.
    private let bambooFun = DigitizerSpec(
        maxX: 21648, maxY: 13530, maxPressure: 511,
        buttonCount: 4, hasTilt: false, hasDualRings: false,
        isPenDisplay: false, ringSlotCount: 4)

    private func pen(_ results: [DecodeResult]) -> TabletPoint? {
        for r in results { if case .pen(let p) = r { return p } }
        return nil
    }

    func testCTE650TipIsPenAndEraserIsEraser() {
        // Status 0x91 = in range, pen, tip down; 0xB1 = eraser down.
        var st = GraphireDecoder.State()
        let tip = pen(decode([0x02, 0x91, 0x42, 0x1F, 0x92, 0x1A, 0xFE, 0x01, 0x00],
                             state: &st, spec: bambooFun))
        XCTAssertEqual(tip?.inProximity, true)
        XCTAssertEqual(tip?.eraser, false)
        XCTAssertEqual(tip?.pressure, 510)
        XCTAssertEqual(tip?.x, 0x1F42)

        var st2 = GraphireDecoder.State()
        let eraser = pen(decode([0x02, 0xB1, 0x42, 0x1F, 0x92, 0x1A, 0x20, 0x00, 0x00],
                                state: &st2, spec: bambooFun))
        XCTAssertEqual(eraser?.inProximity, true)
        XCTAssertEqual(eraser?.eraser, true)
    }

    func testCTE650PadButtonsAndRing() {
        var st = GraphireDecoder.State()
        // Out of range; lower-left FN (0x20) held, finger on ring at position 71.
        let r = decode([0x02, 0x00, 0, 0, 0, 0, 0, 0x20, 0xC7], state: &st, spec: bambooFun)
        let auxResult = r.first { if case .aux = $0 { return true }; return false }
        guard case .aux(let aux) = auxResult else { return XCTFail("expected .aux") }
        XCTAssertEqual(aux.buttons, [false, false, true, false])
        XCTAssertTrue(aux.touchRingActive)
        XCTAssertEqual(aux.touchRingPosition, 71)
    }
    func testCTE650PadWhilePenHovers() {
        // Status 0x90 = pen hovering; > (0x10) held in d[7].
        var st = GraphireDecoder.State()
        let r = decode([0x02, 0x90, 0x42, 0x1F, 0x92, 0x1A, 0x00, 0x10, 0x00],
                       state: &st, spec: bambooFun)
        XCTAssertEqual(pen(r)?.hoverDistance, 0)
        let auxResult = r.first { if case .aux = $0 { return true }; return false }
        guard case .aux(let aux) = auxResult else { return XCTFail("expected .aux") }
        XCTAssertEqual(aux.buttons, [false, true, false, false])
    }
}

// MARK: - Registry rows the kernel and Wacom both class as Graphire

extension GraphireDecoderTests {
    func testGraphireFamilyRowsUseGraphireParserAndDecodePen() throws {
        for pid in [0x0069, 0x006A, 0x006B] {
            let row = try XCTUnwrap(WacomDeviceRegistry.spec(for: pid))
            XCTAssertEqual(row.format, .graphire, "0x\(String(pid, radix: 16))")
            var st = GraphireDecoder.State()
            let tip = pen(decode([0x02, 0x91, 0x42, 0x0F, 0x92, 0x0A, 0x40, 0x01],
                                 state: &st, spec: row.digitizerSpec))
            XCTAssertEqual(tip?.inProximity, true)
            XCTAssertEqual(tip?.eraser, false)
            XCTAssertEqual(tip?.x, 0x0F42)
            XCTAssertEqual(tip?.pressure, min(0x140, row.maxPressure))
        }
    }
}

// MARK: - Contact follows the tablet's tip bit

extension GraphireDecoderTests {
    private func pressures(_ reports: [[UInt8]], pid: Int) throws -> [Int?] {
        let spec = try XCTUnwrap(WacomDeviceRegistry.spec(for: pid)).digitizerSpec
        var st = GraphireDecoder.State()
        return reports.map { pen(decode($0, state: &st, spec: spec))?.pressure }
    }

    /// Graphire 3: the report after a lift still carries pressure 30.
    func testGraphire3LiftStragglerIsNotContact() throws {
        let p = try pressures([
            [0x02, 0x91, 0x65, 0x0F, 0xD0, 0x18, 0x6E, 0x00],
            [0x02, 0x90, 0x68, 0x0F, 0xD5, 0x18, 0x1E, 0x00],
        ], pid: 0x0013)
        XCTAssertEqual(p, [110, 0])
    }

    /// Graphire 3 eraser: pressure 2 one report before it touches, far from
    /// where it lands.
    func testGraphire3EraserApproachIsNotContact() throws {
        let spec = try XCTUnwrap(WacomDeviceRegistry.spec(for: 0x0013)).digitizerSpec
        var st = GraphireDecoder.State()
        let before = pen(decode([0x02, 0xB0, 0x46, 0x12, 0xEE, 0x0F, 0x02, 0x00], state: &st, spec: spec))
        let down = pen(decode([0x02, 0xB1, 0x71, 0x11, 0xAD, 0x0F, 0x48, 0x01], state: &st, spec: spec))
        XCTAssertEqual(before?.pressure, 0)
        XCTAssertEqual(down?.pressure, 328)
        XCTAssertEqual(down?.eraser, true)
    }

    /// Bamboo (MTE-450): pressure climbs 15, 57 before the tablet counts the
    /// touch at 92.
    func testBambooApproachPressureWaitsForTipBit() throws {
        let p = try pressures([
            [0x02, 0x90, 0x3D, 0x18, 0x62, 0x12, 0x0F, 0x00, 0x00],
            [0x02, 0x90, 0x3E, 0x18, 0x62, 0x12, 0x39, 0x00, 0x00],
            [0x02, 0x91, 0x3D, 0x18, 0x62, 0x12, 0x5C, 0x00, 0x00],
        ], pid: 0x0065)
        XCTAssertEqual(p, [0, 0, 92])
    }

    // MARK: - Graphire Wireless (Bluetooth, report 0x03)

    private var graphireBT: DigitizerSpec { WacomDeviceRegistry.spec(for: 0x0081)!.digitizerSpec }

    private func auxButtons(_ results: [DecodeResult]) -> [Bool]? {
        for case .aux(let a) in results { return a.buttons }
        return nil
    }

    func testGraphireWirelessReadsReport3Only() {
        var st = GraphireDecoder.State()
        XCTAssertNil(pen(decode(makePen(status: 0x81), state: &st, spec: graphireBT)), "report 2 isn't its pen")
        var usb = GraphireDecoder.State()
        XCTAssertNil(pen(decode([0x03, 0x81, 0, 0, 0, 0, 0, 0], state: &usb)), "report 3 isn't a USB Graphire's pen")
    }

    func testGraphireWirelessPressureTakesItsTopBitFromStatus() {
        var st = GraphireDecoder.State()
        // In range, touching, status bit 3 set: 0x100 | 0x2C.
        let p = pen(decode([0x03, 0x89, 0x10, 0x20, 0x30, 0x0D, 0x2C, 0x1C], state: &st, spec: graphireBT))
        XCTAssertEqual(p?.pressure, 0x12C)
        XCTAssertEqual(p?.x, 0x2010)
        XCTAssertEqual(p?.y, 0x0D30)
        XCTAssertEqual(p?.hoverDistance, 0, "byte 7 holds keys and battery, not distance")
    }

    func testGraphireWirelessKeysAreBits1And0() {
        var st = GraphireDecoder.State()
        XCTAssertEqual(auxButtons(decode([0x03, 0x00, 0, 0, 0, 0, 0, 0x1E], state: &st, spec: graphireBT)), [true, false])
        XCTAssertEqual(auxButtons(decode([0x03, 0x00, 0, 0, 0, 0, 0, 0x1D], state: &st, spec: graphireBT)), [false, true])
    }

    func testGraphireWirelessBatteryOnlyOnChange() {
        var st = GraphireDecoder.State()
        func battery(_ byte7: UInt8) -> (Int, Bool)? {
            for case .battery(let percent, let charging) in decode(
                [0x03, 0x00, 0, 0, 0, 0, 0, byte7], state: &st, spec: graphireBT) { return (percent, charging) }
            return nil
        }
        XCTAssertEqual(battery(0x10).map { $0.0 }, 66, "level 4 of 6")
        XCTAssertNil(battery(0x10), "unchanged")
        let plugged = battery(0x1C)
        XCTAssertEqual(plugged?.0, 100)
        XCTAssertEqual(plugged?.1, true, "level 7 is plugged in")
    }

    func testGraphireWirelessMouseWheel() {
        var st = GraphireDecoder.State()
        // Mouse with wheel (tool 2), wheel bit 0: one step down.
        let p = pen(decode([0x03, 0xC0, 0, 0, 0, 0, 0x01, 0x1C], state: &st, spec: graphireBT))
        XCTAssertEqual(p?.mouseWheelDelta, -1)
        XCTAssertEqual(pen(decode([0x03, 0xC0, 0, 0, 0, 0, 0x02, 0x1C], state: &st, spec: graphireBT))?.mouseWheelDelta, 1)
    }

    func testGraphireWirelessRowSwitchesOnOverBluetooth() {
        let spec = WacomDeviceRegistry.spec(for: 0x0081)
        XCTAssertEqual(spec?.quirks.initOverBluetooth, true)
        XCTAssertEqual(spec?.initSteps, [.featureReport([0x03, 0x00]), .featureReport([0x06, 0x00])])
        XCTAssertNil(spec?.mouseModeRestore)
    }
}
