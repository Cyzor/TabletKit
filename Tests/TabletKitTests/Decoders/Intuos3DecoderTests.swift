// TabletKit — HID decoder layer for drawing tablets
// SPDX-FileCopyrightText: 2026 TabletKit contributors
// SPDX-License-Identifier: MPL-2.0
//
// Intuos3 decoder fixtures (PTZ-631W and family).
//
// Reports are synthesized from the byte-layout comments in
// Intuos3Decoder.swift. Status sequences follow the two public Intuos3
// recordings (6×8 puck, 9×12 pen), without copying their bytes.
//
// Focus: features that differ from IntuosV1Decoder (already tested):
//   • Low-confidence frames (0xA0, 0xB0) stay in proximity; only 0x80 exits
//   • Proximity exit does NOT guard on prevInProximity — always emits
//   • 0x03 aux report: 8 keys packed in byte 4
//   • 0x0C pad report: touch strips (BE16 one-hot), express keys (4+4 nibble split)
//
// Report IDs covered:
//   • 0x10 / 0x02 — USB pen report (10 bytes), same coord layout as IntuosV1
//   • 0x03        — aux report (10 bytes), 8 express keys in byte 4
//   • 0x0C        — pad report (5–10 bytes), touch strips + express keys
import XCTest
@testable import TabletKit

final class Intuos3DecoderTests: XCTestCase {

    private let ptz631w = DigitizerSpec(
        maxX: 25400, maxY: 20320, maxPressure: 1023,
        buttonCount: 8, hasTilt: true, hasDualRings: false,
        isPenDisplay: false, ringSlotCount: 0)

    private func decode(
        _ bytes: [UInt8], state: inout Intuos3Decoder.State,
        family: DeviceFamily = .intuos3
    ) -> [DecodeResult] {
        let decoder = Intuos3Decoder()
        return HIDReport.withReport(bytes) { report in
            decoder.decode(
                report: report,
                spec: ptz631w, state: &state, deviceFamily: family)
        }
    }

    /// 10-byte USB pen report for Intuos3.
    /// [0]=0x10, [1]=status, [2..3]=X BE16 *halved* (decoder shifts << 1 | frac),
    /// [4..5]=Y BE16, [6]=pressHigh, [7]=pressTiltLow, [8]=tiltY, [9]=frac.
    private func makePen(
        id: UInt8 = 0x10,
        status: UInt8,
        xHigh: UInt8 = 0, xLow: UInt8 = 0,
        yHigh: UInt8 = 0, yLow: UInt8 = 0,
        pressHigh: UInt8 = 0,
        pressTiltLow: UInt8 = 0,
        tiltY: UInt8 = 0x40,  // 0x40 = 64 → (64 & 0x7F) - 64 = 0 (zero tilt)
        frac: UInt8 = 0
    ) -> [UInt8] {
        [id, status, xHigh, xLow, yHigh, yLow, pressHigh, pressTiltLow, tiltY, frac]
    }

    // MARK: - Length guard

    func testTooShortReturnsEmpty() {
        var st = Intuos3Decoder.State()
        XCTAssertTrue(decode([0x10], state: &st).isEmpty)
    }

    // MARK: - Proximity

    private func pens(_ results: [DecodeResult]) -> [TabletPoint] {
        results.compactMap { if case .pen(let p) = $0 { return p }; return nil }
    }

    /// A pen rising out of range: full-confidence hover, then a run of
    /// low-confidence frames with real positions, then the exit frame.
    func testLowConfidencePenFramesStayInProximity() {
        var st = Intuos3Decoder.State()
        var points: [TabletPoint] = []
        for (i, status) in ([0xE0, 0xE0] + Array(repeating: 0xA0, count: 9) + [0x80] as [UInt8]).enumerated() {
            let bytes = status == 0x80
                ? makePen(status: status)
                : makePen(status: status, xHigh: 0x20, xLow: UInt8(0x10 + i), frac: UInt8(0xC0 + 4 * i))
            points += pens(decode(bytes, state: &st))
        }
        XCTAssertEqual(points.count, 12)
        XCTAssertTrue(points.dropLast().allSatisfy(\.inProximity), "only 0x80 ends proximity")
        XCTAssertFalse(points.last!.inProximity)
        XCTAssertEqual(points[10].x, (0x201A << 1), "low-confidence frames carry position")
        XCTAssertEqual(points[10].pressure, 0)
    }

    /// The puck enters with low-confidence frames after its tool-change packet.
    func testLowConfidencePuckFrameEntersProximity() {
        var st = Intuos3Decoder.State()
        var b = [UInt8](repeating: 0, count: 10)
        b[0] = 0x10
        b[1] = 0xC2
        _ = decode(b, state: &st)
        let first = pens(decode(makePen(status: 0xB0, xHigh: 0x4F, xLow: 0x60), state: &st))
        XCTAssertEqual(first.count, 1)
        XCTAssertTrue(first[0].inProximity)
        XCTAssertEqual(first[0].x, 40640, "the puck's right edge")
        XCTAssertTrue(st.prevInProximity)
    }

    /// In range without position (0x20): mid-stroke, hold the position with
    /// the tip up; otherwise report nothing.
    func testInRangeOnlyHoldsPosition() {
        var st = Intuos3Decoder.State()
        XCTAssertTrue(decode(makePen(status: 0x20), state: &st).isEmpty)

        _ = decode(makePen(status: 0xE0, xHigh: 0x10, pressHigh: 0x40), state: &st)
        let held = pens(decode(makePen(status: 0x20), state: &st))
        XCTAssertEqual(held.count, 1)
        XCTAssertTrue(held[0].inProximity)
        XCTAssertEqual(held[0].x, 0x1000 << 1)
        XCTAssertEqual(held[0].pressure, 0)
        XCTAssertEqual(held[0].tiltX, 0)
        XCTAssertEqual(held[0].hoverDistance, 63)
    }

    /// A side button held into an in-range-only frame stays held.
    func testInRangeOnlyHoldsSideButtons() {
        var st = Intuos3Decoder.State()
        _ = decode(makePen(status: 0xE0 | 0x02, xHigh: 0x10), state: &st)
        let held = pens(decode(makePen(status: 0x20), state: &st))
        XCTAssertEqual(held.map(\.penButton1), [true])
        XCTAssertEqual(held.map(\.penButton2), [false])
    }

    /// A mouse button stays held through in-range-only frames, and the point
    /// says so, but a low-confidence frame (0xAC) is ordinary data and releases it.
    func testInRangeOnlyHoldsMouseButton() {
        var st = Intuos3Decoder.State()
        var bytes = makePen(status: 0xEC, xHigh: 0x10)
        bytes[6] = 0x01
        XCTAssertEqual(pens(decode(bytes, state: &st)).map(\.penButton1), [true])
        let held = pens(decode(makePen(status: 0x20), state: &st))
        XCTAssertEqual(held.map(\.penButton1), [true])
        XCTAssertEqual(held.map(\.weakSignalHeld), [true])
        bytes[1] = 0xAC
        bytes[6] = 0
        let released = pens(decode(bytes, state: &st))
        XCTAssertEqual(released.map(\.penButton1), [false])
        XCTAssertEqual(released.map(\.weakSignalHeld), [false])
    }

    /// The Intuos3's mice end in 7, not 6, and still enter as mice.
    func testMouseCodesEnterAsMice() {
        for (code, isMouse) in [(0x0007, true), (0x0017, true), (0x0097, true), (0x0096, true), (0x0823, false), (0x082B, false)] {
            var st = Intuos3Decoder.State()
            let enter = makePen(status: 0xC2, xHigh: UInt8(code >> 4 & 0xFF), xLow: UInt8(code & 0xF) << 4, tiltY: 0)
            guard case .toolEnter(let id)? = decode(enter, state: &st).first else { return XCTFail("no tool") }
            XCTAssertEqual(id.toolCode, UInt16(code))
            XCTAssertEqual(id.isMouse, isMouse, String(code, radix: 16))
        }
    }

    /// The 0x08 mouse packet's side buttons, held through an in-range-only frame.
    func testMouseSideButtons() {
        var st = Intuos3Decoder.State()
        for (byte, expected) in [(UInt8(0x40), [true, false]), (0x20, [false, true]), (0x1C, [false, false])] {
            let point = pens(decode(makePen(status: 0xF0, tiltY: byte), state: &st))[0]
            XCTAssertEqual([point.penButton4, point.penButton5], expected)
        }
        _ = decode(makePen(status: 0xF0, tiltY: 0x40), state: &st)
        let held = pens(decode(makePen(status: 0x20), state: &st))[0]
        XCTAssertTrue(held.penButton4 && held.weakSignalHeld)
    }

    // MARK: - Proximity exit: no guard on prevInProximity

    func testProximityExitAlwaysEmitsFrameEvenWhenPrevInProximityFalse() {
        var st = Intuos3Decoder.State()
        XCTAssertFalse(st.prevInProximity)
        // Out-of-proximity with prevInProximity=false — Intuos3 still emits exit frame.
        let b = makePen(status: 0x80)
        let r = decode(b, state: &st)
        XCTAssertFalse(r.isEmpty, "Intuos3 should emit exit frame even without prior prox entry")
        let pen = r.first { if case .pen = $0 { return true }; return false }
        guard case .pen(let pt) = pen else { return XCTFail() }
        XCTAssertFalse(pt.inProximity)
    }

    // MARK: - USB pen: prox entry emits .pen(inProximity:true)

    func testUSBPenProxEntryEmitsPenInProximity() {
        var st = Intuos3Decoder.State()
        let b = makePen(status: 0xE0)
        let r = decode(b, state: &st)
        let pen = r.first { if case .pen = $0 { return true }; return false }
        guard case .pen(let pt) = pen else { return XCTFail() }
        XCTAssertTrue(pt.inProximity)
        XCTAssertTrue(st.prevInProximity)
    }

    // MARK: - Tool-change packet

    func testToolChangePacketEmitsToolEnter() {
        var st = Intuos3Decoder.State()
        // Tool-change: status & 0xFC == 0xC0 → status = 0xC0 (bits 7:2 = 0b110000)
        // Craft a minimal valid tool-change packet: all-zero data bytes are fine for
        // the serial/toolCode decode — we just check that .toolEnter is emitted.
        var b = [UInt8](repeating: 0, count: 10)
        b[0] = 0x10
        b[1] = 0xC0  // status: (0xC0 & 0xFC) == 0xC0 → tool-change path
        let r = decode(b, state: &st)
        let enter = r.first { if case .toolEnter = $0 { return true }; return false }
        XCTAssertNotNil(enter, "tool-change packet should emit .toolEnter")
    }

    // MARK: - 0x03 aux report (8 express keys in byte 4)

    func test0x03AuxShortReturnsEmpty() {
        var st = Intuos3Decoder.State()
        // Need length >= 10; 9 bytes should be rejected
        let b = [UInt8](repeating: 0, count: 9)
        XCTAssertTrue(decode([0x03] + Array(b.dropFirst()), state: &st).isEmpty)
    }

    func test0x03AuxAllEightKeysSet() {
        var st = Intuos3Decoder.State()
        // byte 4 = 0xFF → all 8 keys
        var b = [UInt8](repeating: 0, count: 10)
        b[0] = 0x03
        b[4] = 0xFF
        let r = decode(b, state: &st)
        XCTAssertFalse(r.isEmpty)
        guard case .aux(let aux) = r[0] else { return XCTFail("expected .aux") }
        for i in 0..<8 {
            XCTAssertTrue(aux.buttons[i], "button \(i) should be true")
        }
    }

    func test0x03AuxSingleKeyButton3() {
        var st = Intuos3Decoder.State()
        // byte 4 = 0x08 = bit 3 → only button[3]
        var b = [UInt8](repeating: 0, count: 10)
        b[0] = 0x03
        b[4] = 0x08
        let r = decode(b, state: &st)
        guard case .aux(let aux) = r[0] else { return XCTFail("expected .aux") }
        XCTAssertFalse(aux.buttons[0])
        XCTAssertFalse(aux.buttons[1])
        XCTAssertFalse(aux.buttons[2])
        XCTAssertTrue(aux.buttons[3])
        XCTAssertFalse(aux.buttons[4])
    }

    // MARK: - 0x0C pad report: touch strips

    func test0x0CTouchStripLeftPosition0() {
        var st = Intuos3Decoder.State()
        // leftRaw = (bytes[1] << 8) | bytes[2] = 0x0001 → bit 0 set → position = trailingZeroBitCount(1) = 0
        let b: [UInt8] = [0x0C, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00]
        let r = decode(b, state: &st)
        guard case .aux(let aux) = r[0] else { return XCTFail("expected .aux") }
        XCTAssertTrue(aux.touchStrip1Active)
        XCTAssertEqual(aux.touchStrip1Position, 0)
    }

    func test0x0CTouchStripLeftPosition5() {
        var st = Intuos3Decoder.State()
        // leftRaw = 0x0020 = bit 5 set → position = trailingZeroBitCount(0x20) = 5
        let b: [UInt8] = [0x0C, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00]
        let r = decode(b, state: &st)
        guard case .aux(let aux) = r[0] else { return XCTFail("expected .aux") }
        XCTAssertTrue(aux.touchStrip1Active)
        XCTAssertEqual(aux.touchStrip1Position, 5)
    }

    func test0x0CTouchStripLeftInactive() {
        var st = Intuos3Decoder.State()
        // leftRaw = 0x0000 → inactive, position=0xFF
        let b: [UInt8] = [0x0C, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
        let r = decode(b, state: &st)
        guard case .aux(let aux) = r[0] else { return XCTFail("expected .aux") }
        XCTAssertFalse(aux.touchStrip1Active)
        XCTAssertEqual(aux.touchStrip1Position, 0xFF)
    }

    // MARK: - 0x0C pad report: express keys

    func test0x0CExpressKeysLowNibbleAllSet() {
        var st = Intuos3Decoder.State()
        // bytes[5] = 0x0F → buttons[0..3] all true
        let b: [UInt8] = [0x0C, 0x00, 0x00, 0x00, 0x00, 0x0F, 0x00]
        let r = decode(b, state: &st)
        guard case .aux(let aux) = r[0] else { return XCTFail("expected .aux") }
        XCTAssertTrue(aux.buttons[0])
        XCTAssertTrue(aux.buttons[1])
        XCTAssertTrue(aux.buttons[2])
        XCTAssertTrue(aux.buttons[3])
        XCTAssertFalse(aux.buttons[4])
    }

    func test0x0CExpressKeysHighNibbleAllSet() {
        var st = Intuos3Decoder.State()
        // bytes[6] = 0x0F → buttons[4..7] all true
        let b: [UInt8] = [0x0C, 0x00, 0x00, 0x00, 0x00, 0x00, 0x0F]
        let r = decode(b, state: &st)
        guard case .aux(let aux) = r[0] else { return XCTFail("expected .aux") }
        XCTAssertFalse(aux.buttons[3])
        XCTAssertTrue(aux.buttons[4])
        XCTAssertTrue(aux.buttons[5])
        XCTAssertTrue(aux.buttons[6])
        XCTAssertTrue(aux.buttons[7])
    }

    func test0x0CExpressKeysAbsentWhenLengthUnder7() {
        var st = Intuos3Decoder.State()
        // length=5 → no bytes[5..6] → all buttons false
        let b: [UInt8] = [0x0C, 0x00, 0x00, 0x00, 0x00]
        let r = decode(b, state: &st)
        guard case .aux(let aux) = r[0] else { return XCTFail("expected .aux") }
        for i in 0..<8 {
            XCTAssertFalse(aux.buttons[i], "button \(i) should be false when length < 7")
        }
    }

    func test0x0CShortUnder5BytesRejected() {
        var st = Intuos3Decoder.State()
        let b: [UInt8] = [0x0C, 0x00, 0x00, 0x00]
        XCTAssertTrue(decode(b, state: &st).isEmpty)
    }
}
