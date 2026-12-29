// TabletKit — HID decoder layer for drawing tablets
// SPDX-FileCopyrightText: 2026 TabletKit contributors
// SPDX-License-Identifier: MPL-2.0
//
// The connect sequence against replayed interfaces: which interface takes
// init, what's read back, and what's put back on close.
import Foundation
import IOKit
import XCTest
@testable import TabletKit

@MainActor
final class TabletConnectionTests: XCTestCase {

    /// A vendor-page descriptor that declares one feature report.
    private func declaring(feature id: UInt8) -> [UInt8] {
        [0x06, 0x00, 0xFF, 0x09, 0x01, 0xA1, 0x01, 0x85, id, 0x09, 0x02,
         0x15, 0x00, 0x26, 0xFF, 0x00, 0x75, 0x08, 0x95, 0x01, 0xB1, 0x02, 0xC0]
    }

    /// Wacom's pen scan switch as the CTL-6100, PTH-860, and PTK-870
    /// declare it: feature 0x0D, vendor usage 0xFF0D:0x100D, 0 to 1.
    private let penScanSwitch: [UInt8] = [
        0x06, 0x0D, 0xFF, 0x09, 0x01, 0xA1, 0x01, 0x85, 0x0D, 0x0A, 0x0D, 0x10,
        0x15, 0x00, 0x25, 0x01, 0x75, 0x08, 0x95, 0x01, 0xB1, 0x02, 0xC0,
    ]

    private func interface(
        productID: Int, usagePage: Int, transport: String = "USB", descriptor: [UInt8] = [],
        usagePairs: [HIDUsagePair] = [], replies: [UInt8: [ReplayRecording.Reply]] = [:]
    ) -> ReplayInterface {
        var r = ReplayRecording.Interface()
        r.vendorID = 0x056A
        r.productID = productID
        r.usagePage = usagePage
        r.transport = transport
        r.reportDescriptor = descriptor
        r.usagePairs = usagePairs
        r.featureReplies = replies
        return ReplayInterface(r)
    }

    private final class Steps: @unchecked Sendable {
        private let lock = NSLock()
        private var _steps: [TabletConnection.ConnectStep] = []
        private var _serial: UInt32?
        var steps: [TabletConnection.ConnectStep] { lock.withLock { _steps } }
        var serial: UInt32? { lock.withLock { _serial } }
        func add(_ s: TabletConnection.ConnectStep) { lock.withLock { _steps.append(s) } }
        func set(_ s: UInt32) { lock.withLock { _serial = s } }
    }

    private func connect(_ primary: ReplayInterface, spec: TabletSpec, seize: Bool = false) -> (TabletConnection, Steps) {
        let connection = TabletConnection(primary: primary, spec: spec, seize: seize)
        let steps = Steps()
        connection.onStep = { steps.add($0) }
        connection.onSerial = { steps.set($0) }
        XCTAssertEqual(connection.open(accepts: { _ in true }, onReport: { _, _, _ in }), kIOReturnSuccess)
        return (connection, steps)
    }

    /// PTK-870 over USB: its vendor interface enumerates first and can't take
    /// DATAMODE, so init waits for the pen interface that declares it.
    func testInitWaitsForTheInterfaceThatDeclaresIt() throws {
        let spec = try XCTUnwrap(WacomDeviceRegistry.spec(for: 0x03F9))
        let vendor = interface(productID: 0x03F9, usagePage: 0xFFD1, descriptor: declaring(feature: 0x40))
        let (connection, steps) = connect(vendor, spec: spec)
        connection.output.drain()
        XCTAssertFalse(vendor.writes.contains("feature 02 02"))
        XCTAssertEqual(steps.serial, 0, "no serial from a replay that has none")

        let pen = interface(productID: 0x03F9, usagePage: 0x01, descriptor: declaring(feature: 0x02))
        connection.register(pen)
        connection.output.drain()
        XCTAssertEqual(pen.writes, ["feature 02 02"])
        XCTAssertTrue(connection.capableInterface === pen)
        XCTAssertTrue(steps.steps.contains(.wrote(reportID: 2, value: 2, result: kIOReturnSuccess, usagePage: 0x01)))
    }

    /// Displays with their pen, vendor, and touch interfaces under one product
    /// ID get the mode switch on the pen's, whichever order they arrive in,
    /// and mouse mode back there on close. The touch sensor also declares a
    /// feature report 2, for something else.
    func testDisplaysSwitchOnAtThePenInAnyOrder() throws {
        let sensor: [UInt8] = [
            0x05, 0x0D, 0x09, 0x04, 0xA1, 0x01, 0x85, 0x1F, 0x09, 0x22, 0xA1, 0x02, 0x09, 0x42, 0x15, 0x00, 0x25, 0x01,
            0x75, 0x01, 0x95, 0x08, 0x81, 0x02, 0x05, 0x01, 0x09, 0x30, 0x26, 0xFF, 0x7F, 0x75, 0x10, 0x95, 0x01,
            0x81, 0x02, 0xC0, 0xC0,
        ] + declaring(feature: 0x02)
        XCTAssertEqual(try classifyDigitizerInterface(descriptor: HIDReportDescriptorParser.parse(sensor)), .touchOnly)

        for productID in [0x03A6, 0x03C0, 0x03C4, 0x03CB, 0x03CE, 0x03D0, 0x03EC, 0x03ED, 0x03F0, 0x0423, 0x0428] {
            let spec = try XCTUnwrap(WacomDeviceRegistry.spec(for: productID))
            for order in [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]] {
                let pen = interface(productID: productID, usagePage: 0x01, descriptor: declaring(feature: 0x02))
                let vendor = interface(productID: productID, usagePage: 0xFFD1, descriptor: declaring(feature: 0x40))
                let touch = interface(productID: productID, usagePage: 0x0D, descriptor: sensor)
                let arriving = order.map { [pen, vendor, touch][$0] }
                let (connection, _) = connect(arriving[0], spec: spec)
                arriving.dropFirst().forEach(connection.register)
                connection.close()
                connection.output.drain()
                let label = "\(spec.name), \(order)"
                XCTAssertEqual(
                    pen.writes.filter { $0.hasPrefix("feature 02") },
                    spec.mouseModeRestore == nil ? ["feature 02 02"] : ["feature 02 02", "feature 02 01"], label)
                XCTAssertFalse((vendor.writes + touch.writes).contains { $0.hasPrefix("feature 02") }, label)
            }
        }
    }

    /// Over BLE the same tablet takes DATAMODE on its only interface, and
    /// isn't asked for a serial.
    func testBluetoothLEInitAndNoSerial() throws {
        let spec = try XCTUnwrap(WacomDeviceRegistry.spec(for: 0x03F9))
        let ble = interface(productID: 0x03FA, usagePage: 0x01, transport: "Bluetooth Low Energy")
        let (connection, steps) = connect(ble, spec: spec)
        connection.output.drain()
        XCTAssertTrue(connection.isBluetooth)
        XCTAssertEqual(ble.writes, ["feature 02 02"])
        XCTAssertNil(steps.serial)
    }

    /// PTH-860 over USB takes the InputMode switch on every USB interface
    /// and reports the serial it reads.
    func testInputModeOnEachUSBInterfaceAndSerial() throws {
        let spec = try XCTUnwrap(WacomDeviceRegistry.spec(for: 0x0358))
        var serialReply = [UInt8](repeating: 0, count: 8)
        serialReply[0] = 0x03
        serialReply[4] = 0x78; serialReply[5] = 0x56; serialReply[6] = 0x34; serialReply[7] = 0x12
        let vendor = interface(productID: 0x0358, usagePage: 0xFF00, replies: [3: [.init(result: 0, bytes: serialReply)]])
        let (connection, steps) = connect(vendor, spec: spec, seize: true)
        let pen = interface(productID: 0x0358, usagePage: 0x01)
        connection.register(pen)
        connection.output.drain()
        XCTAssertTrue(vendor.seized)
        XCTAssertEqual(vendor.writes, ["inputMode"])
        XCTAssertEqual(pen.writes, ["inputMode"])
        XCTAssertEqual(steps.serial, 0x1234_5678)
        guard case .read("hardware serial", 3, kIOReturnSuccess, let reply, _)? =
                steps.steps.first(where: { if case .read("hardware serial", _, _, _, _) = $0 { true } else { false } })
        else { return XCTFail("serial read not reported") }
        XCTAssertEqual(Array(reply[4..<8]), [0, 0, 0, 0], "the reported reply hides the serial")
    }

    /// CTL-6100 over USB: a pen scan restart turns scanning off, then on
    /// twice, on an interface that declares the switch, and does nothing on
    /// one that doesn't.
    func testPenScanRestartNeedsTheDeclaredSwitch() throws {
        let spec = try XCTUnwrap(WacomDeviceRegistry.spec(for: 0x0375))
        let restart = ["feature 0d 01", "feature 0d 00", "feature 0d 00"]
        for declares in [true, false] {
            let primary = interface(
                productID: 0x0375, usagePage: 0xFF0D, descriptor: declares ? penScanSwitch : declaring(feature: 0x02))
            let (connection, _) = connect(primary, spec: spec)
            connection.output.drain()
            let before = primary.writes
            XCTAssertEqual(Array(before.prefix(3)), declares
                ? ["inputMode", "feature 0d 00", "feature 02 02"] : ["inputMode", "feature 02 02"],
                "scanning on before data mode, where the switch is declared")
            connection.restartPenScan()
            let deadline = Date().addingTimeInterval(2)
            while declares, Date() < deadline, primary.writes.count < before.count + restart.count {
                RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            }
            connection.output.drain()
            XCTAssertEqual(Array(primary.writes.dropFirst(before.count)), declares ? restart : [])
        }
    }

    /// A scan left off stays off through relaunches, so every USB interface
    /// that declares the switch gets it turned on at connect, on any tablet.
    /// Not over Bluetooth.
    func testConnectSwitchesPenScanningOnWhereDeclared() throws {
        let spec = try XCTUnwrap(WacomDeviceRegistry.spec(for: 0x03F9))  // PTK-870
        let vendor = interface(productID: 0x03F9, usagePage: 0xFFD1, descriptor: declaring(feature: 0x40))
        let (connection, _) = connect(vendor, spec: spec)
        let pen = interface(productID: 0x03F9, usagePage: 0x01, descriptor: penScanSwitch + declaring(feature: 0x02))
        connection.register(pen)
        connection.output.drain()
        XCTAssertFalse(vendor.writes.contains("feature 0d 00"))
        XCTAssertEqual(pen.writes.first, "feature 0d 00")

        let ble = interface(productID: 0x03FA, usagePage: 0x01, transport: "Bluetooth Low Energy", descriptor: penScanSwitch)
        let (bleConnection, _) = connect(ble, spec: spec)
        bleConnection.output.drain()
        XCTAssertFalse(ble.writes.contains("feature 0d 00"))
    }

    /// The fallback turns scanning off, then runs the connect sequence:
    /// scanning on, then data mode.
    func testRestartTabletRunsTheConnectSequence() throws {
        let spec = try XCTUnwrap(WacomDeviceRegistry.spec(for: 0x0375))
        let primary = interface(productID: 0x0375, usagePage: 0xFF0D, descriptor: penScanSwitch + declaring(feature: 0x02))
        let (connection, _) = connect(primary, spec: spec)
        connection.output.drain()
        let before = primary.writes.count
        connection.restartTablet()
        let expected = ["feature 0d 01", "inputMode", "feature 0d 00", "feature 02 02"]
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline, primary.writes.count < before + expected.count {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            connection.output.drain()
        }
        XCTAssertEqual(Array(primary.writes.dropFirst(before)), expected)
    }

    /// Waking the tablet switches pen scanning on again before data mode,
    /// on the interface that declares the switch.
    func testReawakenSwitchesPenScanningOnFirst() throws {
        let spec = try XCTUnwrap(WacomDeviceRegistry.spec(for: 0x0375))
        let primary = interface(productID: 0x0375, usagePage: 0xFF0D, descriptor: penScanSwitch + declaring(feature: 0x02))
        let (connection, _) = connect(primary, spec: spec)
        connection.output.drain()
        let before = primary.writes.count
        connection.reawaken()
        connection.output.drain()
        XCTAssertEqual(Array(primary.writes.dropFirst(before)), ["feature 0d 00", "feature 02 02"])
    }

    /// Intuos4 over USB reads its mode back and resends until it takes.
    func testIntuos4ModeReadBack() throws {
        let spec = try XCTUnwrap(WacomDeviceRegistry.spec(for: 0x00B8))
        let primary = interface(
            productID: 0x00B8, usagePage: 0x0D, descriptor: declaring(feature: 0x02),
            replies: [2: [.init(result: 0, bytes: [0x02, 0x00]), .init(result: 0, bytes: [0x02, 0x02])]])
        let (connection, steps) = connect(primary, spec: spec)
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline, !steps.steps.contains(where: { if case .read("mode read-back", _, _, [0x02, 0x02], _) = $0 { true } else { false } }) {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        connection.output.drain()
        XCTAssertEqual(primary.writes, ["feature 02 02", "feature 02 02"], "init, then one resend")
    }

    /// A Graphire switched out of mouse mode at connect goes back to it on
    /// close, so the pen still moves the cursor after quit.
    func testGraphireReturnsToMouseModeOnClose() throws {
        let spec = try XCTUnwrap(WacomDeviceRegistry.spec(for: 0x0013))
        let primary = interface(productID: 0x0013, usagePage: 0x01)
        let (connection, _) = connect(primary, spec: spec)
        connection.output.drain()
        XCTAssertEqual(primary.writes, ["feature 02 02"])
        connection.close()
        connection.output.drain()
        XCTAssertEqual(primary.writes, ["feature 02 02", "feature 02 01"])
    }

    /// PTK-x70 keeps its mode on close, and nothing is sent over Bluetooth.
    func testNoMouseModeRestoreForIntuosProGen3OrBluetooth() throws {
        let spec = try XCTUnwrap(WacomDeviceRegistry.spec(for: 0x03F9))
        let pen = interface(productID: 0x03F9, usagePage: 0x01, descriptor: declaring(feature: 0x02))
        let (usb, _) = connect(pen, spec: spec)
        usb.output.drain()
        usb.close()
        usb.output.drain()
        XCTAssertEqual(pen.writes, ["feature 02 02"])

        let ble = interface(productID: 0x0084, usagePage: 0x0D, transport: "Bluetooth")
        let (bt, _) = connect(ble, spec: try XCTUnwrap(WacomDeviceRegistry.spec(for: 0x0013)))
        bt.output.drain()
        bt.close()
        bt.output.drain()
        XCTAssertEqual(ble.writes, [])
    }

    /// Every touch sensor with its own product ID is seized, whatever its
    /// tablet's format, or macOS moves the cursor to each touch.
    func testEveryTouchSensorIsSeized() throws {
        let specs = WacomDeviceRegistry.knownDevices.filter { $0.touchCompanionPID != nil }
        XCTAssertTrue(specs.contains { $0.productID == 0x03B2 })
        for spec in specs {
            let pen = interface(productID: spec.productID, usagePage: 0x0D)
            let (connection, _) = connect(pen, spec: spec, seize: true)
            let sensor = interface(productID: try XCTUnwrap(spec.touchCompanionPID), usagePage: 0x0D)
            connection.attachTouchSensor(sensor)
            XCTAssertEqual(sensor.seized, true, spec.name)
            connection.close()
            connection.output.drain()
        }
    }

    /// A touchscreen on the pen's own product ID is seized too, whichever
    /// interface arrives first. The usages are the linuxwacom corpus's.
    func testTouchscreenBesideThePenIsSeized() throws {
        let penUsages = [HIDUsagePair(page: 0x01, usage: 0x80), .init(page: 0x0D, usage: 0x02), .init(page: 0xFF0D, usage: 0x02)]
        let touchUsages = [HIDUsagePair(page: 0x0D, usage: 0x04), .init(page: 0x0D, usage: 0x0E), .init(page: 0xFF00, usage: 0x04)]
        for productID in [0x03C0, 0x03C4, 0x03CB, 0x03D0, 0x03EC, 0x03F0] {
            let spec = try XCTUnwrap(WacomDeviceRegistry.spec(for: productID))
            for touchFirst in [false, true] {
                let pen = interface(productID: productID, usagePage: 0x01, usagePairs: penUsages)
                let touch = interface(productID: productID, usagePage: 0x0D, usagePairs: touchUsages)
                let (connection, _) = connect(touchFirst ? touch : pen, spec: spec)
                connection.register(touchFirst ? pen : touch)
                XCTAssertTrue(touch.isOpen && touch.seized, "\(spec.name), touch first: \(touchFirst)")
                XCTAssertTrue(pen.isOpen && !pen.seized, "\(spec.name), touch first: \(touchFirst)")
                connection.close()
                connection.output.drain()
            }
        }
    }

    /// Finger touch on a tablet without a screen is never a touchscreen.
    func testTabletTouchIsNotSeized() throws {
        let spec = try XCTUnwrap(WacomDeviceRegistry.spec(for: 0x0358))
        let (connection, _) = connect(interface(productID: 0x0358, usagePage: 0x01), spec: spec)
        let touch = interface(productID: 0x0358, usagePage: 0x0D, usagePairs: [.init(page: 0x0D, usage: 0x04)])
        connection.register(touch)
        XCTAssertTrue(touch.isOpen && !touch.seized)
    }

    /// A Cintiq's own touch sensor takes its Device Mode write, again after
    /// sleep, and gets its earlier mode back on close.
    func testTouchSensorModeIsSavedAndRestored() throws {
        let spec = try XCTUnwrap(WacomDeviceRegistry.spec(for: 0x00F8))
        let companion = try XCTUnwrap(spec.touchCompanionPID)
        let pen = interface(productID: 0x00F8, usagePage: 0x0D, descriptor: declaring(feature: 0x02))
        let (connection, _) = connect(pen, spec: spec, seize: true)
        let sensor = interface(
            productID: companion, usagePage: 0x0D, descriptor: declaring(feature: 0x12),
            replies: [0x12: [.init(result: 0, bytes: [0x12, 0x00])]])
        connection.attachTouchSensor(sensor)
        connection.output.drain()
        XCTAssertEqual(sensor.writes, ["feature 12 02"])
        connection.reawaken()
        connection.output.drain()
        XCTAssertEqual(sensor.writes, ["feature 12 02", "feature 12 02"])
        connection.close()
        connection.output.drain()
        XCTAssertEqual(sensor.writes, ["feature 12 02", "feature 12 02", "feature 12 00"], "the earlier mode goes back")
        XCTAssertFalse(sensor.isOpen)
        XCTAssertFalse(pen.isOpen)
    }
}
