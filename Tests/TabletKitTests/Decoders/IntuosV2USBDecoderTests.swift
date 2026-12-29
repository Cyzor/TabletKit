// TabletKit — HID decoder layer for drawing tablets
// SPDX-FileCopyrightText: 2026 TabletKit contributors
// SPDX-License-Identifier: MPL-2.0
//
// IntuosV2 USB-path decoder fixtures.
//
// Covers the report IDs the Bluetooth tests don't:
//   • 0x10 — standard USB pen report (192 bytes; the main path for PTH-660/860 over USB)
//   • 0x11 — aux / express-key + touch-ring report
//   • 0x1E — offset pen report (driver-compatibility mode)
//   • 0x01 — short cordless-mouse button report (length ≤ 8)
//
// The proximity-exit state machine on the 0x10 path differs from the 0x80 BT path
// (status bits 6 and 5, not frame-flag bit 7/6/5), and the existing BT fixtures
// don't exercise it. These tests lock in the dispatch, the genuine vs boundary
// exit behavior, and the pen / mouse / aux sub-paths.
import XCTest
@_spi(TabletKitInternals) @testable import TabletKit

final class IntuosV2USBDecoderTests: XCTestCase {

    private let pth660 = DigitizerSpec(
        maxX: 62200, maxY: 43200, maxPressure: 8191,
        buttonCount: 8, hasTilt: true, hasDualRings: false,
        isPenDisplay: false, ringSlotCount: 4,
        // Descriptor-confirmed from a live PTH-660 USB capture (2026-09-05):
        // report 0x10's X/Y Tilt usages declare logical/physical [-64, 63],
        // unit 0x14 (degrees) — matching the BT path's hardware-measured ±64.
        tiltMaxDegrees: 64.0)

    /// Cintiq Pro 22 (DTH-227): no registry tilt scale, so the alternate
    /// report's ±90 fallback applies.
    private let dth227 = DigitizerSpec(
        maxX: 96012, maxY: 54356, maxPressure: 8191,
        buttonCount: 0, hasTilt: true, hasDualRings: false,
        isPenDisplay: true, ringSlotCount: 4)

    private func decode(
        _ bytes: [UInt8], state: inout IntuosV2Decoder.State,
        family: DeviceFamily = .intuosProGen2, spec: DigitizerSpec? = nil
    ) -> [DecodeResult] {
        let decoder = IntuosV2Decoder()
        let spec = spec ?? pth660
        return HIDReport.withReport(bytes) { report -> [DecodeResult] in
            decoder.decode(
                report: report,
                spec: spec, state: &state, deviceFamily: family)
        }
    }

    /// Build a 192-byte USB pen report (Report ID 0x10) with `status` in byte 1
    /// and `toolCode` written at bytes [21:22]. Caller mutates further.
    private func make0x10(status: UInt8 = 0x60, toolCode: UInt16 = 0x0842) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 192)
        bytes[0] = 0x10
        bytes[1] = status
        bytes[21] = UInt8(toolCode & 0xFF)
        bytes[22] = UInt8((toolCode >> 8) & 0xFF)
        return bytes
    }

    // MARK: - Dispatch

    func testShort0x10ReportRejected() {
        var state = IntuosV2Decoder.State()
        var bytes = [UInt8](repeating: 0, count: 11)
        bytes[0] = 0x10
        XCTAssertTrue(decode(bytes, state: &state).isEmpty)
    }

    func testShort0x01EmitsMouseButton() {
        // Report ID 0x01 with length ≤ 8 is the cordless-mouse button report.
        var state = IntuosV2Decoder.State()
        let bytes: [UInt8] = [0x01, 0x05, 0, 0]  // L + M buttons down
        let results = decode(bytes, state: &state)
        guard case .mouseButton(let mask)? = results.first else {
            return XCTFail("Expected .mouseButton, got \(results)")
        }
        XCTAssertEqual(mask, 0x05)
    }

    // MARK: - 0x10 pen path: eraser end

    private func penPoints(_ results: [DecodeResult]) -> [TabletPoint] {
        results.compactMap { if case .pen(let p) = $0 { return p } else { return nil } }
    }

    func testHoveringEraserReportsEraser() {
        // 0x10 Invert (eraser end in range) without 0x08 Eraser (pressed).
        var state = IntuosV2Decoder.State()
        let points = penPoints(decode(make0x10(status: 0x70), state: &state))
        XCTAssertEqual(points.last?.eraser, true)
    }

    func testWeakFrameKeepsEraser() {
        // A strong hovering-eraser frame, then a weak one (prox without
        // confidence) at the edge of range: the eraser must not drop out.
        var state = IntuosV2Decoder.State()
        _ = decode(make0x10(status: 0x70), state: &state)
        let weak = penPoints(decode(make0x10(status: 0x40), state: &state))
        XCTAssertEqual(weak.last?.eraser, true)
    }

    func testWeakFrameKeepsHeldButton() {
        var state = IntuosV2Decoder.State()
        XCTAssertEqual(penPoints(decode(make0x10(status: 0x64), state: &state)).last?.penButton2, true)
        XCTAssertEqual(penPoints(decode(make0x10(status: 0x40), state: &state)).last?.penButton2, true)
        XCTAssertEqual(penPoints(decode(make0x10(status: 0x60), state: &state)).last?.penButton2, false)
        XCTAssertEqual(penPoints(decode(make0x10(status: 0x40), state: &state)).last?.penButton2, false)
    }

    // MARK: - 0x10 pen path: tool identity

    func testToolEnterOnFirstSightOfToolCode() {
        var state = IntuosV2Decoder.State()
        // Need length >= 27 for tool extraction; default make0x10 gives 192.
        // Set a serial so the toolChanged branch picks up the serial path.
        var bytes = make0x10(status: 0x60, toolCode: 0x0842)
        bytes[17] = 0x12; bytes[18] = 0x34; bytes[19] = 0x56; bytes[20] = 0x78
        let results = decode(bytes, state: &state)

        let toolEnter = results.compactMap { r -> ToolIdentity? in
            if case .toolEnter(let t) = r { return t } else { return nil }
        }.first
        XCTAssertEqual(toolEnter?.toolCode, 0x0842)
        XCTAssertEqual(toolEnter?.serial, 0x78563412)
        XCTAssertFalse(toolEnter?.isEraser ?? true)
        XCTAssertFalse(toolEnter?.isMouse ?? true)
        XCTAssertEqual(state.lastToolCode, 0x0842)
    }

    /// The four bytes after the serial are the pen's whole ID. Two pens can
    /// share its low 16 bits.
    func testFullToolIDTellsPensApart() throws {
        for (id, code, name) in [
            (UInt32(0x0010_0842), UInt16(0x0842), "Pro Pen 2"), (0x0011_0842, 0x1842, "Pro Pen Slim"),
            (0x0010_8842, 0x8842, "Pro Pen 3D"), (0x0011_6802, 0x1E02, "Pro Pen"), (0x0011_0804, 0x1804, "Art Pen"),
        ] {
            var bytes = make0x10(status: 0x60)
            for i in 0..<4 { bytes[21 + i] = UInt8(truncatingIfNeeded: id >> (8 * UInt32(i))) }
            bytes[17] = 0x01
            var state = IntuosV2Decoder.State()
            let results = decode(bytes, state: &state)
            guard case .toolEnter(let tool)? = results.first(where: { if case .toolEnter = $0 { true } else { false } })
            else { return XCTFail("no pen announced for \(name)") }
            XCTAssertEqual(tool.toolCode, code, name)
            XCTAssertFalse(tool.isEraser, name)
            XCTAssertEqual(ToolCatalog.name(forToolCode: tool.toolCode), name)
        }
    }

    // MARK: - 0x10 pen path: coordinate + pressure decode

    func testPenCoordinatesPressureAndButtonsDecoded() {
        var state = IntuosV2Decoder.State()
        state.lastToolCode = 0x0842  // skip toolEnter
        state.currentToolCode = 0x0842
        state.prevInProximity = true

        var bytes = make0x10(status: 0x66, toolCode: 0x0842)  // prox + conf + btn1 + btn2
        bytes[2] = 0xD0; bytes[3] = 0x07; bytes[4] = 0x00  // x = 2000 (24-bit LE)
        bytes[5] = 0xB8; bytes[6] = 0x0B; bytes[7] = 0x00  // y = 3000
        bytes[8] = 0xFF; bytes[9] = 0x07                    // pressure = 0x7FF = 2047
        bytes[10] = 32                                       // tiltX = 32/64 = 0.5
        bytes[11] = UInt8(bitPattern: -32)                   // tiltY = -32/64 = -0.5

        let results = decode(bytes, state: &state)
        let pen = results.compactMap { r -> TabletPoint? in
            if case .pen(let p) = r { return p } else { return nil }
        }.first
        XCTAssertEqual(pen?.x, 2000)
        XCTAssertEqual(pen?.y, 3000)
        XCTAssertEqual(pen?.pressure, 2047)
        XCTAssertEqual(pen?.penButton1, true)
        XCTAssertEqual(pen?.penButton2, true)
        XCTAssertEqual(pen?.inProximity, true)
        XCTAssertEqual(pen?.tiltX ?? 0, 32.0 / 64.0, accuracy: 0.001)
        XCTAssertEqual(pen?.tiltY ?? 0, -32.0 / 64.0, accuracy: 0.001)
    }

    // MARK: - 0x10 pen path: Intuos4 Grip Pen

    /// The Intuos4 Grip Pen on a PTH-860 packs its barrel buttons into
    /// pressure: 2048 for the lower, 4096 for the upper, over 11 bits of
    /// its own pressure. Values from PTH-860 recordings.
    /// A pen that has already proved it packs, unless `proven` is false.
    private func gripPen(status: UInt8, pressure: Int, proven: Bool = true) -> TabletPoint? {
        var state = gripPenState(serial: 0, proven: proven)
        return gripPenFrame(status: status, pressure: pressure, serial: 0, state: &state)
    }

    private func gripPenState(serial: UInt32, proven: Bool) -> IntuosV2Decoder.State {
        var state = IntuosV2Decoder.State()
        state.lastToolCode = 0x0802
        state.currentToolCode = 0x0802
        state.lastSerial = serial
        state.prevInProximity = true
        if proven { state.packingGripPens.insert(serial) }
        return state
    }

    private func gripPenFrame(
        status: UInt8, pressure: Int, serial: UInt32, state: inout IntuosV2Decoder.State
    ) -> TabletPoint? {
        var bytes = make0x10(status: status, toolCode: 0x0802)
        bytes[8] = UInt8(pressure & 0xFF); bytes[9] = UInt8(pressure >> 8)
        bytes[16] = 16
        for i in 0..<4 { bytes[17 + i] = UInt8(truncatingIfNeeded: serial >> (i * 8)) }
        return decode(bytes, state: &state).compactMap { r -> TabletPoint? in
            if case .pen(let p) = r { return p } else { return nil }
        }.first
    }

    /// Two Grip Pens share tool code 0x0802 on a PTH-860. One packs its
    /// buttons into pressure; the other sends native 13-bit pressure, which
    /// crosses the button bits on a firm press. Raw values from captures of
    /// each; the serials are made up.
    private let packingPen: UInt32 = 0x1A2B_3C4D
    private let nativePen: UInt32 = 0x5E6F_7081

    func testNativeGripPenFirmPressIsPressureNotButtons() {
        var state = gripPenState(serial: nativePen, proven: false)
        // A firm tap and its lift, as the native pen reported them.
        for raw in [2073, 792, 2517, 1272, 6155, 5926, 3285, 2285, 520] {
            let pen = gripPenFrame(status: 0x61, pressure: raw, serial: nativePen, state: &state)
            XCTAssertEqual(pen?.pressure, raw, "native pressure \(raw) passes through")
            XCTAssertEqual(pen?.penButton1, false, "no lower button at \(raw)")
            XCTAssertEqual(pen?.penButton2, false, "no upper button at \(raw)")
        }
        XCTAssertFalse(state.packingGripPens.contains(nativePen))
    }

    func testNativeGripPenLandingOnAButtonValueKeepsItsPressure() {
        var state = gripPenState(serial: nativePen, proven: false)
        _ = gripPenFrame(status: 0x61, pressure: 2040, serial: nativePen, state: &state)
        let exact = gripPenFrame(status: 0x61, pressure: 2048, serial: nativePen, state: &state)
        XCTAssertEqual(exact?.pressure, 2040, "one exact frame holds the last pressure")
        XCTAssertEqual(exact?.penButton1, false)
        let next = gripPenFrame(status: 0x61, pressure: 2056, serial: nativePen, state: &state)
        XCTAssertEqual(next?.pressure, 2056)
        XCTAssertFalse(state.packingGripPens.contains(nativePen))
    }

    func testPackingGripPenProvesItselfWithAHeldButton() {
        var state = gripPenState(serial: packingPen, proven: false)
        // Hovering with the lower button held: exactly 2048 with the tip bit.
        for frame in 1..<IntuosV2Decoder.gripPenProofFrames {
            let pen = gripPenFrame(status: 0x61, pressure: 2048, serial: packingPen, state: &state)
            XCTAssertEqual(pen?.pressure, 0, "frame \(frame) before proof reports no pressure")
            XCTAssertEqual(pen?.penButton1, false, "frame \(frame) before proof reports no button")
        }
        let proved = gripPenFrame(status: 0x61, pressure: 2048, serial: packingPen, state: &state)
        XCTAssertEqual(proved?.penButton1, true, "the proving frame reads the button")
        XCTAssertEqual(proved?.pressure, 0)
        XCTAssertTrue(state.packingGripPens.contains(packingPen))

        // After proof, a press with the button held keeps its own pressure.
        let pressing = gripPenFrame(status: 0x61, pressure: 4012, serial: packingPen, state: &state)
        XCTAssertEqual(pressing?.penButton1, true)
        XCTAssertEqual(pressing?.pressure, (4012 - 2048) * 8191 / 2047)
    }

    func testGripPenProofRequiresOneValueInARow() {
        var state = gripPenState(serial: packingPen, proven: false)
        for raw in [2048, 2048, 4096, 4096, 1000, 2048, 2048] {
            _ = gripPenFrame(status: 0x61, pressure: raw, serial: packingPen, state: &state)
        }
        XCTAssertFalse(state.packingGripPens.contains(packingPen), "no value ran three frames in a row")
        let upper = gripPenFrame(status: 0x60, pressure: 4096, serial: packingPen, state: &state)
        XCTAssertEqual(upper?.penButton2, false, "frames without the tip bit don't count")
    }

    func testGripPenProofIsPerPen() {
        var state = gripPenState(serial: packingPen, proven: true)
        state.lastSerial = nativePen
        let native = gripPenFrame(status: 0x61, pressure: 4102, serial: nativePen, state: &state)
        XCTAssertEqual(native?.pressure, 4102, "another Grip Pen isn't unpacked for the first one's proof")
        XCTAssertEqual(native?.penButton2, false)
    }

    func testGripPenHoveringButtonsAreButtonsNotTip() {
        let lower = gripPen(status: 0x61, pressure: 2048)
        XCTAssertEqual(lower?.penButton1, true)
        XCTAssertEqual(lower?.penButton2, false)
        XCTAssertEqual(lower?.pressure, 0)

        let upper = gripPen(status: 0x61, pressure: 4096)
        XCTAssertEqual(upper?.penButton1, false)
        XCTAssertEqual(upper?.penButton2, true)
        XCTAssertEqual(upper?.pressure, 0)
    }

    func testGripPenButtonsWhileTouchingKeepTipPressure() {
        let lower = gripPen(status: 0x61, pressure: 4012)
        XCTAssertEqual(lower?.penButton1, true)
        XCTAssertEqual(lower?.pressure, (4012 - 2048) * 8191 / 2047)

        let upper = gripPen(status: 0x61, pressure: 6108)
        XCTAssertEqual(upper?.penButton2, true)
        XCTAssertEqual(upper?.pressure, (6108 - 4096) * 8191 / 2047)
    }

    func testGripPenFullPressureReachesTabletRange() {
        let pen = gripPen(status: 0x61, pressure: 2047)
        XCTAssertEqual(pen?.pressure, 8191)
        XCTAssertEqual(pen?.penButton1, false)
        XCTAssertEqual(pen?.penButton2, false)
    }

    func testGripPenEraserPressureIsNotButtons() {
        let pen = gripPen(status: 0x71, pressure: 4878)  // invert + tip
        XCTAssertEqual(pen?.eraser, true)
        XCTAssertEqual(pen?.pressure, 4878)
        XCTAssertEqual(pen?.penButton1, false)
        XCTAssertEqual(pen?.penButton2, false)
    }

    func testProPen2PressureAboveElevenBitsIsPressure() {
        var state = IntuosV2Decoder.State()
        state.lastToolCode = 0x0842
        state.currentToolCode = 0x0842
        state.prevInProximity = true
        var bytes = make0x10(status: 0x61, toolCode: 0x0842)
        bytes[8] = 0x00; bytes[9] = 0x10  // 4096
        let pen = decode(bytes, state: &state).compactMap { r -> TabletPoint? in
            if case .pen(let p) = r { return p } else { return nil }
        }.first
        XCTAssertEqual(pen?.pressure, 4096)
        XCTAssertEqual(pen?.penButton2, false)
    }

    func testEraserBitFromStatusEmittedOnPen() {
        var state = IntuosV2Decoder.State()
        state.lastToolCode = 0x0842
        state.currentToolCode = 0x0842

        let bytes = make0x10(status: 0x68, toolCode: 0x0842)  // prox + conf + eraser
        let results = decode(bytes, state: &state)
        let pen = results.compactMap { r -> TabletPoint? in
            if case .pen(let p) = r { return p } else { return nil }
        }.first
        XCTAssertEqual(pen?.eraser, true)
    }

    // MARK: - 0x10 pen path: proximity exit state machine

    func testGenuineProximityExitPreservesCachedTiltAndRotation() {
        // status = 0x00 (neither prox nor highConf set) → kernel "genuine exit" signal.
        // Cached lastTiltX/Y/Rotation should ride along on the exit event so the
        // app's last frame doesn't snap to (0,0)/0°.
        var state = IntuosV2Decoder.State()
        state.prevInProximity = true
        state.lastX = 12345
        state.lastY = 6789
        state.lastTiltX = 0.5
        state.lastTiltY = -0.25
        state.lastRotation = 137.0
        state.lastToolCode = 0x1804  // Art Pen so rotation is meaningful

        let bytes = make0x10(status: 0x00, toolCode: 0)  // zero toolCode → no overwrite
        let results = decode(bytes, state: &state)

        let pen = results.compactMap { r -> TabletPoint? in
            if case .pen(let p) = r { return p } else { return nil }
        }.first
        XCTAssertNotNil(pen)
        XCTAssertEqual(pen?.inProximity, false)
        XCTAssertEqual(pen?.pressure, 0)
        XCTAssertEqual(pen?.x, 12345)
        XCTAssertEqual(pen?.y, 6789)
        XCTAssertEqual(pen?.tiltX ?? 0, 0.5, accuracy: 0.001)
        XCTAssertEqual(pen?.tiltY ?? 0, -0.25, accuracy: 0.001)
        XCTAssertEqual(pen?.rotation ?? 0, 137.0, accuracy: 0.001)
        XCTAssertFalse(state.prevInProximity)
        XCTAssertEqual(state.lastTiltX, 0.0, "Cached tilt must be cleared after exit")
        XCTAssertEqual(state.lastRotation, 0.0)
    }

    func testBoundaryNoiseBelowThresholdPassesThroughCachedTilt() {
        // status = 0x40 (prox=1, highConf=0) is Art Pen rotation-sensor oscillation.
        // Below exit threshold, the decoder should emit cached tilt/rotation so the
        // azimuth doesn't snap to 0° on every low-confidence frame.
        var state = IntuosV2Decoder.State()
        state.prevInProximity = true
        state.exitFrameCount = 0
        state.hasValidTiltFrame = true
        state.lastTiltX = 0.3
        state.lastTiltY = 0.4
        state.lastRotation = 90.0
        state.lastX = 1000
        state.lastY = 2000
        state.lastToolCode = 0x0842

        let bytes = make0x10(status: 0x40, toolCode: 0)
        let results = decode(bytes, state: &state)

        let pen = results.compactMap { r -> TabletPoint? in
            if case .pen(let p) = r { return p } else { return nil }
        }.first
        XCTAssertNotNil(pen, "Below-threshold boundary frames should still emit a pen event")
        XCTAssertEqual(pen?.inProximity, true)
        XCTAssertEqual(pen?.pressure, 0)
        XCTAssertEqual(pen?.x, 1000)
        XCTAssertEqual(pen?.tiltX ?? 0, 0.3, accuracy: 0.001, "Cached tiltX must survive boundary noise")
        XCTAssertEqual(pen?.tiltY ?? 0, 0.4, accuracy: 0.001)
        XCTAssertEqual(pen?.rotation ?? 0, 90.0, accuracy: 0.001)
        XCTAssertTrue(state.prevInProximity, "Single boundary frame must not exit proximity")
        XCTAssertEqual(state.exitFrameCount, 1)
    }

    func testBoundaryNoiseExitsAtThreshold() {
        // Three 0x40 frames in a row should trigger the proximity exit on the third.
        var state = IntuosV2Decoder.State()
        state.prevInProximity = true
        state.exitFrameCount = 0
        state.hasValidTiltFrame = true
        state.lastToolCode = 0x0842

        let bytes = make0x10(status: 0x40, toolCode: 0)
        _ = decode(bytes, state: &state)
        XCTAssertTrue(state.prevInProximity)
        _ = decode(bytes, state: &state)
        XCTAssertTrue(state.prevInProximity)
        _ = decode(bytes, state: &state)
        XCTAssertFalse(state.prevInProximity, "Third consecutive boundary frame should exit proximity")
    }

    /// With following on, weak frames move the pen, skip a large jump, and
    /// hold proximity until the follow limit.
    func testBoundaryNoiseFollowsPositionWhenEnabled() {
        EdgeOfRange.senseBandFollowFrames = 5
        defer { EdgeOfRange.senseBandFollowFrames = 0 }
        var state = IntuosV2Decoder.State()
        state.prevInProximity = true
        state.hasValidTiltFrame = true
        state.lastToolCode = 0x0842
        state.lastX = 1000
        state.lastY = 2000
        func weak(_ x: Int, _ y: Int) -> [UInt8] {
            var b = make0x10(status: 0x40, toolCode: 0)
            b[2] = UInt8(x & 0xFF); b[3] = UInt8((x >> 8) & 0xFF); b[4] = UInt8(x >> 16)
            b[5] = UInt8(y & 0xFF); b[6] = UInt8((y >> 8) & 0xFF); b[7] = UInt8(y >> 16)
            return b
        }
        func pen(_ results: [DecodeResult]) -> TabletPoint? {
            for result in results { if case .pen(let p) = result { return p } }
            return nil
        }
        func penX(_ results: [DecodeResult]) -> Int? { pen(results)?.x }
        let first = decode(weak(1010, 2005), state: &state)
        XCTAssertEqual(penX(first), 1010, "A weak frame moves the pen")
        XCTAssertEqual(pen(first)?.weakSignal, true, "A followed weak frame says so")
        XCTAssertEqual(penX(decode(weak(9000, 2005), state: &state)), 1010, "A jump keeps the last position")
        XCTAssertEqual(penX(decode(weak(1030, 2010), state: &state)), 1030)
        _ = decode(weak(1040, 2010), state: &state)
        XCTAssertTrue(state.prevInProximity, "Fourth weak frame stays in range under a limit of 5")
        _ = decode(weak(1050, 2010), state: &state)
        XCTAssertFalse(state.prevInProximity, "Fifth weak frame leaves")
    }

    /// A weak stream that resumes elsewhere moves the pen there once two
    /// frames agree; a lone jump doesn't.
    func testWeakStreamReanchorsWhenTwoFramesAgree() {
        EdgeOfRange.senseBandFollowFrames = 1000
        defer { EdgeOfRange.senseBandFollowFrames = 0 }
        var state = IntuosV2Decoder.State()
        state.prevInProximity = true
        state.hasValidTiltFrame = true
        state.lastToolCode = 0x0862
        state.lastX = 1000
        state.lastY = 1000
        func weak(_ x: Int, _ y: Int) -> [UInt8] {
            var b = make0x10(status: 0x40, toolCode: 0)
            b[2] = UInt8(x & 0xFF); b[3] = UInt8((x >> 8) & 0xFF); b[4] = UInt8(x >> 16)
            b[5] = UInt8(y & 0xFF); b[6] = UInt8((y >> 8) & 0xFF); b[7] = UInt8(y >> 16)
            return b
        }
        func penX(_ results: [DecodeResult]) -> Int? {
            for result in results { if case .pen(let p) = result { return p.x } }
            return nil
        }
        let jump = decode(weak(9000, 9000), state: &state)
        XCTAssertEqual(penX(jump), 1000, "A lone jump keeps the last position")
        XCTAssertEqual(jump.compactMap { (r: DecodeResult) -> Bool? in
            if case .pen(let p) = r { return p.weakSignalHeld } else { return nil } }.first, true,
            "A held weak frame says so")
        XCTAssertEqual(penX(decode(weak(9050, 9020), state: &state)), 9050, "A second agreeing frame moves the pen")
        XCTAssertEqual(penX(decode(weak(9100, 9040), state: &state)), 9100)
    }

    /// While following, an exit frame amid weak frames doesn't end proximity.
    func testExitFrameCountsAsWeakWhileFollowing() {
        EdgeOfRange.senseBandFollowFrames = 5
        defer { EdgeOfRange.senseBandFollowFrames = 0 }
        var state = IntuosV2Decoder.State()
        state.prevInProximity = true
        state.hasValidTiltFrame = true
        state.lastToolCode = 0x0842
        _ = decode(make0x10(status: 0x00, toolCode: 0), state: &state)
        XCTAssertTrue(state.prevInProximity, "An exit frame while following is one more weak frame")
        EdgeOfRange.senseBandFollowFrames = 0
        _ = decode(make0x10(status: 0x00, toolCode: 0), state: &state)
        XCTAssertFalse(state.prevInProximity, "With following off, an exit frame exits at once")
    }

    // MARK: - 0x10 mouse path

    /// Byte 16 is hover distance, as the descriptor declares and a KC-100
    /// capture shows: moving it is no wheel turn.
    func testCordlessMouseHoverDistanceIsNoWheel() {
        var state = IntuosV2Decoder.State()
        var bytes = make0x10(status: 0x60, toolCode: 0x0806)
        bytes[17] = 0x99  // serial
        bytes[16] = 0x05
        _ = decode(bytes, state: &state)
        XCTAssertEqual(state.toolIsMouse, true)

        bytes[16] = 0x3F
        let pen = decode(bytes, state: &state).compactMap { r -> TabletPoint? in
            if case .pen(let p) = r { return p } else { return nil }
        }.first
        XCTAssertNotNil(pen)
        XCTAssertEqual(pen?.mouseWheelDelta, 0)
        XCTAssertEqual(pen?.hoverDistance, 63)
    }

    // MARK: - 0x11 aux report

    func testAuxRingPositionDecodedAndCenterButtonReported() {
        // Layout: [0]=0x11 [1]=mechanical keys [3]=center button [4]=ring position (0x7F = none).
        var state = IntuosV2Decoder.State()
        let bytes: [UInt8] = [
            0x11,
            0x01,  // mechanical key 0 pressed
            0x00,
            0x42,  // center button down (non-zero)
            0x10,  // ring position 16 (active)
            0, 0, 0, 0,
        ]
        let results = decode(bytes, state: &state)
        let aux = results.compactMap { r -> AuxButtons? in
            if case .aux(let a) = r { return a } else { return nil }
        }.first
        XCTAssertNotNil(aux)
        XCTAssertEqual(aux?.touchRingButtonDown, true)
        XCTAssertEqual(aux?.touchRingActive, true)
        XCTAssertEqual(aux?.touchRingPosition, 0x10)
        XCTAssertEqual(aux?.buttons.first, true, "Mechanical key 0 should be set")
    }

    func testAuxRingPositionDropsTouchBit() {
        var state = IntuosV2Decoder.State()
        // PTH-860 capture: 0xA4 while touched reads as position 36.
        let bytes: [UInt8] = [0x11, 0x00, 0x00, 0x00, 0xA4, 0, 0, 0, 0]
        let results = decode(bytes, state: &state)
        let aux = results.compactMap { r -> AuxButtons? in
            if case .aux(let a) = r { return a } else { return nil }
        }.first
        XCTAssertEqual(aux?.touchRingActive, true)
        XCTAssertEqual(aux?.touchRingPosition, 36)
    }

    func testAuxRingInactiveWhenPosition0x7F() {
        var state = IntuosV2Decoder.State()
        let bytes: [UInt8] = [0x11, 0x00, 0x00, 0x00, 0x7F, 0, 0, 0, 0]
        let results = decode(bytes, state: &state)
        let aux = results.compactMap { r -> AuxButtons? in
            if case .aux(let a) = r { return a } else { return nil }
        }.first
        XCTAssertEqual(aux?.touchRingActive, false)
    }

    // MARK: - 0x1E offset pen report
    //
    // Byte layout confirmed 2026-09-08 against a real DTH-227 capture
    // (OpenTabletDriver PR #3858) — see IntuosV2Decoder.decodeOffsetPenReport's
    // doc comment. Proximity is bit 7 of status (report[2]), not bit 5 of
    // report[1] as OTD's own (always-false-in-that-capture) field reads;
    // pressure is plain 16-bit; hover distance and tiltX share byte 11.

    func testOffsetPenReportCoordinatesPressureAndProximity() {
        var state = IntuosV2Decoder.State()
        var bytes = [UInt8](repeating: 0, count: 34)
        bytes[0] = 0x1E
        bytes[2] = 0x82                                    // prox (0x80) + button1 (0x02)
        bytes[3] = 0xD0; bytes[4] = 0x07; bytes[5] = 0x00  // x = 2000
        bytes[6] = 0xB8; bytes[7] = 0x0B; bytes[8] = 0x00  // y = 3000
        bytes[9] = 0xFF; bytes[10] = 0x07                  // pressure = 2047

        let results = decode(bytes, state: &state)
        let pen = results.compactMap { r -> TabletPoint? in
            if case .pen(let p) = r { return p } else { return nil }
        }.first
        XCTAssertEqual(pen?.x, 2000)
        XCTAssertEqual(pen?.y, 3000)
        XCTAssertEqual(pen?.pressure, 2047)
        XCTAssertEqual(pen?.inProximity, true)
        XCTAssertEqual(pen?.penButton1, true, "Status bit1 set → button 1 down")
    }

    func testOffsetPenReportHoveringAloneCountsAsInProximity() {
        var state = IntuosV2Decoder.State()
        var bytes = [UInt8](repeating: 0, count: 34)
        bytes[0] = 0x1E
        bytes[2] = 0x80  // proximity only, no tip switch — hovering, not touching
        let results = decode(bytes, state: &state)
        let pen = results.compactMap { r -> TabletPoint? in
            if case .pen(let p) = r { return p } else { return nil }
        }.first
        XCTAssertEqual(pen?.inProximity, true)
        XCTAssertEqual(pen?.pressure, 0)
        XCTAssertTrue(state.prevInProximity)
    }

    func testOffsetPenReportExitClearsProximity() {
        var state = IntuosV2Decoder.State()
        var enter = [UInt8](repeating: 0, count: 34)
        enter[0] = 0x1E
        enter[2] = 0xC0
        enter[3] = 0x64  // x = 100
        enter[6] = 0xC8  // y = 200
        _ = decode(enter, state: &state)
        XCTAssertTrue(state.prevInProximity)

        var exit = [UInt8](repeating: 0, count: 34)
        exit[0] = 0x1E
        let r = decode(exit, state: &state)
        let pen = r.compactMap { rr -> TabletPoint? in
            if case .pen(let p) = rr { return p } else { return nil }
        }.first
        XCTAssertEqual(pen?.inProximity, false)
        XCTAssertEqual(pen?.x, 100)
        XCTAssertEqual(pen?.y, 200)
        XCTAssertFalse(state.prevInProximity)
    }

    // MARK: - 0x1E real-capture fixtures (DTH-227, OpenTabletDriver PR #3858)
    //
    // Bytes below are taken verbatim from that capture's tablet-data.txt
    // (056a:03d0), a stationary light-pressure touch that ramps to full
    // pressure. Confirms pressure width, hover/tiltX byte-11 aliasing, and
    // the corrected proximity bit against real hardware.

    func testRealCaptureDTH227LightTouchFrame() {
        var state = IntuosV2Decoder.State()
        let b: [UInt8] = [
            0x1E, 0x01, 0xC0, 0x0D, 0x77, 0x01, 0x55, 0xD4, 0x00, 0x00, 0x00,
            0x0C, 0x00, 0x0C, 0x00, 0x00, 0x00, 0x00, 0x00, 0x27, 0x4D, 0x6F,
            0x70, 0x23, 0x00, 0x02, 0x10, 0x00, 0x00, 0x02, 0xE4, 0x4A, 0x20, 0x3D,
        ]
        let r = decode(b, state: &state, spec: dth227)
        let pen = r.compactMap { rr -> TabletPoint? in
            if case .pen(let p) = rr { return p } else { return nil }
        }.first
        XCTAssertEqual(pen?.inProximity, true)
        XCTAssertEqual(pen?.pressure, 0)
        XCTAssertEqual(pen?.x, 96013)
        XCTAssertEqual(pen?.y, 54357)
        // Height is byte 19 (0x27 = 39), not byte 11. This assertion used to
        // read 12 — byte 11, the X tilt low byte — which is what the decoder
        // produced before the 2026-09-10 offset correction, not what the
        // hardware meant. The two real frames here corroborate the fix
        // physically: this one is hovering (pressure 0) at height 39, while
        // `testRealCaptureDTH227FullPressureFrame` is in contact (pressure
        // 475, tip bit set) at height 31 — closer to the glass, as it should
        // be. Byte 11 is a constant 12 in both, because the pen wasn't tilted.
        XCTAssertEqual(pen?.hoverDistance, 39)
        XCTAssertEqual(pen?.tiltX ?? 0, 12.0 / 90.0, accuracy: 0.0001)
        XCTAssertEqual(pen?.tiltY ?? 0, 12.0 / 90.0, accuracy: 0.0001)
    }

    func testRealCaptureDTH227FullPressureFrame() {
        var state = IntuosV2Decoder.State()
        let b: [UInt8] = [
            0x1E, 0x01, 0xC1, 0xDB, 0xFD, 0x00, 0xF4, 0x8D, 0x00, 0xDB, 0x01,
            0x0C, 0x00, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x1F,
        ]
        let r = decode(b, state: &state, spec: dth227)
        let pen = r.compactMap { rr -> TabletPoint? in
            if case .pen(let p) = rr { return p } else { return nil }
        }.first
        XCTAssertEqual(pen?.inProximity, true)
        XCTAssertEqual(pen?.pressure, 0x01DB)
        // In contact, so nearer the glass than the hovering frame above (39).
        XCTAssertEqual(pen?.hoverDistance, 31)
        // Both tilt axes are signed LE16 four bytes apart: 12 and 8 here.
        // The old single-byte reading gave tiltY 0, because byte 12 is the
        // high byte of X tilt and never moves at ordinary tilt angles.
        XCTAssertEqual(pen?.tiltX ?? 0, 12.0 / 90.0, accuracy: 0.0001)
        XCTAssertEqual(pen?.tiltY ?? 0, 8.0 / 90.0, accuracy: 0.0001)
    }
}
