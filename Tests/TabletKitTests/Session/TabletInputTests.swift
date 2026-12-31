// TabletKit — HID decoder layer for drawing tablets
// SPDX-FileCopyrightText: 2026 TabletKit contributors
// SPDX-License-Identifier: MPL-2.0
//
// TabletInput's effects and gates on paths the report traces don't reach:
// the idle-report resend, a wireless receiver's pairing and link gate, the
// Xencelabs Pen Display, and a PTK-870's missed Bluetooth announcement.
import Foundation
import XCTest
@testable import TabletKit

final class TabletInputTests: XCTestCase {

    private func feed(_ input: inout TabletInput, _ bytes: [UInt8], seconds: Double = 0) -> TabletInput.Output {
        HIDReport.withReport(bytes) { input.handle($0, at: UInt64(seconds * 1_000_000_000) + 1) }
    }

    func testUnidentifiedPenAsksForScanRestartOverUSBOnly() throws {
        let spec = try XCTUnwrap(WacomDeviceRegistry.spec(for: 0x0375))  // CTL-6100
        XCTAssertEqual(spec.quirks.usbPenScanSwitch, 0x0D)
        for isBluetooth in [false, true] {
            var input = TabletInput(spec: spec, isBluetooth: isBluetooth, isWireless: false)
            var effects: [TabletInput.Effect] = []
            _ = feed(&input, ReportWatcherTests.identified)
            for t in stride(from: 0.01, through: 8, by: 0.0075) {
                effects += feed(&input, ReportWatcherTests.senseOnly, seconds: t).effects
            }
            XCTAssertEqual(effects, isBluetooth ? [] : [.restartPenScan, .restartPenScan, .restartTablet])
        }
    }

    func testStuckIdleReportAsksForInitOverUSBOnly() throws {
        let spec = try XCTUnwrap(WacomDeviceRegistry.spec(for: 0x03F9))  // PTK-870
        let rule = try XCTUnwrap(spec.quirks.usbIdleReport)
        var usb = TabletInput(spec: spec, isBluetooth: false, isWireless: false)
        var effects: [TabletInput.Effect] = []
        for t in stride(from: 0.0, through: rule.timeout + 1, by: 1) {
            effects += feed(&usb, [rule.reportID, 0, 0, 0], seconds: t).effects
        }
        XCTAssertEqual(effects, [.resendInit(.stuckOnIdleReport(reportID: rule.reportID))])

        var bluetooth = TabletInput(spec: spec, isBluetooth: true, isWireless: false)
        for t in stride(from: 0.0, through: rule.timeout + 1, by: 1) {
            XCTAssertTrue(feed(&bluetooth, [rule.reportID, 0, 0, 0], seconds: t).effects.isEmpty)
        }
    }

    /// Over Bluetooth a PTK-870's announcement usually lands 3 to 8 reports
    /// after the pen enters, and sometimes never. Until it does, no pen is
    /// made up and no init is resent, however long the pen sat idle.
    func testMissedBluetoothAnnouncementAddsNoPen() throws {
        let spec = try XCTUnwrap(WacomDeviceRegistry.spec(for: 0x03F9))  // PTK-870
        var input = TabletInput(spec: spec, isBluetooth: true, isWireless: false)
        let inRange: [UInt8] = [0x1A, 0x02, 0x00, 0x80, 0x28, 0x7A, 0xE0, 0xBB, 0x02] + [UInt8](repeating: 0, count: 11)
        let outOfRange: [UInt8] = [0x1A, 0x02, 0x00, 0x00] + [UInt8](repeating: 0, count: 16)
        let announcement: [UInt8] = [0x1A, 0x21, 0x84, 0xC0, 0x01, 0x02, 0x03, 0x04, 0x42, 0x08, 0x10] + [UInt8](repeating: 0, count: 9)
        func tools(_ outputs: [TabletInput.Output]) -> [ToolIdentity] {
            outputs.flatMap(\.events).compactMap {
                if case .tool(let tool) = $0, tool.phase == .enter { return tool.identity } else { return nil }
            }
        }

        var outputs = (0..<12).map { feed(&input, inRange, seconds: 0.005 * Double($0)) }
        XCTAssertEqual(tools(outputs), [])
        XCTAssertTrue(outputs.allSatisfy { $0.effects.isEmpty })

        outputs = [feed(&input, announcement, seconds: 0.1)]
        XCTAssertEqual(tools(outputs).map(\.toolCode), [0x0842])
        XCTAssertEqual(tools(outputs).map(\.serial), [0x0403_0201])

        // Picked up again after a long idle, announcement missed.
        _ = feed(&input, outOfRange, seconds: 1)
        outputs = (0..<12).map { feed(&input, inRange, seconds: 20 + 0.005 * Double($0)) }
        XCTAssertEqual(tools(outputs), [])
        XCTAssertTrue(outputs.allSatisfy { $0.effects.isEmpty })
    }

    /// Over Bluetooth the announcement names the tip's code for either end,
    /// and only close frames carry the eraser bits. The eraser end is named
    /// with its own code and the pen's serial, whichever arrives first, and
    /// high hover keeps it.
    func testBluetoothEraserEndIsNamed() throws {
        let spec = try XCTUnwrap(WacomDeviceRegistry.spec(for: 0x03F9))  // PTK-870
        func frame(_ status: UInt8) -> [UInt8] {
            [0x1A, 0x02, 0x00, status, 0x28, 0x7A, 0xE0, 0xBB, 0x02] + [UInt8](repeating: 0, count: 11)
        }
        let far = frame(0x80), closeTip = frame(0xC0), closeEraser = frame(0xE0), out = frame(0x00)
        let announcement: [UInt8] = [0x1A, 0x21, 0x84, 0xC0, 0x01, 0x02, 0x03, 0x04, 0x42, 0x08, 0x10] + [UInt8](repeating: 0, count: 9)
        func run(_ reports: [[UInt8]]) -> [String] {
            var input = TabletInput(spec: spec, isBluetooth: true, isWireless: false)
            return reports.enumerated().flatMap { i, r in
                feed(&input, r, seconds: 0.005 * Double(i)).events.compactMap { event -> String? in
                    switch event {
                    case .tool(let t) where t.phase == .enter:
                        return String(format: "enter %04X %@", t.identity.toolCode, t.identity.isEraser ? "eraser" : "tip")
                    case .pen(let p) where p.inProximity:
                        return p.eraser ? "pen eraser" : "pen tip"
                    default: return nil
                    }
                }
            }
        }
        // Eraser bit after the announcement: the eraser is named before its point.
        XCTAssertEqual(
            run([far, announcement, closeEraser, far, out, far, announcement, closeTip]),
            ["pen tip", "enter 0842 tip", "enter 084A eraser", "pen eraser", "pen eraser",
             "pen tip", "enter 0842 tip", "pen tip"])
        // Eraser bit first: the announcement names the eraser directly.
        XCTAssertEqual(
            run([far, closeEraser, announcement, closeEraser]),
            ["pen tip", "pen eraser", "enter 084A eraser", "pen eraser"])
    }

    /// A receiver holds the pen back until its link is up, names its tablet
    /// once, and asks for init when the link comes up.
    func testReceiverGatesUntilLinkUpAndNamesItsTablet() throws {
        let dongle = try XCTUnwrap(WacomDeviceRegistry.spec(for: 0x0084))
        var input = TabletInput(spec: dongle, isBluetooth: false, isWireless: true)
        let toolChange: [UInt8] = [0x02, 0xC2, 130, 41, 152, 0, 94, 88, 0, 168]

        let before = feed(&input, toolChange)
        XCTAssertFalse(before.events.contains { if case .tool = $0 { true } else { false } },
                       "no pen events before the link is up")

        // Status report: link up, paired with a PTH-850 (0x0028).
        let status: [UInt8] = [0x80, 0x01, 0, 0, 0, 0, 0x00, 0x28]
        let up = feed(&input, status)
        XCTAssertEqual(up.effects, [.pairedTablet(productID: 0x0028), .resendInit(.wirelessLinkUp)])
        XCTAssertEqual(input.pairedProductID, 0x0028)
        XCTAssertEqual(input.digitizer.maxX, WacomDeviceRegistry.spec(for: 0x0028)?.maxX)
        XCTAssertTrue(feed(&input, status).effects.isEmpty, "a repeated status changes nothing")

        let after = feed(&input, toolChange)
        XCTAssertTrue(after.events.contains { if case .tool(let t) = $0 { t.phase == .enter } else { false } })

        // Pressing when the link drops.
        _ = feed(&input, [0x02, 0xE0, 0x10, 0x00, 0x10, 0x00, 216, 241, 0, 0])
        XCTAssertTrue(input.penInRange)
        let lost = feed(&input, [0x80, 0x00, 0, 0, 0, 0, 0, 0])
        XCTAssertTrue(lost.effects.isEmpty)
        XCTAssertTrue(lost.events.contains { if case .tool(let t) = $0 { t.phase == .leave } else { false } },
                      "a dropped link releases the pen in range")
        XCTAssertTrue(lost.events.contains { if case .pen(let p) = $0 { !p.inProximity && p.pressure == 0 } else { false } })
        let gated = feed(&input, toolChange)
        XCTAssertFalse(gated.events.contains { if case .tool = $0 { true } else { false } }, "gated again once the link drops")
    }

    /// A key or ring held when the link drops comes up once: the receiver
    /// stays plugged in, and the tablet can't say it.
    func testLostLinkReleasesHeldControls() throws {
        func pads(_ output: TabletInput.Output) -> [PadState] {
            output.events.compactMap { if case .pad(let p) = $0 { p } else { nil } }
        }
        let lost: [UInt8] = [0x80, 0, 0, 0, 0, 0, 0, 0]
        var kit = TabletInput(
            spec: try XCTUnwrap(WacomDeviceRegistry.spec(for: 0x0084)), isBluetooth: false, isWireless: true)
        _ = feed(&kit, [0x80, 0x01, 0, 0, 0, 0, 0x00, 0x28])
        XCTAssertEqual(pads(feed(&kit, lost)), [], "nothing held, nothing to release")
        _ = feed(&kit, [0x80, 0x01, 0, 0, 0, 0, 0x00, 0x28])
        let held = try XCTUnwrap(pads(feed(&kit, [0x03, 0x80, 0x94, 0, 0x01, 0x01, 0, 0, 0, 0])).last)
        XCTAssertTrue(held.buttons.contains(true) && held.rings.contains { $0.position != nil })
        let released = pads(feed(&kit, lost))
        XCTAssertEqual(released.count, 1)
        XCTAssertEqual(released.first?.buttons, held.buttons.map { _ in false })
        XCTAssertEqual(released.first?.rings, held.rings.map { _ in RingState(position: nil, buttonDown: false) })
        XCTAssertEqual(pads(feed(&kit, lost)), [], "a repeated status releases nothing more")

        // Quick Keys through its receiver.
        let receiver = TabletSpec(
            productID: 0x5203, name: "Quick Keys receiver", format: .xencelabs, maxX: 0, maxY: 0, maxPressure: 0,
            buttonCount: 9, hasTouchRing: false, hasEraser: false, isPenDisplay: false, seizeUSB: false)
        var keys = TabletInput(spec: receiver, isBluetooth: false, isWireless: false)
        var press = [UInt8](repeating: 0, count: 32)
        press[0] = 0x02; press[1] = 0xF0; press[2] = 0x01
        press.replaceSubrange(12..<18, with: [0x11, 0x22, 0x33, 0x44, 0x55, 0x66])
        var offline = [UInt8](repeating: 0, count: 32)
        offline[0] = 0x02; offline[1] = 0xF8; offline[2] = 0x01; offline[3] = 1
        offline.replaceSubrange(10..<16, with: [0x11, 0x22, 0x33, 0x44, 0x55, 0x66])
        XCTAssertEqual(pads(feed(&keys, press)).last?.buttons.first, true)
        XCTAssertEqual(pads(feed(&keys, offline)).map { $0.buttons.contains(true) }, [false])
    }

    /// A receiver relays each tablet's own reports, so a 2013 Intuos reads
    /// the same as over its cable, and an Intuos5 paired next reads as itself.
    /// The reports are made up; no recording has one of these on a receiver.
    func testReceiverReadsItsTabletsOwnPenLayout() throws {
        func pens(_ events: [TabletEvent]) -> [TabletPoint] {
            events.compactMap { if case .pen(let p) = $0 { p } else { nil } }
        }
        func status(_ link: UInt8, _ productID: Int) -> [UInt8] {
            [0x80, link, 0, 0, 0, 0x1F, UInt8(productID >> 8), UInt8(productID & 0xFF)]
        }
        let touching: [UInt8] = [0x02, 0xE3, 0x30, 0x2A, 0x5E, 0x1A, 0xF4, 0x01, 0x10, 0]
        for productID in [0x00DE, 0x0302, 0x0303, 0x030E, 0x0323] {
            let spec = try XCTUnwrap(WacomDeviceRegistry.spec(for: productID))
            var cable = TabletInput(spec: spec, isBluetooth: false, isWireless: false)
            var kit = TabletInput(
                spec: try XCTUnwrap(WacomDeviceRegistry.spec(for: 0x0084)), isBluetooth: false, isWireless: true)
            XCTAssertEqual(feed(&kit, status(1, productID)).effects,
                           [.pairedTablet(productID: productID), .resendInit(.wirelessLinkUp)], spec.name)
            let expected = try XCTUnwrap(pens(feed(&cable, touching).events).last)
            let point = try XCTUnwrap(pens(feed(&kit, touching).events).last, spec.name)
            XCTAssertEqual([point.x, point.y, point.pressure], [10800, 6750, 500], spec.name)
            XCTAssertEqual(point.maxX, expected.maxX)
            XCTAssertTrue(point.penButton1)

            let lost = pens(feed(&kit, status(0, productID)).events)
            XCTAssertEqual(lost.map(\.inProximity), [false], "a dropped link releases the pen")
            XCTAssertTrue(pens(feed(&kit, touching).events).isEmpty, "and holds it back until the next one")

            _ = feed(&kit, status(1, 0x0028))
            let intuos5 = try XCTUnwrap(pens(feed(&kit, [0x02, 0xE0, 0x10, 0x00, 0x10, 0x00, 216, 241, 0, 0]).events).last)
            XCTAssertEqual([intuos5.x, intuos5.y], [0x2000, 0x2000])
        }
    }

    /// The receiver's battery reading starts on the report after the one
    /// that names the tablet.
    func testReceiverReportsItsTabletsBattery() throws {
        let dongle = try XCTUnwrap(WacomDeviceRegistry.spec(for: 0x0084))
        var input = TabletInput(spec: dongle, isBluetooth: false, isWireless: true)
        func battery(_ power: UInt8) -> [DeviceEvent.Battery] {
            feed(&input, [0x80, 0x01, 0x5A, 0x7E, 0x31, power, 0x00, 0x28]).events.compactMap {
                if case .device(let d) = $0 { d.battery } else { nil }
            }
        }
        XCTAssertEqual(battery(0x16), [], "the naming report carries no reading")
        let held = (0..<DongleBatteryWatcher.holdReports).flatMap { _ in battery(0x16).map(\.percent) }
        XCTAssertEqual(held, [70])
        XCTAssertEqual(battery(0x9E).map(\.charging), [true])
    }

    func testXencelabsDecodesOnlyItsVendorTunnel() throws {
        let profile = try XCTUnwrap(VendorDeviceRegistry.drivableProfile(forVendorID: 0x28BD, productID: 0x520D))
        let spec = TabletSpec(
            productID: 0x520D, name: profile.productName, format: .xencelabs,
            maxX: profile.maxX ?? 0, maxY: profile.maxY ?? 0, maxPressure: 8191,
            buttonCount: 0, hasTouchRing: false, hasEraser: true, isPenDisplay: true, seizeUSB: false)
        let input = TabletInput(spec: spec, isBluetooth: false, isWireless: false)
        XCTAssertTrue(input.accepts(usagePage: 0xFF0A))
        XCTAssertFalse(input.accepts(usagePage: 0x0D))
        XCTAssertFalse(input.accepts(usagePage: 0x01))

        let wacom = TabletInput(
            spec: try XCTUnwrap(WacomDeviceRegistry.spec(for: 0x0358)), isBluetooth: false, isWireless: false)
        XCTAssertTrue(wacom.accepts(usagePage: 0x0D), "other formats decode every interface")
    }

    /// The Pen Display's bezel buttons arrive as aux keys 0–2 and also fill
    /// the bezel slots, 16–18.
    func testPenDisplayBezelButtonsFillTheBezelSlots() throws {
        let spec = TabletSpec(
            productID: 0x520D, name: "Xencelabs Pen Display 24", format: .xencelabs,
            maxX: 52_960, maxY: 29_790, maxPressure: 8191,
            buttonCount: 0, hasTouchRing: false, hasEraser: true, isPenDisplay: true, seizeUSB: false)
        var input = TabletInput(spec: spec, isBluetooth: false, isWireless: false)
        var frame = [UInt8](repeating: 0, count: 32)
        frame[0] = 0x02
        frame[1] = 0xF0
        frame[2] = 0x02  // key 2
        let pads = feed(&input, frame).events.compactMap { if case .pad(let p) = $0 { p } else { nil } }
        let pad = try XCTUnwrap(pads.first)
        XCTAssertGreaterThanOrEqual(pad.buttons.count, 19)
        XCTAssertEqual(Array(pad.buttons[16..<19]), [false, true, false])
    }

    /// The 24HD Touch's sensor also declares a standard touch report on
    /// 0x02, the pen's report ID. Registering the sensor must leave the
    /// pen's reports to the pen decoder.
    func testTouchSensorLeavesThePenReportToThePen() throws {
        let spec = try XCTUnwrap(WacomDeviceRegistry.spec(for: 0x00F8))  // DTH-2400
        var input = TabletInput(spec: spec, isBluetooth: false, isWireless: false)
        input.register(Sensor(productID: 0x00F6, descriptor: Self.dth2400SensorDescriptor))
        let toolIn: [UInt8] = [0x02, 0xC2, 0x80, 0x2A, 0xB0, 0x77, 0x31, 0x21, 0x60, 0x00]
        let hover: [UInt8] = [0x02, 0xE0, 0x55, 0xF0, 0x33, 0x44, 0x00, 0x00, 0xF0, 0x60]
        _ = feed(&input, toolIn)
        let events = feed(&input, hover).events
        XCTAssertTrue(events.contains { if case .pen = $0 { true } else { false } })
        XCTAssertTrue(input.penInRange)
    }

    /// The Wacom One 14 Touch's pen and its sensor's one-finger report share
    /// ID 0x1F. Each must reach its own decoder once both have connected.
    func testOne14PenAndFingerShareAReportID() throws {
        for productID in [0x0423, 0x0428] {
            let spec = try XCTUnwrap(WacomDeviceRegistry.spec(for: productID))
            var input = TabletInput(spec: spec, isBluetooth: false, isWireless: false)
            // Touch screen, report 0x1F, one finger: tip, ID, X to 12372, Y to 6960.
            input.register(Sensor(
                productID: productID,
                descriptor: "050d0904a101851f0922a10209421500250175019501810295078103095126ff0075"
                    + "08950181020501093026543075108102093126301b8102c0750895018103c0"))

            var pen = [UInt8](repeating: 0, count: 18)
            pen.replaceSubrange(0..<9, with: [0x1F, 0x01, 0xC1, 0x10, 0x20, 0x30, 0x10, 0xFF, 0x03])
            let point = try XCTUnwrap(feed(&input, pen).events.compactMap { if case .pen(let p) = $0 { p } else { nil } }.first)
            XCTAssertEqual(point.x, 0x2010)
            XCTAssertEqual(point.y, 0x1030)
            XCTAssertTrue(input.penInRange)

            let finger: [UInt8] = [0x1F, 0x01, 0x00, 0x40, 0x20, 0x50, 0x10, 0x00]
            let events = feed(&input, finger).events
            let touch = try XCTUnwrap(events.compactMap { if case .touch(let t) = $0 { t } else { nil } }.first)
            XCTAssertEqual(touch.contacts.map(\.x), [0x2040])
            XCTAssertEqual(touch.contacts.map(\.y), [0x1050])
            XCTAssertEqual(events.count, 1)
        }
    }

    /// Bamboo touch arrives in a vendor layout on the pen's report ID, but
    /// the touch interface's descriptor names the finger range. The 6x8
    /// models take theirs from it, since no source lists one.
    func testBambooTouchTakesItsRangeFromTheDescriptor() throws {
        let spec = try XCTUnwrap(WacomDeviceRegistry.spec(for: 0x00D3))  // CTH-661
        XCTAssertTrue(spec.hasFingerTouch)
        XCTAssertEqual(spec.touchMaxX, 0)
        var input = TabletInput(spec: spec, isBluetooth: false, isWireless: false)
        // Vendor collection, report 0x02, finger collection: X to 1792, Y to 1120.
        input.register(Sensor(
            productID: 0x00D3,
            descriptor: "0600ff0901a1018502050d0922a1000501093015002600077510950181020931266004" + "8102c0c0"))
        let range = try XCTUnwrap(DescribedTouchRanges.range(forProductID: 0x00D3))
        XCTAssertEqual(range.x, 1792)
        XCTAssertEqual(range.y, 1120)
        XCTAssertFalse(range.exact)

        var frame = [UInt8](repeating: 0, count: 20)
        frame[0] = 0x02
        frame[3] = 0x87; frame[4] = 0x00  // finger 0 down, X 1792
        frame[5] = 0x04; frame[6] = 0x60  // Y 1120
        let touches = feed(&input, frame).events.compactMap { if case .touch(let t) = $0 { t } else { nil } }
        let contact = try XCTUnwrap(touches.first?.contacts.first)
        XCTAssertEqual(contact.x, 1792)
        XCTAssertEqual(contact.y, 1120)
    }

    private final class Sensor: HIDInterface {
        let productID: Int
        let reportDescriptor: [UInt8]
        init(productID: Int, descriptor hex: String) {
            self.productID = productID
            reportDescriptor = stride(from: 0, to: hex.count, by: 2).map {
                let start = hex.index(hex.startIndex, offsetBy: $0)
                return UInt8(hex[start..<hex.index(start, offsetBy: 2)], radix: 16)!
            }
        }
        var vendorID: Int { 0x056A }
        var usagePage: Int { 0x0D }
        var usage: Int { 0x04 }
        var maxOutputReportSize: Int { 0 }
        func setReport(_ kind: HIDReportKind, bytes: [UInt8]) -> IOReturn { kIOReturnUnsupported }
        func getReport(_ kind: HIDReportKind, id: UInt8, length: Int) -> (IOReturn, [UInt8]) { (kIOReturnUnsupported, []) }
        func readString(index: UInt8) -> [UInt8]? { nil }
    }

    /// The Cintiq 24HD Touch sensor's own descriptor, from
    /// linuxwacom/wacom-hid-descriptors; see THIRD-PARTY-NOTICES.md.
    private static let dth2400SensorDescriptor =
        "050d0904a10185010922a10209421500250175019501810209328102950681037508095195018102050175109502550e" +
        "651109302640143500464014810246a80c093126a80c8102050d95010948810209498102c0050d0922a1020942150025" +
        "0175019501810209328102950681037508095195018102050175109502550e651109302640143500464014810246a80c" +
        "093126a80c8102050d95010948810209498102c0050d0922a10209421500250175019501810209328102950681037508" +
        "095195018102050175109502550e651109302640143500464014810246a80c093126a80c8102050d9501094881020949" +
        "8102c0050d0922a10209421500250175019501810209328102950681037508095195018102050175109502550e651109" +
        "302640143500464014810246a80c093126a80c8102050d95010948810209498102c0050d27ffffff0f75209501095681" +
        "02095426ff00950175088102851009559502250ab10285110600ff09c5960001b102c0050d090ea10185120923a10209" +
        "5209531500250a75089502b102c0c0050d0904a10185020922a102094215002501750195018102093281029506810375" +
        "08095195018102050175109502550e651109302640143500464014810246a80c093126a80c8102050d95010948810209" +
        "498102c0050d27ffffff0f7520950109568102c005010902a10185030901a10005091901290215002501950275018102" +
        "950175068103050175109501550e651109302640143500464014810246a80c093126a80c8102c0c0"
}
