// TabletKit — HID decoder layer for drawing tablets
// SPDX-FileCopyrightText: 2026 TabletKit contributors
// SPDX-License-Identifier: MPL-2.0
//
// Extended IntuosV1 decoder fixtures — USB pen path detail.
//
// The existing IntuosV1DecoderTests.swift has minimal coverage (dispatch,
// one tool-change, one prox-exit). This file covers the paths that were
// left out: coordinate/pressure/tilt decode, pen buttons, boundary-noise
// state machine, fallback toolEnter, mouse subtypes 0x06 and 0x08, and
// the aux report.
//
// No hardware capture; reports are synthesized from the decoder source
// comments and the Linux kernel wacom_intuos_general() reference.
import XCTest
@testable import TabletKit

final class IntuosV1DecoderExtendedTests: XCTestCase {

    // PTH-851 (Intuos Pro L, USB). maxPressure=2047 enables the status-bit
    // 11th-pressure-bit path.
    private let pth851 = DigitizerSpec(
        maxX: 44704, maxY: 27940, maxPressure: 2047,
        buttonCount: 8, hasTilt: true, hasDualRings: false,
        isPenDisplay: false, ringSlotCount: 4)

    // PTZ-631W (Intuos3 S, USB). maxPressure=1023 uses the >>1 normalization.
    private let ptz631w = DigitizerSpec(
        maxX: 25400, maxY: 20320, maxPressure: 1023,
        buttonCount: 0, hasTilt: true, hasDualRings: false,
        isPenDisplay: false, ringSlotCount: 0)

    private func decode(
        _ bytes: [UInt8], state: inout IntuosV1Decoder.State,
        spec: DigitizerSpec? = nil, family: DeviceFamily = .intuosProGen1
    ) -> [DecodeResult] {
        let s = spec ?? pth851
        let decoder = IntuosV1Decoder()
        return HIDReport.withReport(bytes) { report in
            decoder.decode(
                report: report,
                spec: s, state: &state, deviceFamily: family)
        }
    }

    // MARK: - Helpers

    /// 10-byte USB pen report (Report ID 0x10).
    /// Caller fills status/coord/pressure/tilt bytes.
    private func makePen(
        id: UInt8 = 0x10,
        status: UInt8,
        xHigh: UInt8 = 0, xLow: UInt8 = 0,
        yHigh: UInt8 = 0, yLow: UInt8 = 0,
        pressHigh: UInt8 = 0,    // byte[6]
        pressTiltLow: UInt8 = 0, // byte[7]
        tiltY: UInt8 = 0x40,     // byte[8] — 0x40 = zero tilt (biased 64)
        frac: UInt8 = 0          // byte[9]
    ) -> [UInt8] {
        [id, status, xHigh, xLow, yHigh, yLow, pressHigh, pressTiltLow, tiltY, frac]
    }

    // MARK: - 17-bit coordinate decode

    func testCoordinatesDecodedAsBE16ShiftedLeft1() {
        var st = IntuosV1Decoder.State()
        // X: (report[2]<<8 | report[3]) << 1 | ((report[9]>>1) & 1)
        // Y: (report[4]<<8 | report[5]) << 1 | (report[9] & 1)
        // With xHigh=0x01, xLow=0x00, yHigh=0x00, yLow=0x80, frac=0:
        // X = (0x0100 << 1) = 512, Y = (0x0080 << 1) = 256
        let b = makePen(status: 0x60, xHigh: 0x01, xLow: 0x00, yHigh: 0x00, yLow: 0x80)
        let r = decode(b, state: &st)
        let pt = r.compactMap { if case .pen(let p) = $0 { return p } else { return nil } }.first!
        XCTAssertEqual(pt.x, 512)
        XCTAssertEqual(pt.y, 256)
    }

    func testFractionalBitFromByte9AppendsToCoords() {
        var st = IntuosV1Decoder.State()
        // With xHigh=0, xLow=0, yHigh=0, yLow=0, frac=0x03:
        // X = 0 | ((0x03 >> 1) & 1) = 1; Y = 0 | (0x03 & 1) = 1
        let b = makePen(status: 0x60, frac: 0x03)
        let r = decode(b, state: &st)
        let pt = r.compactMap { if case .pen(let p) = $0 { return p } else { return nil } }.first!
        XCTAssertEqual(pt.x, 1)
        XCTAssertEqual(pt.y, 1)
    }

    // MARK: - 11-bit pressure formula

    func testPressureMaxFor2047Device() {
        var st = IntuosV1Decoder.State()
        // maxPressure=2047: rawPressure = report[6]<<3 | (report[7] & 0xC0)>>5 | (status & 1)
        // report[6]=0xFF → 0x7F8; report[7]=0xC0 → 0x06; status bit0=1 → total=2047
        let b = makePen(status: 0x61, pressHigh: 0xFF, pressTiltLow: 0xC0)
        let r = decode(b, state: &st)
        let pt = r.compactMap { if case .pen(let p) = $0 { return p } else { return nil } }.first!
        XCTAssertEqual(pt.pressure, 2047)
    }

    func testPressureShiftedRightFor1023Device() {
        var st = IntuosV1Decoder.State()
        // maxPressure=1023: statusBit=0, rawPressure = report[6]<<3 | (report[7]&0xC0)>>5, then >>1.
        // report[6]=0x7F → 127<<3=1016; report[7]=0xC0 → (0xC0>>5)=6; raw=1022; pressure=511.
        let b = makePen(status: 0x60, pressHigh: 0x7F, pressTiltLow: 0xC0)
        let r = decode(b, state: &st, spec: ptz631w)
        let pt = r.compactMap { if case .pen(let p) = $0 { return p } else { return nil } }.first!
        XCTAssertEqual(pt.pressure, 511)
    }

    // MARK: - Tilt decode (biased-64)

    func testTiltZeroAtNeutralBytes() {
        var st = IntuosV1Decoder.State()
        // tiltXRaw = ((report[7]<<1 & 0x7E) | report[8]>>7) - 64
        // tiltYRaw = (report[8] & 0x7F) - 64
        // report[7]=0x20, report[8]=0x40 → tiltXRaw=0, tiltYRaw=0
        let b = makePen(status: 0x60, pressTiltLow: 0x20, tiltY: 0x40)
        let r = decode(b, state: &st)
        let pt = r.compactMap { if case .pen(let p) = $0 { return p } else { return nil } }.first!
        XCTAssertEqual(pt.tiltX, 0.0, accuracy: 1e-6)
        XCTAssertEqual(pt.tiltY, 0.0, accuracy: 1e-6)
    }

    func testTiltMaxPositiveX() {
        var st = IntuosV1Decoder.State()
        // tiltXRaw=63 → tiltX=1.0: need ((report[7]<<1 & 0x7E) | report[8]>>7) = 127
        // report[7]=0x7F → 0x7E; report[8]=0xC0 → bit7=1 + tiltYRaw=(0x40-64)=0
        let b = makePen(status: 0x60, pressTiltLow: 0x7F, tiltY: 0xC0)
        let r = decode(b, state: &st)
        let pt = r.compactMap { if case .pen(let p) = $0 { return p } else { return nil } }.first!
        XCTAssertEqual(pt.tiltX, 1.0, accuracy: 0.001)
        XCTAssertEqual(pt.tiltY, 0.0, accuracy: 0.001)
    }

    func testTiltYPositive() {
        var st = IntuosV1Decoder.State()
        // tiltYRaw=63 → tiltY=1.0: report[8] & 0x7F = 127 → report[8]=0x7F
        // tiltXRaw: report[7]=0x20, report[8]=0x7F → bit7=0, tiltXRaw=(0x40)-64=0
        let b = makePen(status: 0x60, pressTiltLow: 0x20, tiltY: 0x7F)
        let r = decode(b, state: &st)
        let pt = r.compactMap { if case .pen(let p) = $0 { return p } else { return nil } }.first!
        XCTAssertEqual(pt.tiltX, 0.0, accuracy: 0.001)
        XCTAssertEqual(pt.tiltY, 1.0, accuracy: 0.001)
    }

    // MARK: - Hover distance

    func testHoverDistanceFromByte9High6Bits() {
        var st = IntuosV1Decoder.State()
        // hoverDistance = report[9] >> 2; frac=0xFC → hover=63
        let b = makePen(status: 0x60, frac: 0xFC)
        let r = decode(b, state: &st)
        let pt = r.compactMap { if case .pen(let p) = $0 { return p } else { return nil } }.first!
        XCTAssertEqual(pt.hoverDistance, 63)
    }

    // MARK: - Pen buttons

    func testPenButton1FromStatusBit1() {
        var st = IntuosV1Decoder.State()
        let b = makePen(status: 0x60 | 0x02)  // prox+conf+btn1
        let r = decode(b, state: &st)
        let pt = r.compactMap { if case .pen(let p) = $0 { return p } else { return nil } }.first!
        XCTAssertTrue(pt.penButton1)
        XCTAssertFalse(pt.penButton2)
    }

    func testPenButton2FromStatusBit2() {
        var st = IntuosV1Decoder.State()
        let b = makePen(status: 0x60 | 0x04)
        let r = decode(b, state: &st)
        let pt = r.compactMap { if case .pen(let p) = $0 { return p } else { return nil } }.first!
        XCTAssertFalse(pt.penButton1)
        XCTAssertTrue(pt.penButton2)
    }

    // MARK: - Eraser state (from prior tool-change)

    func testEraserFlagCarriedFromToolChange() {
        var st = IntuosV1Decoder.State()
        // Tool-change packet with eraser tool code (bit3 set).
        // Tool code extraction: UInt16(report[2])<<4 | UInt16(report[3])>>4 | ...
        // Simplest: set state.isEraser directly to simulate a prior tool-change.
        st.isEraser = true
        st.prevInProximity = true
        // Normal pen report (not tool-change) — eraser bit comes from state
        let b = makePen(status: 0x60)
        let r = decode(b, state: &st)
        let pt = r.compactMap { if case .pen(let p) = $0 { return p } else { return nil } }.first!
        XCTAssertTrue(pt.eraser)
    }

    // MARK: - Fallback toolEnter on first proximity

    func testFallbackToolEnterEmittedOnFirstProximityWithoutPriorToolChange() {
        var st = IntuosV1Decoder.State()
        // state.currentToolCode=0 and !prevInProximity → decoder synthesizes toolEnter
        let b = makePen(status: 0x60)
        let r = decode(b, state: &st)
        let hasToolEnter = r.contains { if case .toolEnter = $0 { return true }; return false }
        XCTAssertTrue(hasToolEnter, "Expected synthetic toolEnter on first proximity")
    }

    func testNoFallbackToolEnterOnSubsequentFrames() {
        var st = IntuosV1Decoder.State()
        st.prevInProximity = true
        st.currentToolCode = 0x0802  // already registered
        let b = makePen(status: 0x60)
        let r = decode(b, state: &st)
        let hasToolEnter = r.contains { if case .toolEnter = $0 { return true }; return false }
        XCTAssertFalse(hasToolEnter)
    }

    // MARK: - Boundary-noise exit state machine

    func testBoundaryNoiseBelowThresholdDoesNotExit() {
        var st = IntuosV1Decoder.State()
        st.prevInProximity = true
        st.currentToolCode = 0x0804  // Art Pen — the tool this heuristic is for
        // Boundary noise: bit5=prox=1, bit6=highConf=0 → status=0x20.
        // The genuine-exit path (!prox && !conf) is not triggered here.
        let b = makePen(status: 0x20)
        _ = decode(b, state: &st)
        XCTAssertTrue(st.prevInProximity, "Should stay in proximity below exit threshold")
        XCTAssertEqual(st.exitFrameCount, 1)
    }

    func testBoundaryNoiseExitsAtThresholdForRotationPen() {
        // Art Pen (0x0804, hasRotation): the rotation sensor makes the
        // confidence bit oscillate at the tracking boundary, so a sustained
        // run of low-confidence frames really is the pen leaving.
        var st = IntuosV1Decoder.State()
        st.prevInProximity = true
        st.currentToolCode = 0x0804
        let b = makePen(status: 0x20)  // prox=1, conf=0
        var lastR: [DecodeResult] = []
        for _ in 0..<proximityExitFrames {
            lastR = decode(b, state: &st)
        }
        let hasExit = lastR.contains {
            if case .pen(let p) = $0 { return !p.inProximity }; return false
        }
        XCTAssertTrue(hasExit, "Expected proximity exit at threshold for an Art Pen")
        XCTAssertFalse(st.prevInProximity)
    }

    func testSustainedLowConfidenceIsHoverForPlainStylus() {
        // Grip Pen (0x0802, no rotation): status 0x20 with position live and
        // pressure zero is a high hover that can persist indefinitely while a
        // hand rests with the pen above the tablet. It must NOT be read as the
        // pen leaving — only the genuine both-bits-clear signal ends proximity.
        var st = IntuosV1Decoder.State()
        st.prevInProximity = true
        st.currentToolCode = 0x0802
        let b = makePen(status: 0x20, xHigh: 0x12, xLow: 0x34, yHigh: 0x22, yLow: 0x45)
        var sawExit = false
        for _ in 0..<(proximityExitFrames * 4) {
            let r = decode(b, state: &st)
            if r.contains(where: { if case .pen(let p) = $0 { return !p.inProximity }; return false }) {
                sawExit = true
            }
        }
        XCTAssertFalse(sawExit, "A plain stylus must not fabricate a proximity exit from sustained hover")
        XCTAssertTrue(st.prevInProximity, "Plain stylus stays in proximity through a long hover")
    }

    func testUnknownToolCodeTreatedAsNonRotation() {
        // No tool-change packet seen, currentToolCode still 0: the rotation
        // lookup returns false, so sustained 0x20 does not synthesize an exit.
        var st = IntuosV1Decoder.State()
        st.prevInProximity = true
        st.currentToolCode = 0
        let b = makePen(status: 0x20, xHigh: 0x10, yHigh: 0x20)
        var sawExit = false
        for _ in 0..<(proximityExitFrames * 3) {
            let r = decode(b, state: &st)
            if r.contains(where: { if case .pen(let p) = $0 { return !p.inProximity }; return false }) {
                sawExit = true
            }
        }
        XCTAssertFalse(sawExit, "Unknown tool code must not fabricate a proximity exit")
    }

    func testGenuineExitStillEndsProximityForPlainStylus() {
        // Both bits clear (status 0x00) is the real "pen out" signal and must
        // still work regardless of the rotation-pen gate above.
        var st = IntuosV1Decoder.State()
        st.prevInProximity = true
        st.currentToolCode = 0x0802
        st.lastX = 1000; st.lastY = 2000
        let r = decode(makePen(status: 0x00), state: &st)
        let hasExit = r.contains {
            if case .pen(let p) = $0 { return !p.inProximity }; return false
        }
        XCTAssertTrue(hasExit, "Genuine both-bits-clear exit must still fire for a plain stylus")
        XCTAssertFalse(st.prevInProximity)
    }

    func testHighConfidenceResetsExitFrameCount() {
        var st = IntuosV1Decoder.State()
        st.prevInProximity = true
        st.currentToolCode = 0x0804  // Art Pen — exitFrameCount only accrues meaningfully here
        let noisy = makePen(status: 0x20)  // prox=1, conf=0
        let clean  = makePen(status: 0x60)  // prox=1, conf=1
        _ = decode(noisy, state: &st)
        _ = decode(noisy, state: &st)
        XCTAssertEqual(st.exitFrameCount, 2)
        _ = decode(clean, state: &st)
        XCTAssertEqual(st.exitFrameCount, 0)
        XCTAssertTrue(st.prevInProximity)
    }

    // MARK: - Mouse subtype 0x06 (KC-100 cordless mouse)

    func testMouseSubtype06EmitsPenWithMouseButtons() {
        var st = IntuosV1Decoder.State()
        // subtype = (status >> 1) & 0x0F = 0x06 → status = 0x40 | 0x20 | (0x06 << 1) = 0x6C
        // report[6]: bit0=left, bit1=middle, bit2=right → 0x05 = left+right
        let b: [UInt8] = [0x10, 0x6C, 0, 0, 0, 0, 0x05, 0x00, 0x00, 0x00]
        let r = decode(b, state: &st)
        let pt = r.compactMap { if case .pen(let p) = $0 { return p } else { return nil } }.first!
        // penButton1=(buttons & 0x01), penButton2=(buttons & 0x04)
        // 0x05: bit0=left→penButton1, bit2=right→penButton2
        XCTAssertTrue(pt.penButton1)
        XCTAssertTrue(pt.penButton2)
    }

    func testMouseSubtype06WheelUp() {
        var st = IntuosV1Decoder.State()
        // report[7]: bit7=1 → wheelDelta = 1 - 0 = +1
        let b: [UInt8] = [0x10, 0x6C, 0, 0, 0, 0, 0x00, 0x80, 0x00, 0x00]
        let r = decode(b, state: &st)
        let pt = r.compactMap { if case .pen(let p) = $0 { return p } else { return nil } }.first!
        XCTAssertEqual(pt.mouseWheelDelta, 1)
    }

    func testMouseSubtype06WheelDown() {
        var st = IntuosV1Decoder.State()
        // report[7]: bit6=1 → wheelDelta = 0 - 1 = -1
        let b: [UInt8] = [0x10, 0x6C, 0, 0, 0, 0, 0x00, 0x40, 0x00, 0x00]
        let r = decode(b, state: &st)
        let pt = r.compactMap { if case .pen(let p) = $0 { return p } else { return nil } }.first!
        XCTAssertEqual(pt.mouseWheelDelta, -1)
    }

    func testMouseSubtype06MiddleButton() {
        var st = IntuosV1Decoder.State()
        // report[6] bit1 = middle button
        let b: [UInt8] = [0x10, 0x6C, 0, 0, 0, 0, 0x02, 0x00, 0x00, 0x00]
        let r = decode(b, state: &st)
        let pt = r.compactMap { if case .pen(let p) = $0 { return p } else { return nil } }.first!
        XCTAssertTrue(pt.mouseMiddleButton)
    }

    /// The first frame is from a PTH-850 capture as a KC-100 came down; the
    /// second changes only the height, to where that mouse rested.
    func testMouseReportsHeight() {
        var st = IntuosV1Decoder.State()
        func height(_ byte9: UInt8) -> Int? {
            decode([0x02, 0xEC, 0x32, 0xE4, 0x20, 0x9C, 0x00, 0x21, 0x43, byte9], state: &st)
                .compactMap { if case .pen(let p) = $0 { return p.hoverDistance } else { return nil } }.first
        }
        XCTAssertEqual(height(0xEC), 59)
        XCTAssertEqual(height(0x64), 25)
    }

    /// From a PTH-850 capture: a KC-100 lifted out of range and brought back
    /// with its left button held throughout. Weak frames blank the button.
    func testMouseKeepsItsButtonThroughWeakFrames() {
        var st = IntuosV1Decoder.State()
        func point(_ bytes: [UInt8]) -> TabletPoint? {
            decode(bytes, state: &st).compactMap { if case .pen(let p) = $0 { return p } else { return nil } }.first
        }
        let near: [UInt8] = [0x02, 0xEC, 0x20, 0xBF, 0x27, 0xD2, 0x01, 0x1F, 0xC0, 0xEE]
        XCTAssertEqual(point(near)?.penButton1, true)
        let weak = point([0x02, 0x2C, 0x20, 0x25, 0x27, 0x7A, 0, 0, 0, 0xFF])
        XCTAssertEqual(weak?.penButton1, true)
        XCTAssertEqual(weak?.weakSignalHeld, true)
        let inRangeOnly = point([0x02, 0x20, 0x20, 0x05, 0x27, 0x07, 0, 0, 0, 0xFC])
        XCTAssertEqual(inRangeOnly?.penButton1, true)
        XCTAssertEqual(inRangeOnly?.weakSignalHeld, true)
        XCTAssertEqual(inRangeOnly?.hoverDistance, IntuosV1Decoder.maxHoverDistance)
        let exit = point([0x02, 0x80, 0, 0, 0, 0, 0, 0, 0, 0])
        XCTAssertEqual(exit?.inProximity, false)
        XCTAssertEqual(exit?.penButton1, false)
        // A new approach starts with nothing held.
        let approach = point([0x02, 0x2C, 0x20, 0x25, 0x27, 0x7A, 0, 0, 0, 0xFF])
        XCTAssertEqual(approach?.penButton1, false)
        XCTAssertEqual(approach?.weakSignalHeld, false)
        XCTAssertEqual(point(near)?.penButton1, true)
        // A full report with the button up releases it.
        XCTAssertEqual(point([0x02, 0xEC, 0x20, 0xBF, 0x27, 0xD2, 0x00, 0x1F, 0xC0, 0xEE])?.penButton1, false)
    }

    func testMouseSideButtons() {
        var st = IntuosV1Decoder.State()
        func point(_ status: UInt8, _ buttons: UInt8) -> TabletPoint? {
            decode([0x02, status, 0x20, 0xBF, 0x27, 0xD2, buttons, 0x1F, 0xC0, 0xEE], state: &st)
                .compactMap { if case .pen(let p) = $0 { return p } else { return nil } }.first
        }
        XCTAssertEqual(point(0xEC, 0x08).map { [$0.penButton4, $0.penButton5] }, [true, false])
        XCTAssertEqual(point(0xEC, 0x10).map { [$0.penButton4, $0.penButton5] }, [false, true])
        let weak = point(0x2C, 0)
        XCTAssertEqual(weak?.penButton5, true)
        XCTAssertEqual(weak?.weakSignalHeld, true)
        XCTAssertEqual(point(0xEC, 0x07).map { [$0.penButton4, $0.penButton5] }, [false, false])
    }

    // MARK: - Mouse subtype 0x08 (2D cursor)

    func testMouseSubtype08ButtonsAndWheel() {
        var st = IntuosV1Decoder.State()
        // subtype=0x08 → status = 0x40 | 0x20 | (0x08 << 1) = 0x70
        // report[8]: penButton1=bit2, penButton2=bit4, middle=bit3, wheel bits [1:0]
        // btnByte=0x15 = 0001_0101: bit0=1(wheelUp), bit1=0, bit2=1(btn1), bit4=1(btn2)
        // wheelDelta = (0x15 & 0x01) - ((0x15 & 0x02) >> 1) = 1 - 0 = 1
        let b: [UInt8] = [0x10, 0x70, 0, 0, 0, 0, 0, 0, 0x15, 0x00]
        let r = decode(b, state: &st)
        let pt = r.compactMap { if case .pen(let p) = $0 { return p } else { return nil } }.first!
        XCTAssertTrue(pt.penButton1)
        XCTAssertTrue(pt.penButton2)
        XCTAssertEqual(pt.mouseWheelDelta, 1)
    }

    func testMouseSubtype08WheelDown() {
        var st = IntuosV1Decoder.State()
        // btnByte=0x02: bit1=1 → wheelDelta = 0 - 1 = -1
        let b: [UInt8] = [0x10, 0x70, 0, 0, 0, 0, 0, 0, 0x02, 0x00]
        let r = decode(b, state: &st)
        let pt = r.compactMap { if case .pen(let p) = $0 { return p } else { return nil } }.first!
        XCTAssertEqual(pt.mouseWheelDelta, -1)
    }

    // MARK: - Aux report (0x11)

    func testAuxReportDecodesAllEightBits() {
        var st = IntuosV1Decoder.State()
        // report[1] = 0xFF → all 8 buttons true
        let r = decode([0x11, 0xFF], state: &st)
        XCTAssertEqual(r.count, 1)
        guard case .aux(let aux) = r[0] else { return XCTFail("expected .aux") }
        XCTAssertTrue(aux.buttons.prefix(8).allSatisfy { $0 })
    }

    func testAuxReportSingleButton() {
        var st = IntuosV1Decoder.State()
        let r = decode([0x11, 0x08], state: &st)  // bit 3
        guard case .aux(let aux) = r[0] else { return XCTFail() }
        XCTAssertFalse(aux.buttons[2])
        XCTAssertTrue(aux.buttons[3])
        XCTAssertFalse(aux.buttons[4])
    }

    func testCintiq13HDPadReadsBytes3And4() {
        var st = IntuosV1Decoder.State()
        // Captured DTH-1300 frame: byte 1 is the 0x80 marker, not a key.
        let r = decode([0x11, 0x80, 0x00, 0x01, 0x08, 0, 0, 0, 0, 0], state: &st, family: .cintiq)
        guard case .aux(let aux) = r[0] else { return XCTFail("expected .aux") }
        XCTAssertEqual(aux.buttons.count, 9)
        XCTAssertEqual(aux.buttons.indices.filter { aux.buttons[$0] }, [0, 4])
    }

    func testCintiq13HDPadIdleHasNoButtons() {
        var st = IntuosV1Decoder.State()
        let r = decode([0x11, 0x80, 0, 0, 0, 0, 0, 0, 0, 0], state: &st, family: .cintiq)
        guard case .aux(let aux) = r[0] else { return XCTFail("expected .aux") }
        XCTAssertFalse(aux.buttons.contains(true))
    }

    func testAuxTooShortReturnsEmpty() {
        var st = IntuosV1Decoder.State()
        XCTAssertTrue(decode([0x11], state: &st).isEmpty)
    }

    // MARK: - Tool-change serial and tool-code decode

    func testToolChangeDecodesMungedSerialAndCode() {
        var st = IntuosV1Decoder.State()
        // Status 0xC2 is a tool change. report[3] >> 4 = 8 sets tool code
        // bit 3, which marks the eraser.
        var b = [UInt8](repeating: 0, count: 10)
        b[0] = 0x10
        b[1] = 0xC2
        b[3] = 0x80
        let r = decode(b, state: &st)
        guard case .toolEnter(let tool)? = r.first else {
            return XCTFail("expected .toolEnter, got \(r)")
        }
        XCTAssertTrue(tool.isEraser, "tool code bit3 should mark eraser")
    }

    /// Intuos4 at the edge of range: tool change, exit, tool change, with no
    /// position between, then data. One tool enter.
    func testRepeatedToolChangeWithoutPositionEntersOnce() {
        var st = IntuosV1Decoder.State()
        let change: [UInt8] = [0x02, 0xC2, 0x80, 0x42, 0x48, 0x0D, 0xE2, 0x11, 0x00, 0x00]
        let exit: [UInt8] = [0x02, 0x80, 0, 0, 0, 0, 0, 0, 0, 0]
        var enters = 0
        for report in [change, exit, change, exit, change, [0x02, 0xE0, 0x21, 0xD3, 0x08, 0xD8, 0x00, 0x20, 0x78, 0xD1]] {
            enters += decode(report, state: &st).filter { if case .toolEnter = $0 { return true }; return false }.count
        }
        XCTAssertEqual(enters, 1)
    }
}
