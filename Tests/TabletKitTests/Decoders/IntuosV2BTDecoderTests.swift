// TabletKit — HID decoder layer for drawing tablets
// SPDX-FileCopyrightText: 2026 TabletKit contributors
// SPDX-License-Identifier: MPL-2.0
//
// IntuosV2 Bluetooth Classic decoder fixtures.
//
// Two BT payloads share Report ID 0x80:
//   • 361-byte container — PTH-660 BT Classic
//     (1 byte header + 7 × 14-byte pen frames + device metadata + pad + battery)
//   • 99-byte container  — PTH-860 BT Classic
//     (1 byte header + 7 × 14-byte pen frames; no metadata, pad, or battery)
//
// These tests exist to lock in dispatch, the proximity-exit state machine
// (once the least-tested code here), and the eraser / barrel-button / battery /
// pad sub-paths in the 361-byte container. They are not exhaustive — add cases
// as bugs are discovered.
import XCTest
@testable import TabletKit

final class IntuosV2BTDecoderTests: XCTestCase {

    // PTH-660 / PTH-860 dimensions (intuosV2 family). Exact values don't affect
    // dispatch/state-machine tests; pressure max matches PTH-660 BT firmware.
    private let pth660 = DigitizerSpec(
        maxX: 62200, maxY: 43200, maxPressure: 8191,
        buttonCount: 8, hasTilt: true, hasDualRings: false,
        isPenDisplay: false, ringSlotCount: 4)

    private func decode(
        _ bytes: [UInt8], state: inout IntuosV2Decoder.State,
        family: DeviceFamily = .intuosProGen2
    ) -> [DecodeResult] {
        let decoder = IntuosV2Decoder()
        return HIDReport.withReport(bytes) { report -> [DecodeResult] in
            decoder.decode(
                report: report,
                spec: pth660, state: &state, deviceFamily: family)
        }
    }

    /// Build a 361-byte BT container with a single valid frame at frame index 0,
    /// trailing frames flagged invalid, and the device-metadata tool code written
    /// at bytes [103:104]. Caller can mutate the returned buffer further.
    private func make361(toolCode: UInt16 = 0x0842, frame0Flags: UInt8 = 0xE0) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 361)
        bytes[0] = 0x80
        bytes[1] = frame0Flags  // valid + prox + inRange by default
        bytes[103] = UInt8(toolCode & 0xFF)
        bytes[104] = UInt8((toolCode >> 8) & 0xFF)
        return bytes
    }

    /// Build a 99-byte BT container with one valid frame at index 0 and the rest invalid.
    private func make99(frame0Flags: UInt8 = 0xE0) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 99)
        bytes[0] = 0x80
        bytes[1] = frame0Flags
        return bytes
    }

    // MARK: - Dispatch & length rejection

    func testWirelessStatusDispatchTakesPrecedenceOver361() {
        // report[0]=0x80, report[1]=0x02 → wireless active, not BT pen.
        var state = IntuosV2Decoder.State()
        var bytes = [UInt8](repeating: 0, count: 361)
        bytes[0] = 0x80
        bytes[1] = 0x02
        let results = decode(bytes, state: &state)
        guard case .wireless(.active)? = results.first else {
            return XCTFail("Expected .wireless(.active), got \(results)")
        }
    }

    func testShort80ReportRejected() {
        // Length < 15 → BT pen path bails before reading frames.
        var state = IntuosV2Decoder.State()
        let bytes: [UInt8] = [0x80, 0xE0]
        XCTAssertTrue(decode(bytes, state: &state).isEmpty)
    }

    func test99ByteShortReportRejected() {
        // 99-byte path requires length >= 99 exactly.
        var state = IntuosV2Decoder.State()
        var bytes = [UInt8](repeating: 0, count: 98)
        bytes[0] = 0x80
        XCTAssertTrue(decode(bytes, state: &state).isEmpty)
    }

    // MARK: - 361-byte path: tool identity

    func testToolEnterEmittedOnFirstSightOfToolCode() {
        var state = IntuosV2Decoder.State()
        // 0x0842 = Pro Pen 2 (non-eraser, non-mouse).
        var bytes = make361(toolCode: 0x0842)
        // Coordinate bytes so the .pen result has decodable point data.
        bytes[2] = 0xD0; bytes[3] = 0x07   // x = 2000
        bytes[4] = 0xB8; bytes[5] = 0x0B   // y = 3000
        bytes[6] = 0x10; bytes[7] = 0x00   // pressure = 16 (low only)

        let results = decode(bytes, state: &state)

        // First result should be a tool-enter, with no eraser / mouse flags.
        guard case .toolEnter(let tool)? = results.first else {
            return XCTFail("Expected .toolEnter as first result, got \(results)")
        }
        XCTAssertEqual(tool.toolCode, 0x0842)
        XCTAssertFalse(tool.isEraser)
        XCTAssertFalse(tool.isMouse)
        XCTAssertEqual(state.lastToolCode, 0x0842)
    }

    /// The 361-byte container carries the pen serial at [99..102], the same
    /// value USB reports. Without it a pen got one identity per transport.
    func testToolEnterCarriesPenSerial() {
        var state = IntuosV2Decoder.State()
        var bytes = make361(toolCode: 0x0804)
        bytes[99] = 0x34; bytes[100] = 0x12; bytes[101] = 0x80; bytes[102] = 0x03
        let tool = decode(bytes, state: &state).compactMap { r -> ToolIdentity? in
            if case .toolEnter(let t) = r { return t } else { return nil }
        }.first
        XCTAssertEqual(tool?.serial, 0x0380_1234)
        XCTAssertEqual(tool?.toolCode, 0x0804)

        // Same tool code, another pen: a new identity.
        bytes[99] = 0x78; bytes[100] = 0x56
        let swapped = decode(bytes, state: &state).contains {
            if case .toolEnter(let t) = $0 { return t.serial == 0x0380_5678 } else { return false }
        }
        XCTAssertTrue(swapped, "a second pen of the same type must enter")
    }

    func testArtPenToolCodeWithBit3SetIsNotMisclassifiedAsEraser() {
        // 0x1108 has bit3 set but is an Art Pen variant, not an eraser.
        var state = IntuosV2Decoder.State()
        let bytes = make361(toolCode: 0x1108)
        let results = decode(bytes, state: &state)

        let toolEnter = results.compactMap { result -> ToolIdentity? in
            if case .toolEnter(let t) = result { return t } else { return nil }
        }.first
        XCTAssertNotNil(toolEnter)
        XCTAssertFalse(toolEnter?.isEraser ?? true, "Art Pen 0x1108 must not be flagged eraser")
    }

    // MARK: - Intuos4 Grip Pen

    /// Over Bluetooth, as over USB, the Grip Pen packs its barrel buttons into
    /// pressure: 2048 for the lower, 4096 for the upper. Values from a
    /// PTH-860 recording.
    private func gripPenPoint(_ bytes: [UInt8], state: inout IntuosV2Decoder.State) -> TabletPoint? {
        decode(bytes, state: &state).compactMap { r -> TabletPoint? in
            if case .pen(let p) = r { return p } else { return nil }
        }.first
    }

    private func gripPen361(pressure: Int) -> [UInt8] {
        var bytes = make361(toolCode: 0x0802, frame0Flags: 0xE1)
        bytes[6] = UInt8(pressure & 0xFF); bytes[7] = UInt8(pressure >> 8)
        bytes[14] = 20  // hovering
        return bytes
    }

    /// A Grip Pen that has proved it packs. These containers carry serial 0.
    private func provenGripPenState() -> IntuosV2Decoder.State {
        var state = IntuosV2Decoder.State()
        state.packingGripPens.insert(0)
        return state
    }

    func testUnprovenGripPenFirmPressIsPressureOverBluetooth() {
        var state = IntuosV2Decoder.State()
        let pen = gripPenPoint(gripPen361(pressure: 6050), state: &state)
        XCTAssertEqual(pen?.pressure, 6050)
        XCTAssertEqual(pen?.penButton2, false)
    }

    func testGripPenProvesItselfOverBluetooth() {
        var state = IntuosV2Decoder.State()
        var last: TabletPoint?
        for _ in 0..<IntuosV2Decoder.gripPenProofFrames {
            last = gripPenPoint(gripPen361(pressure: 4096), state: &state)
        }
        XCTAssertEqual(last?.penButton2, true)
        XCTAssertEqual(last?.pressure, 0)
    }

    func testGripPenHoveringButtonsOverBluetooth() {
        var state = provenGripPenState()
        let lower = gripPenPoint(gripPen361(pressure: 2048), state: &state)
        XCTAssertEqual(lower?.penButton1, true)
        XCTAssertEqual(lower?.penButton2, false)
        XCTAssertEqual(lower?.pressure, 0)

        let upper = gripPenPoint(gripPen361(pressure: 4096), state: &state)
        XCTAssertEqual(upper?.penButton1, false)
        XCTAssertEqual(upper?.penButton2, true)
        XCTAssertEqual(upper?.pressure, 0)
    }

    func testGripPenButtonWhileTouchingOverBluetooth() {
        var state = provenGripPenState()
        let pen = gripPenPoint(gripPen361(pressure: 6050), state: &state)
        XCTAssertEqual(pen?.penButton2, true)
        XCTAssertEqual(pen?.pressure, (6050 - 4096) * 8191 / 2047)
    }

    /// The tablet keeps the tip's tool code while erasing over Bluetooth, so
    /// the eraser flag alone keeps eraser pressure from reading as buttons.
    func testGripPenEraserPressureIsNotButtonsOverBluetooth() {
        var state = IntuosV2Decoder.State()
        var bytes = gripPen361(pressure: 4878)
        bytes[1] = 0xF1  // valid + prox + range + invert + tip
        let pen = gripPenPoint(bytes, state: &state)
        XCTAssertEqual(pen?.eraser, true)
        XCTAssertEqual(pen?.pressure, 4878)
        XCTAssertEqual(pen?.penButton1, false)
        XCTAssertEqual(pen?.penButton2, false)
    }

    /// The 99-byte container names no tool, so it reads pressure as is.
    func testGripPenLayoutNotAppliedTo99ByteContainer() {
        var state = IntuosV2Decoder.State()
        state.currentToolCode = 0x0802
        var bytes = make99(frame0Flags: 0xE1)
        bytes[6] = 0x00; bytes[7] = 0x08  // 2048
        let pen = gripPenPoint(bytes, state: &state)
        XCTAssertEqual(pen?.pressure, 2048)
        XCTAssertEqual(pen?.penButton1, false)
    }

    // MARK: - 361-byte path: proximity exit state machine

    func testGenuineProximityExitOnFirstFrameEmitsInProximityFalse() {
        // Flag pattern 0x80: valid + neither prox nor inRange — the kernel "exit" condition.
        // With state already in-proximity, this should produce a single .pen with
        // inProximity=false and pressure=0.
        var state = IntuosV2Decoder.State()
        state.prevInProximity = true
        state.lastX = 1234
        state.lastY = 5678

        let bytes = make361(toolCode: 0x0842, frame0Flags: 0x80)
        let results = decode(bytes, state: &state)

        let pen = results.compactMap { result -> TabletPoint? in
            if case .pen(let p) = result { return p } else { return nil }
        }.first
        XCTAssertNotNil(pen)
        XCTAssertFalse(pen?.inProximity ?? true)
        XCTAssertEqual(pen?.pressure, 0)
        XCTAssertFalse(state.prevInProximity)
    }

    func testBoundaryNoiseDoesNotExitBelowThreshold() {
        // 0xC0 frame (prox=1, inRange=0) is boundary noise — must NOT exit unless
        // exitFrameCount reaches proximityExitFrames (3). Following frames
        // are valid in-range (0xE0) so they don't push the counter further.
        var state = IntuosV2Decoder.State()
        state.prevInProximity = true
        state.exitFrameCount = 0
        state.lastToolCode = 0x0842  // suppress toolEnter so we count pen-only results

        var bytes = make361(toolCode: 0x0842, frame0Flags: 0xC0)
        // Frames 1..6 valid + prox + inRange — reset the boundary counter cleanly.
        for i in 1..<7 { bytes[1 + i * 14] = 0xE0 }

        let results = decode(bytes, state: &state)

        XCTAssertTrue(state.prevInProximity, "Single boundary frame must not exit proximity")
        // Decode still emits the boundary-noise point (the comment is "don't suppress
        // output on boundary noise"). The last good frame's inProximity should also be true.
        let lastPenInProx = results.compactMap { result -> Bool? in
            if case .pen(let p) = result { return p.inProximity } else { return nil }
        }.last
        XCTAssertEqual(lastPenInProx, true, "Frames during boundary noise should still emit .pen with inProximity=true")
    }

    func testBoundaryNoiseExitsAtThreshold() {
        // Three consecutive 0xC0 frames in one report should trigger exit at the third.
        var state = IntuosV2Decoder.State()
        state.prevInProximity = true
        state.exitFrameCount = 0
        state.lastToolCode = 0x0842

        var bytes = make361(toolCode: 0x0842, frame0Flags: 0xC0)
        // Set frames 1 and 2 to 0xC0 as well (each frame is 14 bytes starting at offset 1).
        bytes[1 + 14] = 0xC0
        bytes[1 + 28] = 0xC0

        _ = decode(bytes, state: &state)
        XCTAssertFalse(state.prevInProximity, "Three boundary frames should exit proximity")
    }

    /// From a PTH-860 trace: right after a clean exit, one report carried a
    /// 0xC0 frame and then 0x80. That read as a returning, hovering pen that
    /// never left, which blocked touch until the stale-pen timeout.
    func testEdgeNoiseAfterExitIsNotAReturn() {
        var state = IntuosV2Decoder.State()
        state.prevInProximity = false
        state.lastToolCode = 0
        state.lastX = 47563
        state.lastY = 8856

        var bytes = make361(toolCode: 0x0804, frame0Flags: 0xC0)
        bytes[1 + 14] = 0x80
        let results = decode(bytes, state: &state)

        XCTAssertFalse(results.contains { if case .toolEnter = $0 { true } else { false } })
        XCTAssertFalse(results.contains { if case .pen(let p) = $0 { p.inProximity } else { false } })
        XCTAssertFalse(state.prevInProximity)
    }

    /// The tool code repeats in every report, pen or no pen.
    func testToolCodeAloneDoesNotAnnounceAPen() {
        var state = IntuosV2Decoder.State()
        let results = decode(make361(toolCode: 0x0842, frame0Flags: 0x00), state: &state)
        XCTAssertFalse(results.contains { if case .toolEnter = $0 { true } else { false } })
    }

    /// The pen comes back on its first in-range frame, after any edge noise.
    func testInRangeFrameAfterEdgeNoiseAnnouncesThePen() {
        var state = IntuosV2Decoder.State()
        var bytes = make361(toolCode: 0x0842, frame0Flags: 0xC0)
        bytes[1 + 14] = 0xE0
        let results = decode(bytes, state: &state)

        XCTAssertTrue(results.contains { if case .toolEnter = $0 { true } else { false } })
        let pens = results.compactMap { if case .pen(let p) = $0 { p } else { nil } }
        XCTAssertEqual(pens.count, 1, "the edge-noise frame emits nothing")
        XCTAssertEqual(pens.first?.inProximity, true)
        XCTAssertTrue(state.prevInProximity)
    }

    // MARK: - 361-byte path: eraser and barrel buttons

    func testEraserBitSetInFrameFlagsEmittedOnPen() {
        var state = IntuosV2Decoder.State()
        state.lastToolCode = 0x0842  // already in tool; skip toolEnter

        // 0xE8: valid + prox + inRange + eraser (bit3).
        let bytes = make361(toolCode: 0x0842, frame0Flags: 0xE8)
        let results = decode(bytes, state: &state)

        let pen = results.compactMap { result -> TabletPoint? in
            if case .pen(let p) = result { return p } else { return nil }
        }.first
        XCTAssertEqual(pen?.eraser, true)
    }

    func testBarrelButtonsDecodedFromFrameFlags() {
        var state = IntuosV2Decoder.State()
        state.lastToolCode = 0x0842
        // 0xE6: valid + prox + inRange + barrel1 (bit1) + barrel2 (bit2).
        let bytes = make361(toolCode: 0x0842, frame0Flags: 0xE6)
        let results = decode(bytes, state: &state)
        let pen = results.compactMap { r -> TabletPoint? in
            if case .pen(let p) = r { return p } else { return nil }
        }.first
        XCTAssertEqual(pen?.penButton1, true)
        XCTAssertEqual(pen?.penButton2, true)
    }

    // MARK: - 361-byte path: battery and pad sub-report

    func testBatteryEmittedOnChange() {
        var state = IntuosV2Decoder.State()
        state.lastToolCode = 0x0842
        state.lastBatteryByte = 0xFF  // sentinel: nothing seen yet

        var bytes = make361(toolCode: 0x0842)
        bytes[284] = 0x80 | 75  // charging + 75%

        let results = decode(bytes, state: &state)
        let battery = results.compactMap { r -> (Int, Bool)? in
            if case .battery(let pct, let charging) = r { return (pct, charging) } else { return nil }
        }.first
        XCTAssertEqual(battery?.0, 75)
        XCTAssertEqual(battery?.1, true)
        XCTAssertEqual(state.lastBatteryByte, 0x80 | 75)
    }

    func testPadCenterButtonAndRingEmittedOnChange() {
        var state = IntuosV2Decoder.State()
        state.lastToolCode = 0x0842
        state.lastBTPadKeys = 0
        state.lastBTPadBtn = 0
        state.lastBTPadRing = 0x7F  // sentinel: ring inactive

        var bytes = make361(toolCode: 0x0842)
        bytes[281] = 0x40  // center button down
        bytes[282] = 0x01  // key 0 down
        bytes[283] = 0x00
        bytes[285] = 0x10  // ring position 16, active (≠ 0x7F)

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

    func testHeldKeyStaysDownAcrossContainers() {
        // A PTH-860 over Bluetooth Classic holds byte 282 for as long as the
        // key is down; byte 283 (touched) rises first and falls last.
        var state = IntuosV2Decoder.State()
        state.lastToolCode = 0x0842
        state.lastBTPadRing = 0x7F
        func keys(_ pressed: UInt8, touched: UInt8) -> [AuxButtons] {
            var bytes = make361(toolCode: 0x0842)
            bytes[282] = pressed
            bytes[283] = touched
            bytes[285] = 0x7F
            return decode(bytes, state: &state).compactMap { r -> AuxButtons? in
                if case .aux(let a) = r { return a } else { return nil }
            }
        }
        XCTAssertTrue(keys(0x00, touched: 0x01).isEmpty, "a finger on a key isn't a press")
        XCTAssertEqual(keys(0x01, touched: 0x01).first?.buttons.first, true, "pressed")
        XCTAssertTrue(keys(0x01, touched: 0x01).isEmpty, "still held: no change to report")
        XCTAssertEqual(keys(0x00, touched: 0x01).first?.buttons.first, false, "let go")
    }

    // MARK: - 99-byte path

    func test99ByteFrameWithInvalidFlagsSkipped() {
        // frame0 flags = 0x00 (bit7 clear) → skipped entirely; no results.
        var state = IntuosV2Decoder.State()
        let bytes = make99(frame0Flags: 0x00)
        XCTAssertTrue(decode(bytes, state: &state).isEmpty)
    }

    func test99BytePathDecodesValidFrameCoordinates() {
        var state = IntuosV2Decoder.State()
        var bytes = make99(frame0Flags: 0xE0)  // valid + prox + inRange
        // Frame 0 starts at offset 1: f[1..2]=x LE, f[3..4]=y LE, f[5..6]=pressure (bit5 mask).
        bytes[2] = 0xE8; bytes[3] = 0x03   // x = 1000
        bytes[4] = 0xD0; bytes[5] = 0x07   // y = 2000
        bytes[6] = 0xFF; bytes[7] = 0x00   // pressure = 255 (low byte only)

        let results = decode(bytes, state: &state)
        let pen = results.compactMap { r -> TabletPoint? in
            if case .pen(let p) = r { return p } else { return nil }
        }.first
        XCTAssertEqual(pen?.x, 1000)
        XCTAssertEqual(pen?.y, 2000)
        XCTAssertEqual(pen?.pressure, 255)
        XCTAssertEqual(pen?.inProximity, true)
    }

    func test99BytePathProximityExitOnAllZeroFlags() {
        // Flag 0x80 alone: valid + neither prox nor inRange — kernel exit signal.
        var state = IntuosV2Decoder.State()
        state.prevInProximity = true
        state.lastX = 100
        state.lastY = 200

        let bytes = make99(frame0Flags: 0x80)
        let results = decode(bytes, state: &state)

        let pen = results.compactMap { r -> TabletPoint? in
            if case .pen(let p) = r { return p } else { return nil }
        }.first
        XCTAssertEqual(pen?.inProximity, false)
        XCTAssertEqual(pen?.pressure, 0)
        XCTAssertFalse(state.prevInProximity)
    }

    /// A real PTH-860 report (2026-10-01): an eraser hovering (flags 0xF0,
    /// Invert without Eraser) and weak frames (0xC0, neither bit). Reading
    /// only 0x08 showed all of them as the pen.
    func testHoveringEraserAndWeakFrameReportEraser() {
        // A real capture, with the pen serial replaced.
        let hex = [
            "80 f0 fd 85 e2 2f 00 00 0f 11 7f 03 00 00 3f c0 fd 85 e2 2f 00 00 0f 11",
            "7f 03 00 00 3f c0 ed 85 0d 30 00 00 00 00 00 00 00 00 3f c0 e8 85 26 30",
            "00 00 00 00 00 00 00 00 3f f0 df 85 71 30 00 00 0f 10 7f 03 00 00 3f f0",
            "da 85 7d 30 00 00 0f 10 7f 03 00 00 3f 00 00 00 00 00 00 00 00 00 00 00",
            "00 00 00 34 12 80 03 04 08 11 00 0c 08 82 01 01 46 2e 22 21 06 08 02 00",
            "12 28 23 16 04 06 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00",
            "00 00 00 00 00 00 a8 a8 82 01 01 46 2e 22 21 06 08 02 01 09 28 10 16 04",
            "07 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00",
            "00 0c a9 82 01 01 46 2e 22 21 05 07 02 01 02 28 01 16 04 07 00 00 00 00",
            "00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 70 a9 00 00",
            "00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00",
            "00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 80 00 00 64 7f 38 00",
            "00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00",
            "00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00",
            "00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00",
            "00",
        ].joined(separator: " ")
        let bytes = hex.split(separator: " ").map { UInt8($0, radix: 16)! }
        XCTAssertEqual(bytes.count, 361)
        var state = IntuosV2Decoder.State()
        let points = decode(bytes, state: &state).compactMap { r -> TabletPoint? in
            if case .pen(let p) = r { return p } else { return nil }
        }
        // Three weak frames reach the exit threshold, so one exit point sits
        // between them; exits carry no tool.
        let inRange = points.filter(\.inProximity)
        XCTAssertFalse(inRange.isEmpty)
        XCTAssertTrue(inRange.allSatisfy(\.eraser))
    }
}
