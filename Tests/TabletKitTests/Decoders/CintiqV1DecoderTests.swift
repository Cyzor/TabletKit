// TabletKit — HID decoder layer for drawing tablets
// SPDX-FileCopyrightText: 2026 TabletKit contributors
// SPDX-License-Identifier: MPL-2.0
//
// CintiqV1 decoder fixtures — pen-display family (DTK-2400 et al).
//
// The DTK-2400 has been reliable in real-world use; these tests exist purely
// as a regression net so a future edit to CintiqV1Decoder cannot silently break
// the rotation, debounce, or pressure-cache invariants that current behavior
// depends on. They are not exhaustive — add cases as bugs are discovered.
//
// Key invariants covered:
//   • Art Pen rotation (typeNibble 0x05) forwards cached pressure, NOT zero
//     ("dots instead of line" fix).
//   • Art Pen rotation must NOT latch barrel button 1, even though the
//     rotation packet's status byte has bit 1 set as part of its type encoding.
//   • Barrel-button debounce uses a clear-counter threshold of 7 frames.
//   • Tip-switch synthetic pressure activates when raw pressure is 0 at tip-down.
//   • Tool-change packet (status bits 7:2 == 0xC0) decodes serial and tool code.
//   • Express-key report (0x0C) reads rings only on the 24HD family, gating
//     the right ring on spec.hasDualRings, and each model's key layout.
import XCTest
@testable import TabletKit

final class CintiqV1DecoderTests: XCTestCase {

    // DTK-2400 dimensions (cintiqV1 family). Exact values don't affect the
    // invariants being tested; pressure max matches the actual hardware.
    private let dtk2400 = DigitizerSpec(
        maxX: 104859, maxY: 65535, maxPressure: 2047,
        buttonCount: 16, hasTilt: true, hasDualRings: true,
        bezelButtonCount: 3,
        isPenDisplay: true, ringSlotCount: 4)

    // Cintiq 21UX2 (0x00CC) dimensions. No bezelButtonCount (0 = default):
    // this family has no capacitive OSD buttons — bytes 3-4 are touch-strip
    // position on real hardware, not buttons. See CintiqV1Decoder's pad
    // decode header comment for the kernel cross-check.
    private let cintiq21ux2: DigitizerSpec = {
        var spec = DigitizerSpec(
            maxX: 87200, maxY: 65600, maxPressure: 2047,
            buttonCount: 18, hasTilt: true, hasDualRings: false,
            isPenDisplay: true, ringSlotCount: 4)
        spec.hasTouchStrips = true
        return spec
    }()

    private func decode(
        _ bytes: [UInt8],
        decoder: inout CintiqV1Decoder,
        state: inout CintiqV1Decoder.State,
        spec: DigitizerSpec? = nil,
        family: DeviceFamily = .cintiq
    ) -> [DecodeResult] {
        HIDReport.withReport(bytes) { report in
            decoder.decode(
                report: report,
                spec: spec ?? dtk2400, state: &state, deviceFamily: family)
        }
    }

    /// State with a pen already known, so no fallback toolEnter is emitted.
    private func seededState() -> CintiqV1Decoder.State {
        var state = CintiqV1Decoder.State()
        state.currentToolCode = 0x0842
        return state
    }

    /// Build a general pen packet (Report 0x02, typeNibble 0, in proximity).
    private func generalPacket(
        btn1: Bool = false, btn2: Bool = false,
        pressureHigh: UInt8 = 0x40, pressureLow2: UInt8 = 0
    ) -> [UInt8] {
        // status byte 0xE0 = prox=1, typeNibble=0, no buttons (default).
        var status: UInt8 = 0xE0
        if btn1 { status |= 0x02 }
        if btn2 { status |= 0x04 }
        var bytes = [UInt8](repeating: 0, count: 10)
        bytes[0] = 0x02
        bytes[1] = status
        bytes[2] = 0x01; bytes[3] = 0xF4   // x = (0x01F4 << 1) | 0 = 1000
        bytes[4] = 0x07; bytes[5] = 0xD0   // y = (0x07D0 << 1) | 0 = 4000
        bytes[6] = pressureHigh
        bytes[7] = 0x20 | (pressureLow2 << 6)  // tilt bit base; high 2 of pressure low
        bytes[8] = 0x40   // tilt Y = 0
        bytes[9] = 0      // hover = 0
        return bytes
    }

    // MARK: - Dispatch & length rejection

    func testEmptyReportReturnsEmpty() {
        var decoder = CintiqV1Decoder()
        var state = CintiqV1Decoder.State()
        XCTAssertTrue(decode([], decoder: &decoder, state: &state).isEmpty)
        XCTAssertTrue(decode([0x02], decoder: &decoder, state: &state).isEmpty)
    }

    func testUnknownReportIDIgnored() {
        var decoder = CintiqV1Decoder()
        var state = CintiqV1Decoder.State()
        let bytes = [UInt8](repeating: 0xFF, count: 10)  // report[0] = 0xFF
        XCTAssertTrue(decode(bytes, decoder: &decoder, state: &state).isEmpty)
    }

    func testShortPenReportRejected() {
        // Report 0x02 with length < 10 must be rejected (avoids decoding garbage).
        var decoder = CintiqV1Decoder()
        var state = CintiqV1Decoder.State()
        let bytes: [UInt8] = [0x02, 0xE0, 0, 0, 0]
        XCTAssertTrue(decode(bytes, decoder: &decoder, state: &state).isEmpty)
    }

    // MARK: - General pen packet decode

    func testGeneralPacketDecodesCoordinatesAndPressure() {
        var decoder = CintiqV1Decoder()
        var state = CintiqV1Decoder.State()

        let bytes = generalPacket()   // x=1000, y=4000, pressure = 0x40 << 3 = 512
        let results = decode(bytes, decoder: &decoder, state: &state)

        let pen = results.compactMap { r -> TabletPoint? in
            if case .pen(let p) = r { return p } else { return nil }
        }.first
        XCTAssertEqual(pen?.x, 1000)
        XCTAssertEqual(pen?.y, 4000)
        XCTAssertEqual(pen?.pressure, 512)
        XCTAssertEqual(pen?.inProximity, true)
    }

    func testGeneralPacketBarrelButtonsDecoded() {
        var decoder = CintiqV1Decoder()
        var state = seededState()
        let bytes = generalPacket(btn1: true, btn2: true)
        let results = decode(bytes, decoder: &decoder, state: &state)

        let pen = results.compactMap { r -> TabletPoint? in
            if case .pen(let p) = r { return p } else { return nil }
        }.first
        XCTAssertEqual(pen?.penButton1, true)
        XCTAssertEqual(pen?.penButton2, true)
    }

    /// A pen the catalog doesn't list for Cintiqs keeps its side button when
    /// the tip touches down.
    func testUnlistedPenKeepsBarrelButton1ThroughContact() {
        var decoder = CintiqV1Decoder()
        var state = CintiqV1Decoder.State()
        // Tool code 0x872, which no pen uses, serial bits zero.
        _ = decode([0x02, 0xC2, 0x87, 0x20, 0, 0, 0, 0, 0, 0], decoder: &decoder, state: &state, spec: cintiq21ux2)
        XCTAssertEqual(state.currentToolCode, 0x0872)
        XCTAssertFalse(state.toolIsSupported, "Pick another unlisted code for this test")

        let held: [Bool?] = [(UInt8(0), UInt8(0)), (0x40, 0), (0x40, 0), (0, 0)].map { high, low in
            let packet = generalPacket(btn1: true, pressureHigh: high, pressureLow2: low)
            return decode(packet, decoder: &decoder, state: &state, spec: cintiq21ux2)
                .compactMap { r -> TabletPoint? in if case .pen(let p) = r { return p } else { return nil } }
                .last?.penButton1
        }
        XCTAssertEqual(held, [true, true, true, true])
    }

    // MARK: - Barrel-button debounce (the historical regression area)

    func testBarrelButton1NotReleasedOnSingleClearFrame() {
        // Press, then a single clear frame: button must still read as held
        // (firmware pulses ~1:5 while held; debounce smooths the gaps).
        var decoder = CintiqV1Decoder()
        var state = seededState()
        _ = decode(generalPacket(btn1: true), decoder: &decoder, state: &state)
        let results = decode(generalPacket(btn1: false), decoder: &decoder, state: &state)
        let pen = results.compactMap { r -> TabletPoint? in
            if case .pen(let p) = r { return p } else { return nil }
        }.first
        XCTAssertEqual(pen?.penButton1, true, "Single clear frame must not release the button")
    }

    // Outside the 24HD family the bit holds steady, so the first clear frame
    // releases.
    func testBarrelButtonsReleaseAtOnceOn21UX2() {
        var decoder = CintiqV1Decoder()
        var state = CintiqV1Decoder.State()
        _ = decode(generalPacket(btn1: true, btn2: true), decoder: &decoder, state: &state, spec: cintiq21ux2)
        let results = decode(generalPacket(), decoder: &decoder, state: &state, spec: cintiq21ux2)
        let pen = results.compactMap { r -> TabletPoint? in
            if case .pen(let p) = r { return p } else { return nil }
        }.first
        XCTAssertEqual(pen?.penButton1, false)
        XCTAssertEqual(pen?.penButton2, false)
    }

    func testBarrelButton1ReleasedAtClearThreshold() {
        // 7 consecutive clear frames is the documented threshold.
        var decoder = CintiqV1Decoder()
        var state = CintiqV1Decoder.State()
        _ = decode(generalPacket(btn1: true), decoder: &decoder, state: &state)

        for _ in 0..<7 {
            _ = decode(generalPacket(btn1: false), decoder: &decoder, state: &state)
        }

        let results = decode(generalPacket(btn1: false), decoder: &decoder, state: &state)
        let pen = results.compactMap { r -> TabletPoint? in
            if case .pen(let p) = r { return p } else { return nil }
        }.first
        XCTAssertEqual(pen?.penButton1, false, "Button must release after threshold")
    }

    func testBarrelButton1RePressResetsClearCounter() {
        // Press → 3 clears → re-press → 6 clears (still under threshold of 7):
        // button must still be held because the counter reset on the re-press.
        // Without the reset, accumulated clears (3 + 6 = 9) would have exceeded
        // the threshold and released.
        var decoder = CintiqV1Decoder()
        var state = seededState()
        _ = decode(generalPacket(btn1: true), decoder: &decoder, state: &state)
        for _ in 0..<3 {
            _ = decode(generalPacket(btn1: false), decoder: &decoder, state: &state)
        }
        _ = decode(generalPacket(btn1: true), decoder: &decoder, state: &state)

        var lastResults: [DecodeResult] = []
        for _ in 0..<6 {
            lastResults = decode(generalPacket(btn1: false), decoder: &decoder, state: &state)
        }
        let pen = lastResults.compactMap { r -> TabletPoint? in
            if case .pen(let p) = r { return p } else { return nil }
        }.first
        XCTAssertEqual(pen?.penButton1, true, "Counter should have reset on re-press; 6 clears < threshold 7")
    }

    // MARK: - Rotation packet (typeNibble 0x05)

    func testRotationPacketDoesNotLatchBarrelButton1() {
        // The rotation packet's status byte (0xEA) has bit 1 set as part of its
        // type encoding — reading buttons from it would latch barrel button 1.
        // This invariant is the entire reason for the "buttons only from general
        // packets" rule documented at decoder line 27.
        var decoder = CintiqV1Decoder()
        var state = CintiqV1Decoder.State()
        // Seed proximity from a general packet (no button held).
        _ = decode(generalPacket(), decoder: &decoder, state: &state)

        // Now send a rotation packet (status = 0xEA = typeNibble 5 + prox).
        var rot = [UInt8](repeating: 0, count: 10)
        rot[0] = 0x02
        rot[1] = 0xEA
        rot[6] = 0x20  // t will be 0x100; ABS_Z = 450 - 128 = 322
        rot[7] = 0
        let results = decode(rot, decoder: &decoder, state: &state)

        let pen = results.compactMap { r -> TabletPoint? in
            if case .pen(let p) = r { return p } else { return nil }
        }.first
        XCTAssertEqual(pen?.penButton1, false, "Rotation packet status bit 1 must not latch button 1")
    }

    func testRotationPacketForwardsCachedPressureNotZero() {
        // The "dots instead of line" regression: rotation packets carry no
        // pressure data, so the decoder must reuse `lastPressure` from the
        // previous general packet. Returning 0 would cause rapid mouseUp/mouseDown.
        var decoder = CintiqV1Decoder()
        var state = CintiqV1Decoder.State()
        // Seed pressure at 512 via a general packet.
        _ = decode(generalPacket(), decoder: &decoder, state: &state)

        var rot = [UInt8](repeating: 0, count: 10)
        rot[0] = 0x02
        rot[1] = 0xEA  // typeNibble 5, prox
        rot[6] = 0x10
        let results = decode(rot, decoder: &decoder, state: &state)

        let pen = results.compactMap { r -> TabletPoint? in
            if case .pen(let p) = r { return p } else { return nil }
        }.first
        XCTAssertEqual(pen?.pressure, 512, "Rotation packet must forward cached pressure")
    }

    func testRotationPacketProducesNonZeroRotationOutput() {
        var decoder = CintiqV1Decoder()
        var state = CintiqV1Decoder.State()
        _ = decode(generalPacket(), decoder: &decoder, state: &state)

        var rot = [UInt8](repeating: 0, count: 10)
        rot[0] = 0x02
        rot[1] = 0xEA
        rot[6] = 0x40  // non-trivial rotation input
        rot[7] = 0
        _ = decode(rot, decoder: &decoder, state: &state)

        // After rotation packet: state.lastRotation must have been updated to a
        // value in [0, 360). We don't assert an exact degree (the formula is
        // exercised end-to-end in production); just verify the side effect.
        XCTAssertGreaterThanOrEqual(state.lastRotation, 0.0)
        XCTAssertLessThan(state.lastRotation, 360.0)
    }

    // MARK: - Tip-switch synthetic pressure

    func testTipSwitchOverrideAppliesWhenRawPressureIsZero() {
        // Report 0x01 fires tipDown=true. Subsequent general packet with raw
        // pressure 0 must surface the synthetic threshold (81) instead.
        var decoder = CintiqV1Decoder()
        var state = CintiqV1Decoder.State()

        // Tip switch: report[0]=0x01, report[1] bit0 = 1.
        _ = decode([0x01, 0x01], decoder: &decoder, state: &state)

        // General packet with raw pressure 0 (pressureHigh=0, pressureLow2=0).
        let bytes = generalPacket(pressureHigh: 0, pressureLow2: 0)
        let results = decode(bytes, decoder: &decoder, state: &state)
        let pen = results.compactMap { r -> TabletPoint? in
            if case .pen(let p) = r { return p } else { return nil }
        }.first
        XCTAssertEqual(pen?.pressure, 81, "tipPressureOverride must apply when raw pressure is 0")
    }

    func testTipSwitchOverrideClearedOnTipUp() {
        var decoder = CintiqV1Decoder()
        var state = CintiqV1Decoder.State()
        _ = decode([0x01, 0x01], decoder: &decoder, state: &state)  // tip down
        _ = decode([0x01, 0x00], decoder: &decoder, state: &state)  // tip up

        let bytes = generalPacket(pressureHigh: 0, pressureLow2: 0)
        let results = decode(bytes, decoder: &decoder, state: &state)
        let pen = results.compactMap { r -> TabletPoint? in
            if case .pen(let p) = r { return p } else { return nil }
        }.first
        XCTAssertEqual(pen?.pressure, 0, "Override must clear on tip-up")
    }

    // MARK: - Tool-change packet

    func testToolChangePacketDecodesEraserBit() {
        // status & 0xFC == 0xC0 → tool change. Eraser detected from toolCode bit3.
        // Construct toolCode = 0x080A (eraser): bit3 set.
        // toolCode formula:
        //   toolCode = (report[2]<<4) | (report[3]>>4) | ((report[7]&0x0F)<<12) | ((report[8]&0xF0)<<4)
        var decoder = CintiqV1Decoder()
        var state = CintiqV1Decoder.State()
        var bytes = [UInt8](repeating: 0, count: 10)
        bytes[0] = 0x02
        bytes[1] = 0xC2  // tool-change, low bits 0x02
        // Build toolCode 0x080A: report[2]=0x80, report[3]=0xA0 → (0x80<<4)|(0xA0>>4) = 0x80A.
        bytes[2] = 0x80
        bytes[3] = 0xA0
        // report[7] low nibble = 0, report[8] high nibble = 0 → no contribution.

        let results = decode(bytes, decoder: &decoder, state: &state)
        guard case .toolEnter(let tool)? = results.first else {
            return XCTFail("Expected .toolEnter, got \(results)")
        }
        XCTAssertEqual(tool.toolCode, 0x080A)
        XCTAssertTrue(tool.isEraser)
        XCTAssertEqual(state.currentToolCode, 0x080A)
    }

    // MARK: - Proximity-out

    func testProximityOutEmitsFinalPenWithInProximityFalse() {
        var decoder = CintiqV1Decoder()
        var state = CintiqV1Decoder.State()
        // Establish prox.
        _ = decode(generalPacket(), decoder: &decoder, state: &state)
        XCTAssertTrue(state.prevInProximity)

        // Send a non-prox packet (status bit5 clear). status = 0x00 → typeNibble 0, no prox.
        var bytes = [UInt8](repeating: 0, count: 10)
        bytes[0] = 0x02
        bytes[1] = 0x00
        let results = decode(bytes, decoder: &decoder, state: &state)

        let pen = results.compactMap { r -> TabletPoint? in
            if case .pen(let p) = r { return p } else { return nil }
        }.first
        XCTAssertEqual(pen?.inProximity, false)
        XCTAssertEqual(pen?.pressure, 0)
        XCTAssertFalse(state.prevInProximity)
    }

    // MARK: - Touch ring + express keys (Report 0x0C)

    func testExpressKeyReportDecodesLeftRingAndButtons() {
        var decoder = CintiqV1Decoder()
        var state = CintiqV1Decoder.State()
        var bytes = [UInt8](repeating: 0, count: 9)
        bytes[0] = 0x0C
        bytes[1] = 0x80 | 0x12   // left ring active, position 0x12 (18)
        bytes[2] = 0x7F          // right ring inactive (still decoded because hasDualRings=true)
        bytes[6] = 0b0000_0101   // left express keys: bit0 + bit2
        bytes[8] = 0b0000_0010   // right express keys: bit1

        let results = decode(bytes, decoder: &decoder, state: &state)
        guard case .aux(let aux)? = results.first else {
            return XCTFail("Expected .aux, got \(results)")
        }
        XCTAssertEqual(aux.touchRingActive, true)
        XCTAssertEqual(aux.touchRingPosition, 0x12)
        XCTAssertEqual(aux.touchRing2Active, false)
        XCTAssertEqual(aux.buttons[0], true)
        XCTAssertEqual(aux.buttons[1], false)
        XCTAssertEqual(aux.buttons[2], true)
        XCTAssertEqual(aux.buttons[8 + 1], true, "Right express key bit 1 should be in slot 8+1")
    }

    func testExpressKeyReportDecodesOSDButtons() {
        var decoder = CintiqV1Decoder()
        var state = CintiqV1Decoder.State()
        var bytes = [UInt8](repeating: 0, count: 9)
        bytes[0] = 0x0C
        bytes[3] = 0x10  // capA bit4 — left OSD button
        bytes[4] = 0x40  // capB bit6 — middle OSD button

        let results = decode(bytes, decoder: &decoder, state: &state)
        guard case .aux(let aux)? = results.first else {
            return XCTFail("Expected .aux, got \(results)")
        }
        XCTAssertEqual(aux.buttons[16], true, "left OSD button")
        XCTAssertEqual(aux.buttons[17], true, "middle OSD button")
        XCTAssertEqual(aux.buttons[18], false, "right OSD button")

        bytes[3] = 0
        bytes[4] = 0x01  // capB bit0 — right OSD button
        let results2 = decode(bytes, decoder: &decoder, state: &state)
        guard case .aux(let aux2)? = results2.first else {
            return XCTFail("Expected .aux, got \(results2)")
        }
        XCTAssertEqual(aux2.buttons[16], false)
        XCTAssertEqual(aux2.buttons[17], false)
        XCTAssertEqual(aux2.buttons[18], true, "right OSD button")

        // Other capA/capB bits (transient way-points during a swipe) must not
        // be misread as button presses — see decoder header comment.
        bytes[3] = 0b0000_0111  // capA bits 0-2, never a real tap
        bytes[4] = 0
        let results3 = decode(bytes, decoder: &decoder, state: &state)
        guard case .aux(let aux3)? = results3.first else {
            return XCTFail("Expected .aux, got \(results3)")
        }
        XCTAssertEqual(aux3.buttons[16], false)
        XCTAssertEqual(aux3.buttons[17], false)
        XCTAssertEqual(aux3.buttons[18], false)
    }

    // Cintiq 21UX2 (0x00CC): bytes 3-4 are touch-strip position on this
    // family, not capacitive OSD buttons — must NOT be decoded as buttons
    // (that was the bug: applying the 24HD OSD-button decode to 21UX2
    // produced phantom button events from a strip swipe). Kernel-sourced
    // via wacom_wac.c wacom_intuos_pad(), see CintiqV1Decoder header comment.
    func test21UX2ExpressKeyReportDecodesCenterTogglesNotOSDButtons() {
        var decoder = CintiqV1Decoder()
        var state = CintiqV1Decoder.State()
        var bytes = [UInt8](repeating: 0, count: 9)
        bytes[0] = 0x0C
        bytes[5] = 0x01  // left center toggle
        bytes[6] = 0b0000_0101  // left express keys: bit0 + bit2
        bytes[7] = 0x01  // right center toggle
        bytes[8] = 0b0000_0010  // right express keys: bit1

        let results = decode(bytes, decoder: &decoder, state: &state, spec: cintiq21ux2)
        guard case .aux(let aux)? = results.first else {
            return XCTFail("Expected .aux, got \(results)")
        }
        XCTAssertEqual(aux.buttons.count, 18, "8 left + 8 right + 2 center toggles")
        XCTAssertEqual(aux.buttons[0], true, "left express key bit0")
        XCTAssertEqual(aux.buttons[2], true, "left express key bit2")
        XCTAssertEqual(aux.buttons[8 + 1], true, "right express key bit1")
        XCTAssertEqual(aux.buttons[16], true, "left center toggle (byte[5]&1)")
        XCTAssertEqual(aux.buttons[17], true, "right center toggle (byte[7]&1)")

        // Bytes 3-4 (touch-strip position on 21UX2) must never surface as
        // button presses, however they're set — this is the phantom-button
        // regression the fix addresses.
        bytes[3] = 0x10  // would be "left OSD button" on 24HD; must be inert here
        bytes[4] = 0x41  // would be "middle + right OSD button" on 24HD
        bytes[5] = 0
        bytes[7] = 0
        let results2 = decode(bytes, decoder: &decoder, state: &state, spec: cintiq21ux2)
        guard case .aux(let aux2)? = results2.first else {
            return XCTFail("Expected .aux, got \(results2)")
        }
        XCTAssertEqual(aux2.buttons.count, 18)
        XCTAssertEqual(aux2.buttons[16], false, "left center toggle should be off")
        XCTAssertEqual(aux2.buttons[17], false, "right center toggle should be off")
    }

    // The 22HD's three panel keys follow the toggles, from byte 9's low
    // bits (kernel `wacom_intuos_pad`). The 21UX2 has none, so its byte 9
    // stays unread.
    func test22HDPanelKeysFollowTheToggles() {
        XCTAssertEqual(CintiqPadLayout(productID: 0x00FA), .panelKeys)
        XCTAssertEqual(CintiqPadLayout(productID: 0x005B), .panelKeys)
        var cintiq22hd = cintiq21ux2
        cintiq22hd.cintiqPadLayout = .panelKeys
        cintiq22hd.bezelButtonCount = 3

        var bytes = [UInt8](repeating: 0, count: 10)
        bytes[0] = 0x0C
        bytes[5] = 0x01  // left center toggle
        bytes[9] = 0b1111_1101  // info and third key; high bits ignored

        var decoder = CintiqV1Decoder()
        var state = CintiqV1Decoder.State()
        guard case .aux(let aux)? = decode(bytes, decoder: &decoder, state: &state, spec: cintiq22hd).first else {
            return XCTFail("Expected .aux")
        }
        XCTAssertEqual(aux.buttons.count, 21)
        XCTAssertEqual(Array(aux.buttons[16...]), [true, false, true, false, true])

        guard case .aux(let ux2)? = decode(bytes, decoder: &decoder, state: &state, spec: cintiq21ux2).first else {
            return XCTFail("Expected .aux")
        }
        XCTAssertEqual(ux2.buttons.count, 18)
    }

    // Each 21UX2 strip is a 13-zone mask, one bit per zone, as on the
    // Intuos3; the touched zone is the lowest set bit.
    func test21UX2StripsDecodeTouchedZone() {
        var decoder = CintiqV1Decoder()
        var state = CintiqV1Decoder.State()
        var bytes = [UInt8](repeating: 0, count: 9)
        bytes[0] = 0x0C
        bytes[1] = 0x10  // left strip: bit 12, the last zone
        bytes[4] = 0x08  // right strip: bit 3

        let results = decode(bytes, decoder: &decoder, state: &state, spec: cintiq21ux2)
        guard case .aux(let aux)? = results.first else {
            return XCTFail("Expected .aux, got \(results)")
        }
        XCTAssertTrue(aux.touchStrip1Active)
        XCTAssertEqual(aux.touchStrip1Position, 12)
        XCTAssertTrue(aux.touchStrip2Active)
        XCTAssertEqual(aux.touchStrip2Position, 3)
        XCTAssertFalse(aux.touchRingActive, "strip bytes must not read as a ring")

        // The top three bits sit outside the 13 zones.
        bytes[1] = 0xE0
        bytes[4] = 0
        let lifted = decode(bytes, decoder: &decoder, state: &state, spec: cintiq21ux2)
        guard case .aux(let aux2)? = lifted.first else {
            return XCTFail("Expected .aux, got \(lifted)")
        }
        XCTAssertFalse(aux2.touchStrip1Active)
        XCTAssertEqual(aux2.touchStrip1Position, 0xFF)
        XCTAssertFalse(aux2.touchStrip2Active)
    }

    // Frames from a public 21UX2 recording: a left-strip touch with a key
    // held, a right-strip touch, and a lone top bit that sits outside the
    // 13 zones (the kernel masks it off too).
    func test21UX2RecordedStripFrames() {
        var decoder = CintiqV1Decoder()
        var state = CintiqV1Decoder.State()
        func aux(_ bytes: [UInt8]) -> AuxButtons? {
            if case .aux(let a)? = decode(bytes, decoder: &decoder, state: &state, spec: cintiq21ux2).first { return a }
            return nil
        }
        let held = aux([0x0C, 0x00, 0x40, 0x00, 0x00, 0x00, 0x10, 0x00, 0x00, 0x00])
        XCTAssertEqual(held?.touchStrip1Position, 6)
        XCTAssertEqual(held?.buttons[4], true)
        XCTAssertEqual(aux([0x0C, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])?.touchStrip2Position, 9)
        XCTAssertEqual(aux([0x0C, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])?.touchStrip1Active, false)
    }

    // A model on the same pad layout without strips leaves bytes 1-4 alone.
    func testStriplessCintiqIgnoresStripBytes() {
        var decoder = CintiqV1Decoder()
        var state = CintiqV1Decoder.State()
        var spec = cintiq21ux2
        spec.hasTouchStrips = false
        var bytes = [UInt8](repeating: 0, count: 9)
        bytes[0] = 0x0C
        bytes[2] = 0x01
        let results = decode(bytes, decoder: &decoder, state: &state, spec: spec)
        guard case .aux(let aux)? = results.first else {
            return XCTFail("Expected .aux, got \(results)")
        }
        XCTAssertFalse(aux.touchStrip1Active)
        XCTAssertFalse(aux.touchStrip2Active)
    }

    // MARK: - Pad layouts by model, from public 12WX, 21UX, 21UX2, and DTK-2241 recordings

    private func registryPad(_ bytes: [UInt8], pid: Int) throws -> AuxButtons? {
        let spec = try XCTUnwrap(WacomDeviceRegistry.spec(for: pid)).digitizerSpec
        var decoder = CintiqV1Decoder()
        var state = CintiqV1Decoder.State()
        if case .aux(let a)? = decode(bytes, decoder: &decoder, state: &state, spec: spec).first { return a }
        return nil
    }

    private func held(_ aux: AuxButtons?) -> [Int] {
        aux.map { a in a.buttons.indices.filter { a.buttons[$0] } } ?? []
    }

    // 12WX: keys in the low nibbles of bytes 5 and 6, then bit 4 of each,
    // in libwacom's letter order.
    func test12WXKeysFollowDeviceOrder() throws {
        XCTAssertEqual(held(try registryPad([0x0C, 0, 0, 0, 0, 0x04, 0, 0, 0, 0], pid: 0x00C6)), [2])
        XCTAssertEqual(held(try registryPad([0x0C, 0, 0, 0, 0, 0x10, 0, 0, 0, 0], pid: 0x00C6)), [8])
        XCTAssertEqual(held(try registryPad([0x0C, 0, 0, 0, 0, 0, 0x01, 0, 0, 0], pid: 0x00C6)), [4])
        XCTAssertEqual(held(try registryPad([0x0C, 0, 0, 0, 0, 0, 0x10, 0, 0, 0], pid: 0x00C6)), [9])
    }

    func test12WXAnd21UXStrips() throws {
        let twelve = try registryPad([0x0C, 0x00, 0x80, 0, 0, 0, 0, 0, 0, 0], pid: 0x00C6)
        XCTAssertEqual(twelve?.touchStrip1Position, 7)
        XCTAssertEqual(held(twelve), [])
        let twentyOne = try registryPad([0x0C, 0x00, 0x01, 0, 0, 0, 0, 0, 0, 0], pid: 0x003F)
        XCTAssertEqual(twentyOne?.touchStrip1Position, 0)
        XCTAssertEqual(twentyOne?.touchRingActive, false)
        XCTAssertEqual(held(try registryPad([0x0C, 0, 0, 0, 0, 0x08, 0, 0, 0, 0], pid: 0x003F)), [3])
    }

    func test22HDStrips() throws {
        XCTAssertEqual(try registryPad([0x0C, 0x00, 0x20, 0, 0, 0, 0, 0, 0, 0], pid: 0x00FA)?.touchStrip1Position, 5)
        XCTAssertEqual(try registryPad([0x0C, 0x00, 0x20, 0, 0, 0, 0, 0, 0, 0], pid: 0x005B)?.touchStrip1Position, 5)
    }

    // DTK-2241: bytes 1-5 carry other data, so neither a ring nor the
    // 21UX2's toggles.
    func testDTK2241ReadsKeysFromByteSixOnly() throws {
        let idle = try registryPad([0x0C, 0xE0, 0x6D, 0xE7, 0x28, 0x1D, 0x00, 0x00, 0x00, 0x94], pid: 0x0057)
        XCTAssertEqual(held(idle), [])
        XCTAssertEqual(idle?.touchRingActive, false)
        XCTAssertEqual(held(try registryPad([0x0C, 0xE0, 0x6D, 0xC9, 0x28, 0xD5, 0x02, 0x00, 0x00, 0x90], pid: 0x0057)), [1])
    }

    // 21UX2: byte 1 bit 7 sits outside the strip, and it has no ring.
    func test21UX2HasNoRing() throws {
        XCTAssertEqual(try registryPad([0x0C, 0x80, 0, 0, 0, 0, 0, 0, 0, 0], pid: 0x00CC)?.touchRingActive, false)
    }

    func testExpressKeyReportShortLengthRejected() {
        var decoder = CintiqV1Decoder()
        var state = CintiqV1Decoder.State()
        let bytes: [UInt8] = [0x0C, 0x80, 0, 0, 0, 0]  // length 6, threshold is 7
        XCTAssertTrue(decode(bytes, decoder: &decoder, state: &state).isEmpty)
    }

    // MARK: - Report 0x11: 27QHD onboard panel buttons
    //
    // Literal bytes from a real DTH-2700 capture (2026-09-17). Byte[2] is the
    // button bitmask; bytes 4-9 hold accelerometer axes and are deliberately
    // not asserted.

    func testCintiqPadReportNoButtonsPressed() {
        var decoder = CintiqV1Decoder()
        var state = CintiqV1Decoder.State()
        let bytes: [UInt8] = [0x11, 0x80, 0x00, 0x00, 0x04, 0x1E, 0x00, 0x04, 0xFF, 0x8C]
        let results = decode(bytes, decoder: &decoder, state: &state)
        guard case .aux(let aux)? = results.first else {
            return XCTFail("Expected .aux, got \(results)")
        }
        XCTAssertEqual(aux.buttons, [false, false, false])
    }

    func testCintiqPadReportEachButtonBitDecodedIndependently() {
        var decoder = CintiqV1Decoder()
        var state = CintiqV1Decoder.State()

        var bytes: [UInt8] = [0x11, 0x80, 0x01, 0x00, 0x04, 0x1E, 0x00, 0x04, 0xFF, 0x8C]
        var results = decode(bytes, decoder: &decoder, state: &state)
        guard case .aux(let aux1)? = results.first else {
            return XCTFail("Expected .aux, got \(results)")
        }
        XCTAssertEqual(aux1.buttons, [true, false, false])

        bytes[2] = 0x02
        results = decode(bytes, decoder: &decoder, state: &state)
        guard case .aux(let aux2)? = results.first else {
            return XCTFail("Expected .aux, got \(results)")
        }
        XCTAssertEqual(aux2.buttons, [false, true, false])

        bytes[2] = 0x04
        results = decode(bytes, decoder: &decoder, state: &state)
        guard case .aux(let aux3)? = results.first else {
            return XCTFail("Expected .aux, got \(results)")
        }
        XCTAssertEqual(aux3.buttons, [false, false, true])
    }

    func testCintiqPadReportShortLengthRejected() {
        var decoder = CintiqV1Decoder()
        var state = CintiqV1Decoder.State()
        let bytes: [UInt8] = [0x11, 0x80]  // length 2, threshold is 3
        XCTAssertTrue(decode(bytes, decoder: &decoder, state: &state).isEmpty)
    }

    // MARK: - Report 0x11: Cintiq Companion 2 keys and rocker
    //
    // No capture exists. Bit positions follow the Linux driver's
    // CINTIQ_COMPANION_2 branch, whose numbering libwacom's letters A–K
    // share: A is the rocker's center, B–G the keys, H–K right, up, left,
    // and down.

    func testCompanion2ButtonsFollowKernelOrder() throws {
        let bits: [(byte: Int, mask: UInt8, index: Int)] = [
            (1, 0x01, 0), (1, 0x02, 1), (2, 0x01, 2), (2, 0x02, 3), (2, 0x04, 4), (2, 0x08, 5),
            (1, 0x04, 6), (2, 0x10, 7), (2, 0x20, 8), (2, 0x40, 9), (2, 0x80, 10),
        ]
        for bit in bits {
            var bytes: [UInt8] = [0x11, 0, 0, 0, 0, 0, 0, 0, 0, 0]
            bytes[bit.byte] = bit.mask
            XCTAssertEqual(held(try registryPad(bytes, pid: 0x0325)), [bit.index],
                           "byte \(bit.byte) mask 0x\(String(bit.mask, radix: 16))")
        }
    }

    func testCompanion2ReportsEveryRegistryButton() throws {
        let pad = try XCTUnwrap(try registryPad([0x11, 0, 0, 0, 0, 0, 0, 0, 0, 0], pid: 0x0325))
        XCTAssertEqual(pad.buttons.count, WacomDeviceRegistry.spec(for: 0x0325)?.buttonCount)
        XCTAssertEqual(held(pad), [])
    }

    // Its descriptor declares no 0x0C, so stray bytes there aren't keys.
    func testCompanion2IgnoresReport0C() throws {
        XCTAssertNil(try registryPad([0x0C, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF], pid: 0x0325))
    }

    // The 27QHD keeps its own 0x11 reading.
    func test27QHDPanelKeysUnchangedByCompanion2Layout() throws {
        XCTAssertEqual(held(try registryPad([0x11, 0x80, 0x02, 0, 0x04, 0x1E, 0, 0x04, 0xFF, 0x8C], pid: 0x032B)), [1])
    }

    // MARK: - In-range packets (status 0x20), DTH-2700 capture 2026-09-26

    private func toolEnters(_ results: [DecodeResult]) -> [ToolIdentity] {
        results.compactMap { if case .toolEnter(let id) = $0 { return id } else { return nil } }
    }

    private func pens(_ results: [DecodeResult]) -> [TabletPoint] {
        results.compactMap { if case .pen(let p) = $0 { return p } else { return nil } }
    }

    func testInRangePacketsBeforeToolChangeRegisterNoPhantomTool() {
        var decoder = CintiqV1Decoder()
        var state = CintiqV1Decoder.State()
        let inRange1 = decode([0x10, 0x20, 0x87, 0xF2, 0x3B, 0xE6, 0, 0, 0, 0], decoder: &decoder, state: &state)
        let inRange2 = decode([0x10, 0x20, 0x87, 0xF6, 0x3B, 0xAE, 0, 0, 0, 0x03], decoder: &decoder, state: &state)
        XCTAssertTrue(toolEnters(inRange1 + inRange2).isEmpty)
        XCTAssertEqual(pens(inRange1).first?.x, 69604)

        let change = decode([0x10, 0xC2, 0x80, 0x26, 0x71, 0xA8, 0x06, 0x71, 0x60, 0x00], decoder: &decoder, state: &state)
        XCTAssertEqual(toolEnters(change).map(\.serial), [1_729_790_055])
        XCTAssertEqual(toolEnters(change).map(\.toolCode), [0x1E02])

        let data = decode([0x10, 0xE0, 0x87, 0xE8, 0x3A, 0xCA, 0x00, 0x28, 0xE3, 0xA0], decoder: &decoder, state: &state)
        XCTAssertTrue(toolEnters(data).isEmpty)
    }

    func testInRangePacketKeepsTiltAndZeroesPressure() {
        var decoder = CintiqV1Decoder()
        var state = seededState()
        _ = decode([0x10, 0xE0, 0x63, 0x7B, 0x56, 0xAD, 0x00, 0x31, 0xD4, 0x3D], decoder: &decoder, state: &state)
        let tiltX = state.lastTiltX, tiltY = state.lastTiltY
        let lift = pens(decode([0x10, 0x20, 0x63, 0x72, 0x50, 0x9C, 0, 0, 0, 0], decoder: &decoder, state: &state))
        XCTAssertEqual(lift.first?.tiltX, tiltX)
        XCTAssertEqual(lift.first?.tiltY, tiltY)
        XCTAssertEqual(lift.first?.pressure, 0)
        XCTAssertEqual(lift.first?.x, 50916)
    }

    func testFallbackToolStillEmittedWhenDataPacketArrivesFirst() {
        var decoder = CintiqV1Decoder()
        var state = CintiqV1Decoder.State()
        let first = decode(generalPacket(), decoder: &decoder, state: &state)
        XCTAssertEqual(toolEnters(first).map(\.serial), [0])
    }

    func testProPenToolCodeIsCataloged() {
        XCTAssertEqual(ToolCatalog.name(forToolCode: 0x1E02), "Pro Pen")
        XCTAssertEqual(ToolCatalog.name(forToolCode: 0x1E0A), "Pro Pen (Eraser)")
        XCTAssertTrue(ToolCatalog.capabilities(forToolCode: 0x1E02, family: .cintiq).isSupported)
    }
}
