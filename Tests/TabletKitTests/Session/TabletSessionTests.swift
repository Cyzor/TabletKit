// TabletKit — HID decoder layer for drawing tablets
// SPDX-FileCopyrightText: 2026 TabletKit contributors
// SPDX-License-Identifier: MPL-2.0
//
// The session against replayed interfaces: routing, holding, grouping,
// receivers, and what reaches the delegate.
import Foundation
import IOKit
import XCTest
@testable import TabletKit

/// Records what a session reports. Replay runs everything on main.
final class RecordingDelegate: TabletSessionDelegate, TabletInputSink, @unchecked Sendable {
    var log: [String] = []
    var lastBatch: [TabletEvent] = []
    var reports = 0
    var unclaimed: [UnclaimedKind] = []
    var serials: [UInt32] = []
    var onAttach: ((TabletTransport) -> Void)?

    func session(_ session: TabletSession, didAttach transport: TabletTransport, to tablet: ConnectedTablet) {
        log.append("attach 0x\(String(transport.rawProductID, radix: 16)) to 0x\(String(tablet.productID, radix: 16))")
        onAttach?(transport)
    }
    func session(_ session: TabletSession, didDetach transport: TabletTransport, from tablet: ConnectedTablet) {
        log.append("detach 0x\(String(transport.rawProductID, radix: 16))")
    }
    func session(_ session: TabletSession, didRegroup transport: TabletTransport, from old: ConnectedTablet, to new: ConnectedTablet) {
        log.append("regroup 0x\(String(old.productID, radix: 16)) to 0x\(String(new.productID, radix: 16))")
    }
    func session(_ session: TabletSession, didRekey tablet: ConnectedTablet, from old: DeviceInstanceKey) {
        log.append("rekey \(old.stringValue) to \(tablet.key.stringValue)")
    }
    func session(_ session: TabletSession, didFindUnclaimed interface: any HIDInterface, as kind: UnclaimedKind) {
        unclaimed.append(kind)
    }
    func session(_ session: TabletSession, transport: TabletTransport, didReadSerial serial: UInt32) {
        serials.append(serial)
    }
    func session(_ session: TabletSession, inputSinkFor transport: TabletTransport) -> any TabletInputSink { self }
    func didDecode(_ events: [TabletEvent], from report: HIDReport, on interface: any HIDInterface, at receivedNs: UInt64) {
        lastBatch += events
    }
    func didReceive(_ report: HIDReport, at receivedNs: UInt64, from interface: any HIDInterface) {
        reports += 1
    }
}

@MainActor
final class TabletSessionTests: XCTestCase {

    private func iface(
        _ productID: Int, page: Int, usage: Int = 1, vendor: Int = 0x056A, transport: String = "USB",
        serial: String? = nil, pairs: [HIDUsagePair]? = nil, descriptor: [UInt8] = []
    ) -> ReplayRecording.Interface {
        var r = ReplayRecording.Interface()
        r.vendorID = vendor
        r.productID = productID
        r.usagePage = page
        r.usage = usage
        r.usagePairs = pairs ?? [HIDUsagePair(page: page, usage: usage)]
        r.transport = transport
        r.serialNumber = serial
        r.reportDescriptor = descriptor
        return r
    }

    private func run(
        _ interfaces: [ReplayRecording.Interface], _ events: [ReplayRecording.Event],
        onAttach: ((TabletTransport) -> Void)? = nil
    ) -> (TabletSession, ReplayBackend, RecordingDelegate) {
        let backend = ReplayBackend(ReplayRecording(interfaces: interfaces, events: events))
        let delegate = RecordingDelegate()
        delegate.onAttach = onAttach
        let session = TabletSession(backend: backend, delegate: delegate)
        session.start()
        backend.play()
        return (session, backend, delegate)
    }

    /// PTH-660 over USB: interface 0x01 waits for the vendor interface, then
    /// joins its transport.
    func testDeferredInterfaceJoinsItsSibling() {
        let (session, backend, delegate) = run(
            [iface(0x0357, page: 0x01, serial: "S1"), iface(0x0357, page: 0xFF00, serial: "S1")],
            [.attach(0), .attach(1)])
        XCTAssertEqual(delegate.log, ["attach 0x357 to 0x357"])
        XCTAssertEqual(session.tablets.count, 1)
        let transport = try! XCTUnwrap(session.tablets.first?.transports.first)
        XCTAssertTrue(transport.primary === backend.interfaces[1])
        XCTAssertEqual(transport.interfaces.count, 2)
        XCTAssertTrue(session.transport(for: backend.interfaces[0]) === transport)
        // The connect sequence writes on the output queue.
        transport.connection.output.drain()
        XCTAssertEqual(backend.interfaces[1].writes.first, "inputMode")
    }

    /// Without Input Monitoring, macOS keeps interfaces that present as a
    /// mouse closed and opens the rest. Start reports the refusal, both
    /// tablets attach, and only the refused one faults.
    func testRefusedInterfaceFaultsWhileOthersOpen() throws {
        var refused = iface(0x03F9, page: 0x01, serial: "S9")
        refused.openResult = kIOReturnNotPermitted
        let backend = ReplayBackend(ReplayRecording(
            interfaces: [iface(0x0358, page: 0xFF00, serial: "S1"), refused], events: [.attach(0), .attach(1)]))
        let delegate = RecordingDelegate()
        let session = TabletSession(backend: backend, delegate: delegate)
        XCTAssertEqual(session.start(), kIOReturnNotPermitted)
        backend.play()

        XCTAssertEqual(delegate.log, ["attach 0x358 to 0x358", "attach 0x3f9 to 0x3f9"])
        let open = try XCTUnwrap(session.transport(for: backend.interfaces[0]))
        let closed = try XCTUnwrap(session.transport(for: backend.interfaces[1]))
        XCTAssertNotEqual(open.state, .faulted(.permissionDenied))
        XCTAssertTrue(backend.interfaces[0].isOpen)
        XCTAssertEqual(closed.state, .faulted(.permissionDenied))
        XCTAssertFalse(backend.interfaces[1].isOpen)
    }

    /// A host sets its controls as soon as it hears of a transport, before
    /// the session opens it. Those writes must still reach the tablet.
    func testControlWritesFromAttachReachTheTablet() throws {
        let (session, backend, _) = run(
            [iface(0x0358, page: 0xFF00, serial: "S1")], [.attach(0)],
            onAttach: { $0.controls.ringLED?.setRingLED(index: 2) })
        let transport = try XCTUnwrap(session.tablets.first?.transports.first)
        transport.connection.output.drain()
        XCTAssertTrue(backend.interfaces[0].writes.contains("feature 32 46 03"), "\(backend.interfaces[0].writes)")
    }

    /// The same tablet over Bluetooth and then USB is one tablet with two
    /// transports, and takes the USB serial.
    func testBluetoothThenUSBIsOneTablet() {
        let (session, _, delegate) = run(
            [iface(0x03FA, page: 0x01, usage: 1, transport: "Bluetooth Low Energy"),
             iface(0x03F9, page: 0x01, serial: "S9")],
            [.attach(0), .attach(1)])
        XCTAssertEqual(session.tablets.count, 1)
        XCTAssertEqual(session.tablets.first?.transports.map(\.rawProductID).sorted(), [0x03F9, 0x03FA])
        XCTAssertEqual(delegate.log.filter { $0.hasPrefix("rekey") }, ["rekey 0x3F9 to 0x3F9#S9"])
    }

    /// A receiver joins the tablet it names, and its later interfaces follow.
    func testReceiverRegroupsOntoItsTablet() {
        let status: [UInt8] = [0x80, 0x01, 0, 0, 0, 0, 0x00, 0x28]
        let (session, backend, delegate) = run(
            [iface(0x0084, page: 0x0D, usage: 2, serial: "R1"), iface(0x0084, page: 0xFF00, serial: "R1")],
            [.attach(0), .report(interface: 0, bytes: status, ns: 1, decoded: nil), .attach(1)])
        XCTAssertEqual(delegate.log, ["attach 0x84 to 0x84", "regroup 0x84 to 0x28"])
        XCTAssertEqual(session.tablets.map(\.productID), [0x28])
        let transport = try! XCTUnwrap(session.tablets.first?.transports.first)
        XCTAssertEqual(transport.pairedProductID, 0x28)
        XCTAssertTrue(session.transport(for: backend.interfaces[1]) === transport, "a later interface follows")
        XCTAssertFalse(backend.interfaces.contains(where: \.seized), "a receiver is shared with macOS")
    }

    /// A touch sensor that enumerates first waits for its pen display.
    func testHeldTouchSensorJoinsItsTablet() throws {
        let spec = try XCTUnwrap(WacomDeviceRegistry.spec(for: 0x00F8))
        let sensor = try XCTUnwrap(spec.touchCompanionPID)
        let (session, backend, _) = run(
            [iface(sensor, page: 0x0D, usage: 4), iface(0x00F8, page: 0x0D, usage: 2)],
            [.attach(0), .attach(1)])
        XCTAssertEqual(session.tablets.count, 1)
        XCTAssertTrue(session.transport(for: backend.interfaces[0]) === session.tablets[0].transports[0])
    }

    /// A sensor whose tablet never comes routes on its own after the wait.
    func testHeldTouchSensorRoutesAloneAfterTheWait() throws {
        let sensor = try XCTUnwrap(WacomDeviceRegistry.spec(for: 0x00F8)?.touchCompanionPID)
        let backend = ReplayBackend(ReplayRecording(interfaces: [iface(sensor, page: 0x0D, usage: 4)], events: [.attach(0)]))
        let delegate = RecordingDelegate()
        let session = TabletSession(backend: backend, delegate: delegate)
        session.heldSensorTimeout = 0.05
        session.start()
        backend.play()
        XCTAssertTrue(delegate.unclaimed.isEmpty && session.tablets.isEmpty, "held")
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(delegate.unclaimed.count + session.tablets.count, 1, "routed once the wait ran out")
    }

    /// Only a recognized vendor's device with no decoder stays unclaimed.
    /// Every other unknown interface gets a transport with a guessed spec.
    func testUnknownInterfacesGetGuessedTransports() {
        let (session, _, delegate) = run(
            [iface(0x7777, page: 0x0D, usage: 2, descriptor: hex(TouchDescriptorFixtures.pen)),
             iface(0x006D, page: 0x01, usage: 6, vendor: 0x256C),
             iface(0x1234, page: 0x0D, usage: 2, vendor: 0x1111, descriptor: hex(TouchDescriptorFixtures.pen))],
            [.attach(0), .attach(1), .attach(2)])
        XCTAssertEqual(delegate.unclaimed, [.recognizedOnly])
        let transports = session.tablets.flatMap(\.transports)
        XCTAssertEqual(transports.map(\.guessedAs), [.wacomFallback, .genericDigitizer])
        XCTAssertEqual(transports.map(\.spec.format), [.intuosV1, .descriptor])
    }

    /// An unknown tablet's interfaces share one transport, so it moves one
    /// cursor, whichever arrives first.
    func testUnknownTabletIsOneTransport() {
        let pen = iface(0x7777, page: 0x0D, usage: 2, serial: "S1", descriptor: hex(TouchDescriptorFixtures.pen))
        let touch = iface(
            0x7777, page: 0x0D, usage: 4, serial: "S1", descriptor: hex(TouchDescriptorFixtures.precisionTouch10Finger))
        for order in [[0, 1], [1, 0]] {
            let (session, backend, _) = run([pen, touch], order.map { .attach($0) })
            XCTAssertEqual(session.tablets.flatMap(\.transports).count, 1, "order \(order)")
            let transport = session.tablets.first?.transports.first
            XCTAssertEqual(transport?.guessedAs, .wacomFallback, "the pen leads, order \(order)")
            XCTAssertTrue(session.transport(for: backend.interfaces[1]) === transport, "order \(order)")
        }
    }

    /// A watched interface with no pen sibling routes alone after the wait.
    func testWatchedInterfaceRoutesAloneAfterTheWait() {
        let backend = ReplayBackend(ReplayRecording(
            interfaces: [iface(0x7777, page: 0x0D, usage: 4, descriptor: hex(TouchDescriptorFixtures.precisionTouch10Finger))],
            events: [.attach(0)]))
        let session = TabletSession(backend: backend, delegate: RecordingDelegate())
        session.heldSensorTimeout = 0.05
        session.start()
        backend.play()
        XCTAssertTrue(session.tablets.isEmpty, "held")
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(session.tablets.flatMap(\.transports).map(\.guessedAs), [.observeTouchOnly])
    }

    /// The debug switch reads an unknown Wacom as a standard pen.
    func testUnknownWacomCanReadAsGeneric() {
        let backend = ReplayBackend(ReplayRecording(
            interfaces: [iface(0x7777, page: 0x0D, usage: 2, descriptor: hex(TouchDescriptorFixtures.pen))],
            events: [.attach(0)]))
        let session = TabletSession(backend: backend, delegate: RecordingDelegate())
        session.readsUnknownWacomAsGeneric = true
        session.start()
        backend.play()
        XCTAssertEqual(session.tablets.first?.transports.first?.spec.format, .descriptor)
    }

    func testDetachClosesTheTransportAndTablet() {
        var transport: TabletTransport?
        let (session, backend, delegate) = run(
            [iface(0x0357, page: 0xFF00, serial: "S1"), iface(0x0357, page: 0x01, serial: "S1")],
            [.attach(0), .attach(1), .detach(1)], onAttach: { transport = $0 })
        XCTAssertEqual(delegate.log, ["attach 0x357 to 0x357", "detach 0x357"])
        XCTAssertTrue(session.tablets.isEmpty)
        // Interfaces close on the output queue, after any pending writes.
        transport?.connection.output.drain()
        XCTAssertFalse(backend.interfaces[0].isOpen)
        XCTAssertNil(session.transport(for: backend.interfaces[0]))
    }

    private func hex(_ string: String) -> [UInt8] {
        stride(from: 0, to: string.count, by: 2).map {
            let start = string.index(string.startIndex, offsetBy: $0)
            return UInt8(string[start..<string.index(start, offsetBy: 2)], radix: 16)!
        }
    }

    func testBluetoothGhostMouseIsIgnored() {
        let (session, _, delegate) = run(
            [iface(0x03FA, page: 0x01, usage: 2, transport: "Bluetooth Low Energy")], [.attach(0)])
        XCTAssertTrue(session.tablets.isEmpty)
        XCTAssertTrue(delegate.unclaimed.isEmpty)
    }

    /// The Graphire Wireless's one interface leads with a mouse but carries
    /// the pen, so it attaches and gets switched on over Bluetooth.
    func testGraphireWirelessMouseLedInterfaceAttaches() throws {
        let (session, backend, delegate) = run(
            [iface(0x0081, page: 0x01, usage: 2, transport: "Bluetooth",
                   pairs: [HIDUsagePair(page: 0x01, usage: 2), HIDUsagePair(page: 0x0D, usage: 1)])],
            [.attach(0)])
        XCTAssertEqual(delegate.log, ["attach 0x81 to 0x81"])
        let transport = try XCTUnwrap(session.tablets.first?.transports.first)
        transport.connection.output.drain()
        XCTAssertEqual(backend.interfaces[0].writes, ["feature 03 00", "feature 06 00"])
    }

    /// The Intuos4 Wireless attaches over Bluetooth, whatever usage its one
    /// interface leads with, and gets switched on. Over USB it keeps the
    /// usual switch.
    func testIntuos4WirelessIsSwitchedOnOverBluetooth() throws {
        for (page, usage) in [(0x01, 2), (0x0D, 1)] {
            let (session, backend, _) = run(
                [iface(0x00BD, page: page, usage: usage, transport: "Bluetooth",
                       pairs: [HIDUsagePair(page: 0x01, usage: 2), HIDUsagePair(page: 0x0D, usage: 1)])],
                [.attach(0)])
            let transport = try XCTUnwrap(session.tablets.first?.transports.first, "page \(page)")
            transport.connection.output.drain()
            XCTAssertEqual(backend.interfaces[0].writes, ["feature 03 00"], "page \(page)")
        }
        XCTAssertEqual(WacomDeviceRegistry.spec(for: 0x00BC)?.initSteps, [.featureReport([0x02, 0x02])])
    }
}
