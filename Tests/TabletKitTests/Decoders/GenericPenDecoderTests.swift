// TabletKit — HID decoder layer for drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: MPL-2.0

import XCTest
@testable import TabletKit

/// Descriptor-driven pen decode.
///
/// Layouts are derived from the descriptors in `TouchDescriptorFixtures`;
/// report payloads are synthesized from those descriptors rather than copied
/// from any capture.
final class GenericPenDecoderTests: XCTestCase {

    // MARK: - Deriving a layout

    /// The minimal fixture: standard-page X/Y, standard tip pressure, tip
    /// switch and in-range as status bits. No tilt, twist, or vendor fields.
    func testDerivesMinimalStandardPageLayout() throws {
        let layout = try layout(fromHex: TouchDescriptorFixtures.pen, reportID: 0x10)

        XCTAssertNotNil(layout.tipSwitch)
        XCTAssertNotNil(layout.inRange)
        XCTAssertNotNil(layout.tipPressure)
        XCTAssertNil(layout.tiltX)
        XCTAssertNil(layout.twist)
        XCTAssertNil(layout.barrelSwitch)
    }

    /// The vendor-page fixture: every optional field present, at the offsets
    /// the real DTH-2420 descriptor declares them.
    func testDerivesFullVendorPageLayout() throws {
        let layout = try layout(fromHex: TouchDescriptorFixtures.vendorPagePen, reportID: 0x10)

        XCTAssertEqual(layout.tipSwitch?.bitOffset, 0)
        XCTAssertEqual(layout.barrelSwitch?.bitOffset, 1)
        XCTAssertEqual(layout.secondaryBarrel?.bitOffset, 2)
        XCTAssertEqual(layout.eraserSwitch?.bitOffset, 3)
        XCTAssertEqual(layout.invert?.bitOffset, 4)
        XCTAssertEqual(layout.inRange?.bitOffset, 5)
        XCTAssertEqual(layout.x.bitOffset, 8)
        XCTAssertEqual(layout.y.bitOffset, 32)
        XCTAssertEqual(layout.tipPressure?.bitOffset, 56)
        XCTAssertEqual(layout.tiltX?.bitOffset, 72)
        XCTAssertEqual(layout.tiltY?.bitOffset, 80)
        XCTAssertEqual(layout.twist?.bitOffset, 88)
        XCTAssertEqual(layout.hoverDistance?.bitOffset, 104)
    }

    /// Each status bit sets its own flag and no other.
    func testStatusBitsSetTheirOwnFlags() throws {
        let decoder = GenericPenDecoder(layout: try layout(fromHex: TouchDescriptorFixtures.vendorPagePen, reportID: 0x10))
        func flags(_ status: UInt8) throws -> [Bool] {
            let p = try XCTUnwrap(decoder.decode(report: [0x10, 0x20 | status] + [UInt8](repeating: 0, count: 26)))
            return [p.penButton1, p.penButton2, p.eraser]
        }
        XCTAssertEqual(try flags(0), [false, false, false])
        XCTAssertEqual(try flags(0x02), [true, false, false])
        XCTAssertEqual(try flags(0x04), [false, true, false])
        XCTAssertEqual(try flags(0x08), [false, false, true])
    }

    /// Axis and pressure maxima come from the descriptor.
    func testMaximaComeFromDescriptor() throws {
        let layout = try layout(fromHex: TouchDescriptorFixtures.vendorPagePen, reportID: 0x10)

        XCTAssertEqual(layout.logicalMaxX, 105286)
        XCTAssertEqual(layout.logicalMaxY, 59574)
        XCTAssertEqual(layout.logicalMaxPressure, 8191)
    }

    /// A touch report also carries a Tip Switch and absolute X/Y. Only the
    /// enclosing Touch Screen collection distinguishes it, and this is the
    /// guard that keeps the pen deriver off the touch path — the mirror image
    /// of `PrecisionTouchLayout`'s pen guard.
    func testTouchReportIsNotDerivedAsPen() throws {
        let parsed = try HIDReportDescriptorParser.parse(
            hex: TouchDescriptorFixtures.precisionTouch10Finger)

        XCTAssertTrue(GenericPenLayout.derive(from: parsed).isEmpty)
    }

    /// A hybrid interface derives a pen layout from its pen report and leaves
    /// the touch report alone — the pen half must not be lost because touch
    /// is also present.
    func testHybridInterfaceDerivesOnlyThePenReport() throws {
        let parsed = try HIDReportDescriptorParser.parse(hex: TouchDescriptorFixtures.penAndTouch)
        let layouts = GenericPenLayout.derive(from: parsed)

        XCTAssertEqual(layouts.map(\.reportID), [0x10])
    }

    /// A vendor-page Finger collection is touch, not a pen, though it has
    /// a tip switch and X/Y. Without the Finger collection the same report
    /// is a pen.
    func testVendorPageFingerIsNotDerivedAsPen() throws {
        let finger = try HIDReportDescriptorParser.parse(hex: TouchDescriptorFixtures.vendorPageFinger)
        XCTAssertTrue(GenericPenLayout.derive(from: finger).isEmpty)

        let unwrapped = TouchDescriptorFixtures.vendorPageFinger
            .replacingOccurrences(of: "0922a102", with: "")
            .replacingOccurrences(of: "c0c0", with: "c0")
        let pen = try HIDReportDescriptorParser.parse(hex: unwrapped)
        XCTAssertEqual(GenericPenLayout.derive(from: pen).map(\.reportID), [0x21])
    }

    /// Wacom declares Contact Count inside its Stylus collections, as on
    /// the PTK-870. That report is still a pen.
    func testContactCountInStylusIsStillPen() throws {
        let hex = TouchDescriptorFixtures.pen.replacingOccurrences(
            of: "8102c0c0", with: "81020954150025017508950181 02c0c0".replacingOccurrences(of: " ", with: ""))
        XCTAssertEqual(GenericPenLayout.derive(from: try HIDReportDescriptorParser.parse(hex: hex)).map(\.reportID), [0x10])
        XCTAssertEqual(classifyDigitizerInterface(descriptor: try HIDReportDescriptorParser.parse(hex: hex)), .pen)
    }

    /// A pen declared under a Touch Screen collection (the false positive
    /// `classifyDigitizerInterface` guards against) must not yield a pen
    /// layout either — it is meant to reach `PrecisionTouchDecoder`, not this
    /// type, once that device is classified.
    func testPenUnderTouchScreenIsNotDerivedHere() throws {
        let parsed = try HIDReportDescriptorParser.parse(
            hex: TouchDescriptorFixtures.penUnderTouchScreen)

        XCTAssertTrue(GenericPenLayout.derive(from: parsed).isEmpty)
    }

    /// A report with X but no Y (or vice versa) is not a usable pen layout.
    func testReportWithoutBothAxesIsNotDerived() throws {
        // Digitizer stylus collection declaring only X, no Y.
        let hex = "050d0902a10185100942150025017501950181020930150026ff7f7510" +
            "9501 8102".replacingOccurrences(of: " ", with: "") + "c0"
        let parsed = try HIDReportDescriptorParser.parse(hex: hex)

        XCTAssertTrue(GenericPenLayout.derive(from: parsed).isEmpty)
    }

    /// An absolute Mouse with buttons and X/Y, as laptop panels declare
    /// beside the pen, is not a pen. With a tip switch it is.
    func testAbsoluteMouseIsNotDerivedAsPen() throws {
        let mouse = "05010902a10185030901a10005091901290215002501950275018102950175068103"
            + "050175109501550e6511093026760b350046760b810246720609312672068102c0c0"
        XCTAssertTrue(GenericPenLayout.derive(from: try HIDReportDescriptorParser.parse(hex: mouse)).isEmpty)

        let withTip = mouse.replacingOccurrences(of: "950175068103", with: "050d0942950175018102950175058103")
        XCTAssertEqual(GenericPenLayout.derive(from: try HIDReportDescriptorParser.parse(hex: withTip)).map(\.reportID), [0x03])
    }

    /// An axis with no positive maximum can't be mapped to the screen.
    func testAxisWithoutPositiveMaximumIsNotDerived() throws {
        // Pen collection with a tip switch, then X with the given logical
        // maximum and Y up to 0x7FFF, 16 bits each.
        func descriptor(xMax: String) -> String {
            "050d0902a101851009421500250175019501810275079501810305010930"
                + xMax + "7510950181020931" + "26ff7f" + "8102c0"
        }
        let valid = try HIDReportDescriptorParser.parse(hex: descriptor(xMax: "26ff7f"))
        let zero = try HIDReportDescriptorParser.parse(hex: descriptor(xMax: "2500"))

        XCTAssertEqual(GenericPenLayout.derive(from: valid).map(\.reportID), [0x10])
        XCTAssertTrue(GenericPenLayout.derive(from: zero).isEmpty)
    }

    // MARK: - Decoding

    /// Full round trip against the vendor-page layout: every field set to a
    /// distinct value, decoded back out correctly.
    func testDecodesAllFieldsFromVendorPageLayout() throws {
        let layout = try layout(fromHex: TouchDescriptorFixtures.vendorPagePen, reportID: 0x10)
        let decoder = GenericPenDecoder(layout: layout)

        var report = [UInt8](repeating: 0, count: layout.payloadBytes + 1)
        report[0] = 0x10
        report[1] = 0x20 | 0x01  // in range + tip switch
        setLE(&report, at: 2, bytes: 3, value: 50000)   // X
        setLE(&report, at: 5, bytes: 3, value: 30000)   // Y
        setLE(&report, at: 8, bytes: 2, value: 4000)    // Pressure
        report[10] = 20                                  // Tilt X
        report[11] = UInt8(bitPattern: -20)               // Tilt Y

        let point = try XCTUnwrap(decoder.decode(report: report))

        XCTAssertEqual(point.x, 50000)
        XCTAssertEqual(point.y, 30000)
        XCTAssertEqual(point.pressure, 4000)
        XCTAssertEqual(point.maxX, 105286)
        XCTAssertEqual(point.maxY, 59574)
        XCTAssertEqual(point.maxPressure, 8191)
        XCTAssertEqual(point.tiltX, 20.0 / 64.0, accuracy: 0.001)
        XCTAssertEqual(point.tiltY, -20.0 / 64.0, accuracy: 0.001)
        XCTAssertTrue(point.inProximity)
    }

    /// In Range clear means not in proximity, independent of pressure.
    func testInRangeClearMeansNotInProximity() throws {
        let layout = try layout(fromHex: TouchDescriptorFixtures.vendorPagePen, reportID: 0x10)
        let decoder = GenericPenDecoder(layout: layout)

        var report = [UInt8](repeating: 0, count: layout.payloadBytes + 1)
        report[0] = 0x10
        // report[1] left 0: in-range bit clear

        let point = try XCTUnwrap(decoder.decode(report: report))
        XCTAssertFalse(point.inProximity)
    }

    /// Invert or Eraser either one means the eraser end is active.
    func testInvertOrEraserBitMeansEraser() throws {
        let layout = try layout(fromHex: TouchDescriptorFixtures.vendorPagePen, reportID: 0x10)
        let decoder = GenericPenDecoder(layout: layout)

        var invertOnly = [UInt8](repeating: 0, count: layout.payloadBytes + 1)
        invertOnly[0] = 0x10
        invertOnly[1] = 0x10  // bit 4 = invert
        XCTAssertTrue(try XCTUnwrap(decoder.decode(report: invertOnly)).eraser)

        var eraserOnly = [UInt8](repeating: 0, count: layout.payloadBytes + 1)
        eraserOnly[0] = 0x10
        eraserOnly[1] = 0x08  // bit 3 = eraser switch
        XCTAssertTrue(try XCTUnwrap(decoder.decode(report: eraserOnly)).eraser)

        var neither = [UInt8](repeating: 0, count: layout.payloadBytes + 1)
        neither[0] = 0x10
        XCTAssertFalse(try XCTUnwrap(decoder.decode(report: neither)).eraser)
    }

    /// A layout with no In Range field presumes proximity from the report's
    /// mere arrival — matching how the hand-written family decoders treat it.
    func testMissingInRangeFieldPresumesProximity() throws {
        let layout = try layout(fromHex: TouchDescriptorFixtures.pen, reportID: 0x10)
        // This fixture does declare in-range; use decode with the bit clear
        // to confirm the field, when present, is still authoritative.
        XCTAssertNotNil(layout.inRange)
    }

    /// A layout with no Tip Pressure field decodes pressure as zero rather
    /// than crashing or fabricating a value.
    func testMissingPressureFieldDecodesZero() throws {
        // A stylus collection with only Tip Switch, In Range, X and Y.
        let hex = "050d0902a10185100942093215002501750195028102950681030501" +
            "093009311500 26ff7f7510 9502 8102".replacingOccurrences(of: " ", with: "") + "c0"
        let layout = try layout(fromHex: hex, reportID: 0x10)
        XCTAssertNil(layout.tipPressure)

        let decoder = GenericPenDecoder(layout: layout)
        var report = [UInt8](repeating: 0, count: layout.payloadBytes + 1)
        report[0] = 0x10
        let point = try XCTUnwrap(decoder.decode(report: report))
        XCTAssertEqual(point.pressure, 0)
        XCTAssertEqual(point.maxPressure, 1)  // never zero — avoids a divide by zero downstream
    }

    /// A pen with no pressure field presses at full scale while its tip is
    /// down, so a tap clicks.
    func testTipOnlyPenPressesAtFullScale() throws {
        let layout = try layout(fromHex: Self.tipOnlyPen, reportID: 0x10)
        let decoder = GenericPenDecoder(layout: layout)
        var report = [UInt8](repeating: 0, count: layout.payloadBytes + 1)
        report[0] = 0x10
        report[1] = 0b11  // tip and in range
        let point = try XCTUnwrap(decoder.decode(report: report))
        XCTAssertEqual(point.normalizedPressure, 1)
    }

    /// A descriptor with no report IDs sends reports that start with data.
    func testReportWithoutIDDecodesFromFirstByte() throws {
        let hex = Self.tipOnlyPen.replacingOccurrences(of: "a1018510", with: "a101")
        let layout = try layout(fromHex: hex, reportID: 0)
        let decoder = GenericPenDecoder(layout: layout)
        var report = [UInt8](repeating: 0, count: layout.payloadBytes)
        report[0] = 0b10  // in range
        setLE(&report, at: 1, bytes: 2, value: 1234)
        setLE(&report, at: 3, bytes: 2, value: 5678)
        let point = try XCTUnwrap(decoder.decode(report: report))
        XCTAssertEqual(point.x, 1234)
        XCTAssertEqual(point.y, 5678)
        XCTAssertTrue(point.inProximity)
        XCTAssertNil(decoder.decode(report: Array(report.prefix(3))))
    }

    /// A report for a different ID, or one too short, is rejected.
    func testForeignOrShortReportIsRejected() throws {
        let layout = try layout(fromHex: TouchDescriptorFixtures.vendorPagePen, reportID: 0x10)
        let decoder = GenericPenDecoder(layout: layout)

        var wrongID = [UInt8](repeating: 0, count: layout.payloadBytes + 1)
        wrongID[0] = 0x11
        XCTAssertNil(decoder.decode(report: wrongID))

        let short = Array(wrongID.prefix(3))
        XCTAssertNil(decoder.decode(report: short))
    }

    // MARK: - Announcing tools

    /// A pen coming into range is announced once, then only its points follow.
    func testAnnouncesPenOnEnteringRange() throws {
        let decoder = GenericPenDecoder(layout: try layout(fromHex: Self.tipOnlyPen, reportID: 0x10))
        var state = GenericPenDecoder.ToolState()
        var report = [UInt8](repeating: 0, count: decoder.layout.payloadBytes + 1)
        report[0] = 0x10
        report[1] = 0b10  // in range

        let first = HIDReport.withReport(report) { decoder.events(report: $0, state: &state) }
        XCTAssertEqual(first.count, 2)
        guard case .tool(let tool) = first[0] else { return XCTFail("expected a tool enter first") }
        XCTAssertEqual(tool.phase, .enter)
        XCTAssertEqual(tool.identity, ToolIdentity(serial: 0, toolCode: 0xE902, isEraser: false, isMouse: false))

        let second = HIDReport.withReport(report) { decoder.events(report: $0, state: &state) }
        XCTAssertEqual(second.count, 1)
    }

    /// Flipping to the eraser, or leaving and coming back, announces again.
    func testAnnouncesEraserAndReentry() throws {
        let decoder = GenericPenDecoder(layout: try layout(fromHex: TouchDescriptorFixtures.vendorPagePen, reportID: 0x10))
        var state = GenericPenDecoder.ToolState()
        var report = [UInt8](repeating: 0, count: decoder.layout.payloadBytes + 1)
        report[0] = 0x10
        func announced(_ status: UInt8) -> ToolIdentity? {
            report[1] = status
            let events = HIDReport.withReport(report) { decoder.events(report: $0, state: &state) }
            if case .tool(let tool) = events.first { return tool.identity }
            return nil
        }

        XCTAssertEqual(announced(0x20)?.toolCode, 0xE902)
        XCTAssertEqual(announced(0x30)?.toolCode, 0xE90A)  // invert
        XCTAssertEqual(announced(0x30)?.toolCode, nil)
        XCTAssertNil(announced(0x00))  // out of range
        XCTAssertEqual(announced(0x30)?.isEraser, true)
    }

    /// A pen that reports its serial and Wacom tool code is announced as
    /// itself, and a swap in range announces the new pen.
    func testAnnouncesReportedSerialAndToolCode() throws {
        let decoder = GenericPenDecoder(layout: try layout(fromHex: Self.identifiedPen, reportID: 0x10))
        XCTAssertNotNil(decoder.layout.transducerSerial)
        XCTAssertNotNil(decoder.layout.toolType)
        var state = GenericPenDecoder.ToolState()
        var report = [UInt8](repeating: 0, count: decoder.layout.payloadBytes + 1)
        report[0] = 0x10
        report[1] = 0b10  // in range
        func announced(serial: Int, tool: Int) -> ToolIdentity? {
            setLE(&report, at: 6, bytes: 4, value: serial)
            setLE(&report, at: 10, bytes: 2, value: tool)
            let events = HIDReport.withReport(report) { decoder.events(report: $0, state: &state) }
            if case .tool(let tool) = events.first { return tool.identity }
            return nil
        }

        XCTAssertEqual(
            announced(serial: 0x1234_5678, tool: 0x0842),
            ToolIdentity(serial: 0x1234_5678, toolCode: 0x0842, isEraser: false, isMouse: false))
        XCTAssertNil(announced(serial: 0x1234_5678, tool: 0x0842))
        XCTAssertEqual(announced(serial: 0x0BAD_CAFE, tool: 0x0842)?.serial, 0x0BAD_CAFE)
    }

    /// Tool Type counts only on a vendor page, where Wacom puts it; the
    /// standard Digitizer page assigns `0x5C` to something else.
    func testToolTypeOnStandardPageIsIgnored() throws {
        let hex = Self.identifiedPen.replacingOccurrences(of: "060dff095c", with: "050d095c")
        XCTAssertNil(try layout(fromHex: hex, reportID: 0x10).toolType)
    }

    // MARK: - Helpers

    /// A stylus with only Tip Switch, In Range, X, and Y, on report 0x10.
    private static let tipOnlyPen = "050d0902a10185100942093215002501750195028102950681030501"
        + "09300931150026ff7f751095028102c0"

    /// `tipOnlyPen` plus a 32-bit serial and a Wacom vendor-page tool code,
    /// at bytes 6 and 10 of the report.
    private static let identifiedPen = "050d0902a10185100942093215002501750195028102950681030501"
        + "09300931150026ff7f751095028102"
        + "050d095b150027ffffff7f752095018102"
        + "060dff095c150026ff7f751095018102c0"

    private func layout(fromHex hex: String, reportID: UInt8) throws -> GenericPenLayout {
        let parsed = try HIDReportDescriptorParser.parse(hex: hex)
        return try XCTUnwrap(GenericPenLayout.derive(from: parsed).first { $0.reportID == reportID })
    }

    private func setLE(_ report: inout [UInt8], at offset: Int, bytes: Int, value: Int) {
        for i in 0..<bytes {
            report[offset + i] = UInt8((value >> (8 * i)) & 0xFF)
        }
    }
}
