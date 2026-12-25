// TabletKit — HID decoder layer for drawing tablets
// SPDX-FileCopyrightText: 2026 TabletKit contributors
// SPDX-License-Identifier: MPL-2.0
//
// BPT3 touch/pad container fixtures (Report ID 0x02, 64 bytes) for the
// IntuosV1 decoder path — CTH-690 Intuos Art (PID 0x033E), INTUOSHT2 family.
//
// Format confirmed by user discovery capture 2026-07-03: up to 7 × 8-byte
// messages at offset 2; message count in byte 1 bits 2:0. Finger messages
// use slot keys 2–17 with 12-bit X/Y; the express-key message is 0x80.
// Containers carry only changed contacts, so slot state must persist.
import XCTest

@testable import TabletKit

final class IntuosV1DecoderBPT3TouchTests: XCTestCase {

    private let cth690 = DigitizerSpec(
        maxX: 21600, maxY: 13500, maxPressure: 2047,
        buttonCount: 4, hasFingerTouch: true, maxTouchContacts: 16)

    private func decode(
        _ bytes: [UInt8], spec: DigitizerSpec? = nil, state: inout IntuosV1Decoder.State
    ) -> [DecodeResult] {
        let decoder = IntuosV1Decoder()
        let spec = spec ?? cth690
        return HIDReport.withReport(bytes) { report -> [DecodeResult] in
            decoder.decode(
                report: report,
                spec: spec, state: &state, deviceFamily: .intuosProGen1)
        }
    }

    /// Build a 64-byte BPT3 container from 8-byte messages.
    private func makeContainer(_ messages: [[UInt8]]) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 64)
        bytes[0] = 0x02
        bytes[1] = UInt8(messages.count)
        for (i, msg) in messages.prefix(7).enumerated() {
            for (j, b) in msg.prefix(8).enumerated() {
                bytes[2 + i * 8 + j] = b
            }
        }
        return bytes
    }

    /// Touch message: slot key, down flag, 12-bit X/Y, width, height.
    private func touchMsg(
        slot: UInt8, down: Bool, x: Int, y: Int, width: UInt8 = 3, height: UInt8 = 3
    ) -> [UInt8] {
        [
            slot,
            down ? 0x80 : 0x00,
            UInt8((x >> 4) & 0xFF),
            UInt8((y >> 4) & 0xFF),
            UInt8(((x & 0x0F) << 4) | (y & 0x0F)),
            width, height, 0,
        ]
    }

    private func contacts(_ results: [DecodeResult]) -> [TouchContact]? {
        for result in results {
            if case .touch(let list) = result { return list }
        }
        return nil
    }

    // MARK: - Capture fixture

    /// First sampled container from the 2026-07-03 CTH-690 discovery capture:
    /// slot 2 lifting plus slot 5 down at (1301, 1335).
    func testCaptureFirstSample() {
        var s = IntuosV1Decoder.State()
        var bytes = [UInt8](repeating: 0, count: 64)
        let head: [UInt8] = [
            0x02, 0x02,
            0x02, 0x20, 0x57, 0x4D, 0x9E, 0x02, 0x02, 0x00,
            0x05, 0x88, 0x51, 0x53, 0x57, 0x03, 0x03, 0x00,
        ]
        bytes.replaceSubrange(0..<head.count, with: head)
        let results = decode(bytes, state: &s)
        guard let list = contacts(results) else {
            return XCTFail("expected .touch, got \(results)")
        }
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list[0].id, 5)
        XCTAssertEqual(list[0].x, 1301)
        XCTAssertEqual(list[0].y, 1335)
    }

    // MARK: - Gating

    func testRejectedWithoutFingerTouch() {
        var s = IntuosV1Decoder.State()
        let penOnly = DigitizerSpec(
            maxX: 21600, maxY: 13500, maxPressure: 2047, buttonCount: 4)
        let bytes = makeContainer([touchMsg(slot: 2, down: true, x: 100, y: 200)])
        XCTAssertTrue(decode(bytes, spec: penOnly, state: &s).isEmpty)
        XCTAssertTrue(s.bpt3TouchSlots.isEmpty)
    }

    // MARK: - Slot state

    func testSlotStatePersistsAcrossContainers() {
        var s = IntuosV1Decoder.State()
        _ = decode(makeContainer([touchMsg(slot: 2, down: true, x: 1000, y: 500)]), state: &s)
        // Second container mentions only slot 3; slot 2 must remain active.
        let results = decode(
            makeContainer([touchMsg(slot: 3, down: true, x: 2000, y: 800)]), state: &s)
        guard let list = contacts(results) else { return XCTFail("expected .touch") }
        XCTAssertEqual(list.map(\.id), [2, 3])
        XCTAssertEqual(list[0].x, 1000)
        XCTAssertEqual(list[1].x, 2000)
    }

    /// Intuos5 sends the contact's area first, then a byte that says nothing
    /// about size. Later tablets send width and height.
    func testContactSizeByGeneration() throws {
        let message = touchMsg(slot: 2, down: true, x: 100, y: 100, width: 4, height: 92)
        for (productID, size) in [(0x0028, 4), (0x0315, 92), (0x033E, 92)] {
            var s = IntuosV1Decoder.State()
            let spec = try XCTUnwrap(WacomDeviceRegistry.spec(for: productID)).digitizerSpec
            let list = try XCTUnwrap(contacts(decode(makeContainer([message]), spec: spec, state: &s)))
            XCTAssertEqual(list.map(\.contactArea), [size], String(format: "0x%04X", productID))
        }
    }

    func testReleaseRemovesContact() {
        var s = IntuosV1Decoder.State()
        _ = decode(
            makeContainer([
                touchMsg(slot: 2, down: true, x: 1000, y: 500),
                touchMsg(slot: 3, down: true, x: 2000, y: 800),
            ]), state: &s)
        let results = decode(
            makeContainer([touchMsg(slot: 2, down: false, x: 0, y: 0)]), state: &s)
        guard let list = contacts(results) else { return XCTFail("expected .touch") }
        XCTAssertEqual(list.map(\.id), [3])
    }

    func testTwelveBitCoordinateExtremes() {
        var s = IntuosV1Decoder.State()
        let results = decode(
            makeContainer([touchMsg(slot: 2, down: true, x: 4095, y: 4095)]), state: &s)
        guard let list = contacts(results) else { return XCTFail("expected .touch") }
        XCTAssertEqual(list[0].x, 4095)
        XCTAssertEqual(list[0].y, 4095)
    }

    // MARK: - Pen arbitration is the injector's job, not this decoder's

    /// The decoder no longer suppresses contacts while a pen is in proximity —
    /// it emits them and `InputInjector` (`touchPenConfirmedBusy` &c.) decides,
    /// same as the `.intuosV2` families. This used to fail on a PTH-850 Grip
    /// Pen whose low-confidence hover thrashed `prevInProximity` and killed
    /// touch for the whole time a hand rested near the tablet.
    func testContactsPassThroughRegardlessOfPenProximity() {
        var s = IntuosV1Decoder.State()
        s.prevInProximity = true
        let results = decode(
            makeContainer([touchMsg(slot: 2, down: true, x: 1000, y: 500)]), state: &s)
        guard let list = contacts(results) else { return XCTFail("expected .touch") }
        XCTAssertEqual(list.count, 1, "contacts must not be dropped at the decoder for pen proximity")
        XCTAssertEqual(list[0].x, 1000)
    }

    func testPenProximityDoesNotFlushActiveContacts() {
        var s = IntuosV1Decoder.State()
        _ = decode(makeContainer([touchMsg(slot: 2, down: true, x: 1000, y: 500)]), state: &s)
        s.prevInProximity = true  // pen entered proximity via a 0x10 report
        // A pad-only container while the pen is in proximity must leave the
        // tracked contact alone — the injector's wind-down handles teardown.
        let results = decode(makeContainer([[0x80, 0x00, 0, 0, 0, 0, 0, 0]]), state: &s)
        // Pad-only container carries no touch message, so no .touch result.
        XCTAssertNil(contacts(results))
        XCTAssertEqual(s.bpt3TouchSlots.count, 1, "contact stays tracked; injector owns arbitration")
    }

    /// A sustained pen-in-proximity state (real or a thrashing decoder flag)
    /// must never latch touch off at this layer.
    func testSustainedPenProximityNeverLatchesTouchOff() {
        var s = IntuosV1Decoder.State()
        s.prevInProximity = true

        var penReport = [UInt8](repeating: 0, count: 10)
        penReport[0] = 0x10
        penReport[1] = 0xE0

        let container = makeContainer([touchMsg(slot: 2, down: true, x: 1000, y: 500)])
        for _ in 0..<600 {
            _ = decode(penReport, state: &s)
            guard let list = contacts(decode(container, state: &s)) else {
                return XCTFail("expected .touch")
            }
            XCTAssertEqual(list.count, 1, "touch must keep coming regardless of pen proximity")
        }
    }

    // MARK: - Express keys (pad message 0x80)

    func testPadMessageAllFourKeys() {
        var s = IntuosV1Decoder.State()
        let results = decode(makeContainer([[0x80, 0x0F, 0, 0, 0, 0, 0, 0]]), state: &s)
        guard case .aux(let aux)? = results.first else {
            return XCTFail("expected .aux, got \(results)")
        }
        XCTAssertEqual(aux.buttons, [true, true, true, true])
    }

    func testPadMessageSingleKeyBits() {
        for (bit, index) in [(UInt8(0x01), 0), (0x02, 1), (0x04, 2), (0x08, 3)] {
            var s = IntuosV1Decoder.State()
            let results = decode(makeContainer([[0x80, bit, 0, 0, 0, 0, 0, 0]]), state: &s)
            guard case .aux(let aux)? = results.first else {
                return XCTFail("expected .aux for bit \(bit)")
            }
            var expected = [false, false, false, false]
            expected[index] = true
            XCTAssertEqual(aux.buttons, expected)
        }
    }

    // MARK: - Pen report sanity (capture fixture)

    /// First pen report from the capture ("10 E0 10 82 15 4F 00 00 00 FF"):
    /// classic Intuos packet — confirms the existing intuosV1 pen path fits
    /// the CTH-690 without changes.
    func testCapturePenSample() {
        var s = IntuosV1Decoder.State()
        let bytes: [UInt8] = [0x10, 0xE0, 0x10, 0x82, 0x15, 0x4F, 0x00, 0x00, 0x00, 0xFF]
        let results = decode(bytes, state: &s)
        guard case .pen(let point)? = results.last else {
            return XCTFail("expected .pen, got \(results)")
        }
        XCTAssertEqual(point.x, 8453)  // (0x1082 << 1) | 1
        XCTAssertEqual(point.y, 10911)  // (0x154F << 1) | 1
        XCTAssertEqual(point.pressure, 0)
        XCTAssertTrue(point.inProximity)
    }
    // MARK: - Liftoff bitmap (message ID 0x81)

    /// Idle frame shape: [3..4] is the still-down mask.
    private func liftoffFrame(mask: UInt16) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 64)
        bytes[0] = 0x02
        bytes[1] = 0x01
        bytes[2] = 0x81
        bytes[3] = UInt8(mask & 0xFF)
        bytes[4] = UInt8(mask >> 8)
        return bytes
    }

    func testLiftoffMaskEndsContactsNotInTheMask() {
        var s = IntuosV1Decoder.State()
        _ = decode(
            makeContainer([touchMsg(slot: 2, down: true, x: 1785, y: 2021)]), state: &s)
        XCTAssertEqual(s.bpt3TouchSlots.count, 1, "contact is latched")

        let results = decode(liftoffFrame(mask: 0), state: &s)
        XCTAssertTrue(s.bpt3TouchSlots.isEmpty, "an all-clear mask ends every contact")
        guard case .touch(let contacts)? = results.last else {
            return XCTFail("expected .touch, got \(results)")
        }
        XCTAssertTrue(contacts.isEmpty, "the liftoff is reported, not merely dropped")
    }

    func testLiftoffMaskKeepsContactsStillDown() {
        var s = IntuosV1Decoder.State()
        _ = decode(
            makeContainer([
                touchMsg(slot: 2, down: true, x: 100, y: 200),
                touchMsg(slot: 3, down: true, x: 300, y: 400),
            ]), state: &s)
        XCTAssertEqual(s.bpt3TouchSlots.count, 2)

        // Bit 0 = slot 2. Keep slot 2 down, end slot 3.
        let results = decode(liftoffFrame(mask: 0b0000_0001), state: &s)
        XCTAssertEqual(Array(s.bpt3TouchSlots.keys), [2], "only the masked-out slot ends")
        guard case .touch(let contacts)? = results.last else {
            return XCTFail("expected .touch, got \(results)")
        }
        XCTAssertEqual(contacts.map(\.id), [2])
    }

    /// Nothing latched: stay silent rather than emit empty updates forever.
    func testRepeatedLiftoffFramesWithNothingDownEmitNothing() {
        var s = IntuosV1Decoder.State()
        XCTAssertTrue(decode(liftoffFrame(mask: 0), state: &s).isEmpty)
        XCTAssertTrue(decode(liftoffFrame(mask: 0), state: &s).isEmpty)
    }

    /// 0x81 is not a slot key; its bytes would decode to nonsense.
    func testLiftoffFrameIsNotDecodedAsAContact() {
        var s = IntuosV1Decoder.State()
        _ = decode(liftoffFrame(mask: 0xFFFF), state: &s)
        XCTAssertTrue(s.bpt3TouchSlots.isEmpty, "0x81 never creates a contact")
    }

    /// Intuos5 S/L recordings: a liftoff mask that still lists two slots,
    /// followed in the same report by messages lifting both.
    func testMessagesAfterLiftoffMaskStillApply() {
        var s = IntuosV1Decoder.State()
        _ = decode(
            makeContainer([
                touchMsg(slot: 2, down: true, x: 100, y: 200),
                touchMsg(slot: 3, down: true, x: 300, y: 400),
            ]), state: &s)
        // The mask in bytes 3-4 still lists slots 2 and 3.
        let bytes = makeContainer([
            [0x81, 0x03, 0x00], touchMsg(slot: 2, down: false, x: 0, y: 0), touchMsg(slot: 3, down: false, x: 0, y: 0),
        ])
        let results = decode(bytes, state: &s)
        XCTAssertTrue(s.bpt3TouchSlots.isEmpty)
        guard case .touch(let contacts)? = results.last else {
            return XCTFail("expected .touch, got \(results)")
        }
        XCTAssertTrue(contacts.isEmpty)
    }

    /// Intuos PT S recording: a finger lands in the report that carries the mask.
    func testFingerLandingWithLiftoffMaskIsKept() {
        var s = IntuosV1Decoder.State()
        let bytes = makeContainer([[0x81, 0x01, 0x00], touchMsg(slot: 2, down: true, x: 500, y: 600)])
        _ = decode(bytes, state: &s)
        XCTAssertEqual(Array(s.bpt3TouchSlots.keys), [2])
    }
}
