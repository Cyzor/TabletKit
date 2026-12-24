// TabletKit — HID decoder layer for drawing tablets
// SPDX-FileCopyrightText: 2026 TabletKit contributors
// SPDX-License-Identifier: MPL-2.0
//
// Misread pen identities on IntuosV2 tablets. A PTH-860 reported a Pro Pen
// 2's serial with some 1-bits read as 0, and another reported a Grip Pen's
// tool code 0x0802 as 0x0800 for several entries, in frames marked high
// confidence. `resolveIdentity` maps both back to the pen. The serials here are
// made up, with the same bits missing.
import XCTest
@_spi(TabletKitInternals) @testable import TabletKit

final class IntuosV2SerialMisreadTests: XCTestCase {

    private let pth860 = DigitizerSpec(
        maxX: 62200, maxY: 43200, maxPressure: 8191,
        buttonCount: 8, hasTilt: true, hasDualRings: false,
        isPenDisplay: false, ringSlotCount: 4, tiltMaxDegrees: 64.0)

    private let real: UInt32 = 0xB4D1_7C08
    /// Six misreads of it.
    private let misreads: [UInt32] = [
        0x94D1_7C08, 0x3490_6C08, 0xA4D1_5C08, 0x0010_0000, 0xB411_7C08, 0x0080_0000,
    ]

    private func decode(_ bytes: [UInt8], state: inout IntuosV2Decoder.State) -> [DecodeResult] {
        let decoder = IntuosV2Decoder()
        return HIDReport.withReport(bytes) { report -> [DecodeResult] in
            decoder.decode(report: report, spec: pth860, state: &state, deviceFamily: .intuosProGen2)
        }
    }

    /// USB pen report 0x10 with the serial at [17..20] and tool code at [21..22].
    private func usb(serial: UInt32, toolCode: UInt16 = 0x0842, status: UInt8 = 0x60) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 192)
        bytes[0] = 0x10
        bytes[1] = status
        bytes[2] = 0x10; bytes[5] = 0x10
        if status & 0x01 != 0 { bytes[8] = 0x00; bytes[9] = 0x04 }
        bytes[16] = 16
        for i in 0..<4 { bytes[17 + i] = UInt8(truncatingIfNeeded: serial >> (i * 8)) }
        bytes[21] = UInt8(toolCode & 0xFF)
        bytes[22] = UInt8(toolCode >> 8)
        return bytes
    }

    /// Bluetooth 361-byte container with one in-range frame and the serial at [99..102].
    private func bt(serial: UInt32, toolCode: UInt16 = 0x0842) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 361)
        bytes[0] = 0x80
        bytes[1] = 0xE0
        for i in 0..<4 { bytes[99 + i] = UInt8(truncatingIfNeeded: serial >> (i * 8)) }
        bytes[103] = UInt8(toolCode & 0xFF)
        bytes[104] = UInt8(toolCode >> 8)
        return bytes
    }

    private let exitFrame: [UInt8] = {
        var bytes = [UInt8](repeating: 0, count: 192)
        bytes[0] = 0x10
        return bytes
    }()

    private func enters(_ results: [DecodeResult]) -> [ToolIdentity] {
        results.compactMap { if case .toolEnter(let t) = $0 { return t } else { return nil } }
    }

    // MARK: - The rule

    func testReportedMisreadsResolveToThePen() {
        var state = IntuosV2Decoder.State()
        XCTAssertEqual(state.resolveSerial(real, toolCode: 0x0842), real)
        for misread in misreads {
            XCTAssertEqual(state.resolveSerial(misread, toolCode: 0x0842), real,
                           String(format: "0x%08X", misread))
        }
        XCTAssertEqual(state.seenSerials[0x0842], [real], "misreads aren't remembered")
    }

    func testOtherToolCodeKeepsItsOwnSerials() {
        var state = IntuosV2Decoder.State()
        _ = state.resolveSerial(real, toolCode: 0x0842)
        XCTAssertEqual(state.resolveSerial(0x94D1_7C08, toolCode: 0x084A), 0x94D1_7C08,
                       "the eraser end's tool code has no serials yet")
    }

    func testSerialWithAnExtraBitIsAnotherPen() {
        var state = IntuosV2Decoder.State()
        _ = state.resolveSerial(real, toolCode: 0x0842)
        XCTAssertEqual(state.resolveSerial(0x0010_8000, toolCode: 0x0842), 0x0010_8000)
        XCTAssertEqual(state.seenSerials[0x0842]?.count, 2)
    }

    func testMisreadContainedInTwoPensPassesThrough() {
        var state = IntuosV2Decoder.State()
        _ = state.resolveSerial(real, toolCode: 0x0842)
        _ = state.resolveSerial(0xC650_2C36, toolCode: 0x0842)
        XCTAssertEqual(state.resolveSerial(0x0400_0000, toolCode: 0x0842), 0x0400_0000)
        XCTAssertEqual(state.resolveSerial(0x94D1_7C08, toolCode: 0x0842), real,
                       "a misread only one pen could give still resolves")
    }

    func testRealSerialReplacesEarlierMisreads() {
        var state = IntuosV2Decoder.State()
        XCTAssertEqual(state.resolveSerial(0x94D1_7C08, toolCode: 0x0842), 0x94D1_7C08,
                       "nothing to resolve against yet")
        XCTAssertEqual(state.resolveSerial(real, toolCode: 0x0842), real)
        XCTAssertEqual(state.seenSerials[0x0842], [real])
        XCTAssertEqual(state.resolveSerial(0x94D1_7C08, toolCode: 0x0842), real)
    }

    func testZeroSerialAndToolCodePassThrough() {
        var state = IntuosV2Decoder.State()
        _ = state.resolveSerial(real, toolCode: 0x0842)
        XCTAssertEqual(state.resolveSerial(0, toolCode: 0x0842), 0)
        XCTAssertEqual(state.resolveSerial(0x0010_0000, toolCode: 0), 0x0010_0000)
    }

    // MARK: - USB path

    func testEntryMisreadEntersAsThePen() {
        var state = IntuosV2Decoder.State()
        XCTAssertEqual(enters(decode(usb(serial: real), state: &state)).map(\.serial), [real])
        _ = decode(exitFrame, state: &state)
        // Back in range, the entry frame misread, then the real serial.
        XCTAssertEqual(enters(decode(usb(serial: 0x94D1_7C08), state: &state)).map(\.serial), [real])
        XCTAssertTrue(enters(decode(usb(serial: real), state: &state)).isEmpty, "no second enter")
    }

    func testWholeSessionMisreadEntersOnceAsThePen() {
        var state = IntuosV2Decoder.State()
        _ = decode(usb(serial: real), state: &state)
        _ = decode(exitFrame, state: &state)
        var all: [ToolIdentity] = []
        for _ in 0..<5 { all += enters(decode(usb(serial: 0x0010_0000), state: &state)) }
        XCTAssertEqual(all.map(\.serial), [real])
    }

    func testMidStrokeMisreadIsNoToolChange() {
        var state = IntuosV2Decoder.State()
        _ = decode(usb(serial: real, status: 0x61), state: &state)
        XCTAssertTrue(enters(decode(usb(serial: 0xB411_7C08, status: 0x61), state: &state)).isEmpty)
        XCTAssertTrue(enters(decode(usb(serial: real, status: 0x61), state: &state)).isEmpty)
        XCTAssertEqual(state.lastSerial, real)
    }

    func testPenSwapStillAnnouncesEachPen() {
        var state = IntuosV2Decoder.State()
        let other: UInt32 = 0xC650_2C36
        XCTAssertEqual(enters(decode(usb(serial: real), state: &state)).map(\.serial), [real])
        XCTAssertEqual(enters(decode(usb(serial: other), state: &state)).map(\.serial), [other])
        XCTAssertEqual(enters(decode(usb(serial: real), state: &state)).map(\.serial), [real])
    }

    func testPackingGripPenKeepsItsProofThroughAMisread() {
        let gripPen: UInt32 = 0x3491_7802
        var state = IntuosV2Decoder.State()
        _ = decode(usb(serial: gripPen, toolCode: 0x0802), state: &state)
        state.packingGripPens.insert(gripPen)
        // Lower button held while hovering, from a misread serial.
        var bytes = usb(serial: 0x3490_7802, toolCode: 0x0802, status: 0x61)
        bytes[8] = 0x00; bytes[9] = 0x08  // exactly 2048
        let pen = decode(bytes, state: &state).compactMap { r -> TabletPoint? in
            if case .pen(let p) = r { return p } else { return nil }
        }.first
        XCTAssertEqual(pen?.penButton1, true, "the proven pen's button reads as a button")
        XCTAssertEqual(pen?.pressure, 0)
    }

    // MARK: - Bluetooth path

    func testBluetoothMisreadIsNoToolChange() {
        var state = IntuosV2Decoder.State()
        XCTAssertEqual(enters(decode(bt(serial: real), state: &state)).map(\.serial), [real])
        for misread in misreads {
            XCTAssertTrue(enters(decode(bt(serial: misread), state: &state)).isEmpty,
                          String(format: "0x%08X", misread))
        }
        XCTAssertEqual(state.lastSerial, real)
    }

    // MARK: - Tool code

    /// A Grip Pen frame from a PTH-860 over USB with its tool code read as
    /// 0x0800, both copies; the serial is the capture's stand-in.
    private let capturedMisread: [UInt8] = [
        0x10, 0x60, 0x46, 0x56, 0x00, 0x35, 0x65, 0x00, 0x00, 0x00, 0xEC, 0xFB, 0xB2, 0xFE,
        0x00, 0x00, 0x00, 0xDA, 0x37, 0xB3, 0x46, 0x00, 0x08, 0x10, 0x00, 0x00, 0x08,
    ]
    private let gripSerial: UInt32 = 0x46B3_37DA

    /// The same frame as the pen normally sends it.
    private var capturedNormal: [UInt8] {
        var bytes = capturedMisread
        bytes[21] = 0x02; bytes[25] = 0x02
        return bytes
    }

    func testCapturedToolCodeMisreadEntersAsGripPen() {
        var state = IntuosV2Decoder.State()
        XCTAssertEqual(enters(decode(capturedNormal, state: &state)).map(\.toolCode), [0x0802])
        _ = decode(exitFrame, state: &state)
        for entry in 1...3 {
            let tools = enters(decode(capturedMisread, state: &state))
            XCTAssertEqual(tools.map(\.toolCode), [0x0802], "entry \(entry)")
            XCTAssertEqual(tools.map(\.serial), [gripSerial], "entry \(entry)")
            XCTAssertTrue(enters(decode(capturedMisread, state: &state)).isEmpty)
            XCTAssertEqual(state.currentToolCode, 0x0802)
            _ = decode(exitFrame, state: &state)
        }
    }

    func testPackingGripPenButtonsSurviveToolCodeMisread() {
        var state = IntuosV2Decoder.State()
        _ = decode(capturedNormal, state: &state)
        state.packingGripPens.insert(gripSerial)
        var bytes = capturedMisread
        bytes[1] = 0x61; bytes[8] = 0x00; bytes[9] = 0x08  // lower button: exactly 2048, tip bit
        let pen = decode(bytes, state: &state).compactMap { r -> TabletPoint? in
            if case .pen(let p) = r { return p } else { return nil }
        }.first
        XCTAssertEqual(pen?.penButton1, true)
        XCTAssertEqual(pen?.pressure, 0)

        bytes[8] = 0xEA; bytes[9] = 0x04  // 1258, the session's peak: scaled like the pen's own
        let pressed = decode(bytes, state: &state).compactMap { r -> TabletPoint? in
            if case .pen(let p) = r { return p } else { return nil }
        }.first
        XCTAssertEqual(pressed?.pressure, 1258 * 8191 / 0x07FF)
    }

    func testTipAndEraserCodesStayApart() {
        var state = IntuosV2Decoder.State()
        XCTAssertEqual(state.resolveToolCode(0x0842, serial: real), 0x0842)
        XCTAssertEqual(state.resolveToolCode(0x084A, serial: real), 0x084A, "eraser isn't a tip misread")
        XCTAssertEqual(state.resolveToolCode(0x0842, serial: real), 0x0842, "tip isn't an eraser misread")
        XCTAssertEqual(state.resolveToolCode(0x0840, serial: real), 0x0842)
        XCTAssertEqual(state.resolveToolCode(0x0848, serial: real), 0x084A, "eraser end misread")
    }

    func testToolCodeNeedsTheSameSerial() {
        var state = IntuosV2Decoder.State()
        _ = state.resolveIdentity(serial: gripSerial, toolCode: 0x0802)
        XCTAssertEqual(state.resolveIdentity(serial: real, toolCode: 0x0800).toolCode, 0x0800)
    }

    func testRealToolCodeReplacesEarlierMisread() {
        var state = IntuosV2Decoder.State()
        XCTAssertEqual(state.resolveToolCode(0x0800, serial: gripSerial), 0x0800, "nothing to resolve against yet")
        XCTAssertEqual(state.resolveToolCode(0x0802, serial: gripSerial), 0x0802)
        XCTAssertEqual(state.seenToolCodes[gripSerial], [0x0802])
        XCTAssertEqual(state.resolveToolCode(0x0800, serial: gripSerial), 0x0802)
    }

    func testAmbiguousToolCodePassesThrough() {
        var state = IntuosV2Decoder.State()
        _ = state.resolveToolCode(0x0802, serial: gripSerial)
        _ = state.resolveToolCode(0x0804, serial: gripSerial)
        XCTAssertEqual(state.resolveToolCode(0x0800, serial: gripSerial), 0x0800)
    }

    func testBluetoothToolCodeMisreadIsNoToolChange() {
        var state = IntuosV2Decoder.State()
        XCTAssertEqual(enters(decode(bt(serial: gripSerial, toolCode: 0x0802), state: &state)).map(\.toolCode), [0x0802])
        XCTAssertTrue(enters(decode(bt(serial: gripSerial, toolCode: 0x0800), state: &state)).isEmpty)
        XCTAssertEqual(state.currentToolCode, 0x0802)
    }
}
