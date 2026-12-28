// TabletKit — HID decoder layer for drawing tablets
// SPDX-FileCopyrightText: 2026 TabletKit contributors
// SPDX-License-Identifier: MPL-2.0
//
// What TabletOutput writes, and where, for each LED format, the Xencelabs
// vendor tunnel, the Intuos4 key displays, and a Quick Keys relink.
import Foundation
import IOKit
import XCTest
@testable import TabletKit

final class TabletOutputTests: XCTestCase {

    private func interface(productID: Int, usagePage: Int, maxOutput: Int = 0) -> ReplayInterface {
        var r = ReplayRecording.Interface()
        r.vendorID = 0x056A
        r.productID = productID
        r.usagePage = usagePage
        r.maxOutputReportSize = maxOutput
        return ReplayInterface(r)
    }

    private func output(_ pid: Int, bluetooth: Bool = false) throws -> (TabletOutput, ReplayInterface, HIDOutputQueue) {
        let spec = try XCTUnwrap(WacomDeviceRegistry.spec(for: pid))
        let queue = HIDOutputQueue(label: "test")
        let out = TabletOutput(spec: spec, queue: queue)
        let primary = interface(productID: pid, usagePage: 0xFF00)
        out.attach(primary: primary, isBluetooth: bluetooth, isWireless: false)
        return (out, primary, queue)
    }

    func testIntuosV2RingLEDOverUSBAndBluetooth() throws {
        let (usb, usbIface, q1) = try output(0x0358)
        usb.setRingLED(index: 0)
        q1.drain()
        XCTAssertEqual(usbIface.writes, ["feature 31 46 46 46 46 46", "feature 32 46 01"], "four slots start at 1")

        let (bt, btIface, q2) = try output(0x0358, bluetooth: true)
        bt.setRingLED(index: 2)
        q2.drain()
        let bytes = btIface.writes.first?.split(separator: " ").dropFirst().compactMap { UInt8($0, radix: 16) } ?? []
        XCTAssertEqual(bytes.count, 51)
        XCTAssertEqual(bytes[0], 0x82)
        XCTAssertEqual(bytes[10], 3)
    }

    /// Two-ring Cintiqs take both rings in one report, on the LED interface
    /// once it exists: the right ring in the low bits.
    func testCintiqDualRingsShareOneReportOnTheLEDInterface() throws {
        let (out, primary, queue) = try output(0x00F4)
        let led = interface(productID: 0x0056, usagePage: 0xFF00)
        out.setLEDInterface(led)
        out.setRingLED(index: 1)
        out.setRingLED2(index: 2)
        queue.drain()
        XCTAssertTrue(primary.writes.isEmpty)
        XCTAssertEqual(led.writes.last, "feature 20 56 00 00 00 00 00 00 00")
    }

    func testIntuos4AndIntuos5LEDLayouts() throws {
        let (i4, i4Iface, q1) = try output(0x00B8)
        i4.setRingLED(index: 2)
        q1.drain()
        XCTAssertEqual(i4Iface.writes, ["feature 20 06 0a 14 0a 00 00 00 00"], "no key displays: kernel defaults")

        let (oled, oledIface, q3) = try output(0x00B9)
        oled.setRingLED(index: 1)
        q3.drain()
        XCTAssertEqual(oledIface.writes, ["feature 20 05 0a 14 1a 00 00 00 00"], "key displays turned on")

        let (i5, i5Iface, q2) = try output(0x0028)
        i5.setRingLED(index: 3)
        q2.drain()
        XCTAssertEqual(i5Iface.writes, ["feature 20 03 00 00 00 00 00 00 00"])
    }

    /// Quick Keys writes made before its vendor tunnel registers wait for it,
    /// then go out in order, padded.
    func testXencelabsWritesWaitForTheVendorTunnel() throws {
        let spec = TabletSpec(
            productID: 0x5202, name: "Xencelabs Quick Keys", format: .xencelabs, maxX: 0, maxY: 0,
            maxPressure: 8191, buttonCount: 8, hasTouchRing: true, hasMechanicalDial: true,
            hasEraser: false, hasTilt: false, seizeUSB: false)
        let queue = HIDOutputQueue(label: "test")
        let out = TabletOutput(spec: spec, queue: queue)
        let digitizer = interface(productID: 0x5202, usagePage: 0x0D)
        out.attach(primary: digitizer, isBluetooth: false, isWireless: false)
        out.setQuickKeysSleepMinutes(10)
        out.setQuickKeysOledBrightness(2)
        queue.drain()
        XCTAssertTrue(digitizer.writes.isEmpty, "nothing goes to the decorative interface")

        let tunnel = interface(productID: 0x5202, usagePage: 0xFF0A, maxOutput: 32)
        out.addSibling(tunnel, isVendorTunnel: true, isInputModeInterface: false)
        out.setQuickKeysSleepMinutes(10)
        queue.drain()
        XCTAssertEqual(tunnel.writes.count, 2, "both held writes, and no repeat of an unchanged setting")
        XCTAssertTrue(tunnel.writes.allSatisfy { $0.split(separator: " ").count == 33 }, "padded to 32 bytes")
    }

    func testDisplayPanelSettingsAreNotResent() throws {
        let spec = TabletSpec(
            productID: 0x520D, name: "Xencelabs Pen Display 24", format: .xencelabs,
            maxX: 52_960, maxY: 29_790, maxPressure: 8191, buttonCount: 0, hasTouchRing: false,
            hasEraser: true, isPenDisplay: true, seizeUSB: false)
        let queue = HIDOutputQueue(label: "test")
        let out = TabletOutput(spec: spec, queue: queue)
        let tunnel = interface(productID: 0x520D, usagePage: 0xFF0A)
        out.attach(primary: tunnel, isBluetooth: false, isWireless: false)
        XCTAssertNotNil(out.controls.displayPanel)
        out.setDisplayBrightness(50)
        out.setDisplayBrightness(50)
        out.setColorMode(1)
        queue.drain()
        XCTAssertEqual(tunnel.writes.count, 3, "brightness once, then the preset and its commit")
    }

    /// Each key's display gets a start, its image chunks, and a stop, and
    /// only when its label changes.
    func testIntuos4KeyDisplaysSendChangedKeysOnly() throws {
        XCTAssertNil(try output(0x00B8).0.controls.labels, "the PTK-440 has no key displays")
        let (out, primary, queue) = try output(0x00B9)
        XCTAssertNotNil(out.controls.labels)
        out.setAuxKeyLabels(["Undo", "Redo"])
        queue.drain()
        let first = primary.writes.count
        XCTAssertEqual(first, 2 * (1 + 4 + 1))
        out.setAuxKeyLabels(["Undo", "Save"])
        queue.drain()
        XCTAssertEqual(primary.writes.count - first, 6, "only the changed key")
        out.setKeyOLEDsRotated180(true)
        queue.drain()
        XCTAssertEqual(primary.writes.count - first, 6 + 12, "turning resends both keys")
    }

    /// Over Bluetooth each key takes its own turn on the queue.
    private func drainKeyPaints(_ queue: HIDOutputQueue) {
        for _ in 0..<10 { queue.drain() }
    }

    /// Key and command of each image chunk sent, first chunks only.
    private func paintedKeys(_ writes: some Sequence<String>) -> [String] {
        writes.filter { $0.hasPrefix("feature 26 ") && $0.split(separator: " ")[3] == "00" }
            .map { String($0.split(separator: " ")[2]) }
    }

    /// Over Bluetooth the images take their own command, 64 bytes at a time.
    func testIntuos4WirelessKeyDisplaysOverBluetooth() throws {
        let (usb, usbIface, q1) = try output(0x00BC)
        usb.setAuxKeyLabels(["Undo"])
        q1.drain()
        XCTAssertEqual(usbIface.writes.filter { $0.hasPrefix("feature 23 00") }.count, 4, "USB is unchanged")

        let (out, primary, queue) = try output(0x00BC, bluetooth: true)
        out.setAuxKeyLabels(["Undo", ""])
        drainKeyPaints(queue)
        XCTAssertEqual(primary.writes.count, 2 * 6, "an empty label paints a dark image")
        XCTAssertEqual(primary.writes.first, "feature 21 01")
        XCTAssertEqual(primary.writes[5], "feature 21 00")
        for (index, chunk) in primary.writes[1...4].enumerated() {
            let bytes = chunk.split(separator: " ").dropFirst()
            XCTAssertEqual(bytes.count, 67)
            XCTAssertEqual(Array(bytes.prefix(3)), ["26", "00", "0\(index)"])
        }
        XCTAssertTrue(primary.writes[7...10].allSatisfy { $0.split(separator: " ").dropFirst(4).allSatisfy { $0 == "00" } })

        let before = primary.writes.count
        out.setAuxKeyLabels(["Undo", "Redo"])
        drainKeyPaints(queue)
        XCTAssertEqual(paintedKeys(primary.writes.dropFirst(before)), ["01"], "only the changed key")
    }

    /// Labels replaced before their turn never go out, and the ring light
    /// doesn't wait for the rest of the keys.
    func testIntuos4BluetoothPaintsLatestLabelsBetweenOtherWrites() throws {
        let (out, primary, queue) = try output(0x00BC, bluetooth: true)
        let gate = DispatchSemaphore(value: 0)
        queue.perform { gate.wait() }
        out.setAuxKeyLabels(["A", "B", "C"])
        out.setAuxKeyLabels(["D", "E", "F"])
        gate.signal()
        drainKeyPaints(queue)
        XCTAssertEqual(paintedKeys(primary.writes), ["00", "01", "02"], "each key once")

        let before = primary.writes.count
        queue.perform { gate.wait() }
        out.setAuxKeyLabels(["G", "H", "I"])
        queue.perform { [out] in out.setRingLED(index: 1) }
        gate.signal()
        drainKeyPaints(queue)
        let after = Array(primary.writes.dropFirst(before))
        let ring = try XCTUnwrap(after.firstIndex { $0.hasPrefix("feature 20 05 ") })
        XCTAssertLessThan(ring, after.count - 6, "ahead of the last key")
        XCTAssertEqual(paintedKeys(after), ["00", "01", "02"])
    }

    /// Turning, waking, and stopping reach the displays over Bluetooth too,
    /// with the level sent alone.
    func testIntuos4BluetoothTurnRestoreAndStop() throws {
        let (out, primary, queue) = try output(0x00BC, bluetooth: true)
        out.setAuxKeyLabels(["Undo", "Redo"])
        out.setKeyDisplayBrightness(12)
        drainKeyPaints(queue)
        XCTAssertTrue(primary.writes.contains("feature 20 04 0a 14 0c 00 00 00 00"))

        var before = primary.writes.count
        queue.perform { usleep(20_000) }
        out.setKeyOLEDsRotated180(true)
        out.setAuxKeyLabels(["Redo", "Undo"])
        drainKeyPaints(queue)
        XCTAssertEqual(paintedKeys(primary.writes.dropFirst(before)), ["00", "01"], "each key once")

        before = primary.writes.count
        out.restoreKeyDisplays()
        drainKeyPaints(queue)
        XCTAssertEqual(primary.writes[before], "feature 20 04 0a 14 0c 00 00 00 00", "the level comes first")
        XCTAssertEqual(paintedKeys(primary.writes.dropFirst(before)), ["00", "01"])

        before = primary.writes.count
        out.setAuxKeyLabels(["1", "2", "3", "4", "5", "6", "7", "8"])
        out.stop()
        drainKeyPaints(queue)
        XCTAssertEqual(primary.writes.last, "feature 20 04 0a 14 00 00 00 00 00")
        XCTAssertLessThan(primary.writes.count - before, 8 * 6, "keys still waiting aren't painted")
    }

    /// Labels that follow a turn paint once, already turned, rather than
    /// after a repaint of the old ones.
    func testIntuos4TurnWithNewLabelsPaintsOnce() throws {
        let (out, primary, queue) = try output(0x00B9)
        out.setAuxKeyLabels(["Undo", "Redo"])
        queue.drain()
        let before = primary.writes.count
        out.setKeyOLEDsRotated180(true)
        out.setAuxKeyLabels(["Redo", "Undo"])
        queue.drain()
        XCTAssertEqual(primary.writes.count - before, 12, "each key once")
    }

    /// The key display level rides in report 0x20; 0 turns them off.
    func testIntuos4KeyDisplayBrightness() throws {
        let (out, primary, queue) = try output(0x00B9)
        out.setRingLED(index: 0)
        out.setKeyDisplayBrightness(5)
        out.setKeyDisplayBrightness(5)
        out.setKeyDisplayBrightness(0)
        out.setKeyDisplayBrightness(99)
        queue.drain()
        XCTAssertEqual(primary.writes.map { String($0.split(separator: " ")[5]) }, ["1a", "15", "00", "1f"],
                       "unchanged levels aren't resent; levels clamp to 15")

        let (plain, plainIface, q2) = try output(0x00B8)
        plain.setRingLED(index: 0)
        plain.setKeyDisplayBrightness(0)
        q2.drain()
        XCTAssertEqual(plainIface.writes, ["feature 20 04 0a 14 0a 00 00 00 00"], "no key displays: ignored")
    }

    /// Stopping turns the key displays off and keeps the ring's slot.
    func testIntuos4StopDarkensKeyDisplays() throws {
        let (out, primary, queue) = try output(0x00B9)
        out.setRingLED(index: 2)
        out.setAuxKeyLabels(["Undo", "Redo"])
        queue.drain()
        let before = primary.writes.count
        out.stop()
        queue.drain()
        XCTAssertEqual(Array(primary.writes.dropFirst(before)), ["feature 20 06 0a 14 00 00 00 00 00"])

        let (plain, plainIface, q2) = try output(0x00B8)
        plain.setRingLED(index: 0)
        q2.drain()
        let plainBefore = plainIface.writes.count
        plain.stop()
        q2.drain()
        XCTAssertEqual(plainIface.writes.count, plainBefore, "no key displays: nothing sent")
    }

    /// System sleep clears the key displays though their labels still match,
    /// so a restore sends the level and every label again.
    func testIntuos4KeyDisplaysRestoreAfterSleep() throws {
        let (out, primary, queue) = try output(0x00B9)
        out.setAuxKeyLabels(["Undo", "Redo"])
        queue.drain()
        let before = primary.writes.count
        out.restoreKeyDisplays()
        queue.drain()
        let after = Array(primary.writes.dropFirst(before))
        XCTAssertEqual(after.count, 1 + 2 * (1 + 4 + 1), "the LED report, then both keys")
        XCTAssertTrue(after.first?.hasPrefix("feature 20 ") == true, "the level comes first")
    }

    /// A relink addresses the puck, and the resync afterward puts the labels
    /// back even though they were already sent.
    /// The UI shows controls from `offeredControls` while a tablet is
    /// unplugged, so a connected one must fill exactly those slots. The
    /// wireless kit's slot fills only through its receiver, tested below.
    func testControlsFillExactlyTheOfferedSlots() {
        for spec in WacomDeviceRegistry.knownDevices {
            let c = TabletOutput(spec: spec, queue: HIDOutputQueue(label: "test")).controls
            let filled: TabletControls.Kinds = [
                c.ringLED != nil ? .ringLED : [], c.labels != nil ? .labels : [],
                c.displayPanel != nil ? .displayPanel : [], c.quickKeys != nil ? .quickKeys : [],
            ]
            XCTAssertEqual(filled, spec.offeredControls.subtracting(.wirelessKit), spec.name)
        }
    }

    func testTabletWithoutARingGetsNoLEDWrites() throws {
        let (out, primary, queue) = try output(0x0374)  // CTL-4100
        XCTAssertNil(out.controls.ringLED)
        out.setCapableInterface(primary)
        out.setRingLED(index: 1)
        queue.drain()
        XCTAssertEqual(primary.writes, [])
    }

    /// The receiver's own row has no ring; the tablet it relays may.
    func testWirelessReceiverOffersTheRingLED() throws {
        let spec = try XCTUnwrap(WacomDeviceRegistry.spec(for: 0x0084))
        XCTAssertNil(TabletOutput(spec: spec, queue: HIDOutputQueue(label: "test")).controls.ringLED)
        XCTAssertNotNil(
            TabletOutput(spec: spec, queue: HIDOutputQueue(label: "test"), isWirelessReceiver: true).controls.ringLED)
    }

    /// The receiver's LED report also holds its sleep timer: a ring change
    /// keeps what the receiver reports there, and falls back to zeros only
    /// when the read fails.
    func testReceiverLEDKeepsTheSleepTimer() throws {
        let spec = try XCTUnwrap(WacomDeviceRegistry.spec(for: 0x0084))
        let queue = HIDOutputQueue(label: "test")
        let out = TabletOutput(spec: spec, queue: queue, isWirelessReceiver: true)
        let receiver = RecordingHIDInterface()
        receiver.featureReplies = [(kIOReturnSuccess, [0x03, 0x06, 0, 0, 0x01, 0, 0, 0, 0, 0, 0, 0, 0])]
        out.attach(primary: receiver, isBluetooth: false, isWireless: true)
        out.setPairedProductID(0x0028)
        out.setRingLED(index: 2)
        out.setRingLED(index: 3)
        queue.drain()
        XCTAssertEqual(receiver.log, [
            "get feature 03", "feature 03 06 00 00 02 00 00 00 00 00 00 00 00",
            "get feature 03", "feature 03 00 00 00 03 00 00 00 00 00 00 00 00",
        ])
    }

    /// The sleep timer keeps the receiver's LED byte, isn't resent unchanged,
    /// and stays put when the ring changes afterward.
    func testReceiverSleepTimer() throws {
        let spec = try XCTUnwrap(WacomDeviceRegistry.spec(for: 0x0084))
        let queue = HIDOutputQueue(label: "test")
        let out = TabletOutput(spec: spec, queue: queue, isWirelessReceiver: true)
        let receiver = RecordingHIDInterface()
        let idle: (IOReturn, [UInt8]) = (kIOReturnSuccess, [0x03, 0, 0, 0, 0x02, 0, 0, 0, 0, 0, 0, 0, 0])
        receiver.featureReplies = [idle, idle]
        out.attach(primary: receiver, isBluetooth: false, isWireless: true)
        out.setPairedProductID(0x0028)
        XCTAssertNotNil(out.controls.wirelessKit)
        out.setSleepMinutes(10)
        out.setSleepMinutes(10)
        out.setRingLED(index: 1)
        queue.drain()
        XCTAssertEqual(receiver.log, [
            "get feature 03", "feature 03 02 00 00 02 00 00 00 00 00 00 00 00",
            "get feature 03", "feature 03 02 00 00 01 00 00 00 00 00 00 00 00",
        ])
    }

    func testReceiverSleepStepsRoundToFiveMinutes() {
        XCTAssertEqual([0, -5, 1, 5, 7, 8, 10, 30, 60, 2000].map(TabletOutput.receiverSleepSteps(minutes:)),
                       [0, 0, 1, 1, 1, 2, 2, 6, 12, 255])
    }

    /// The kit's settings live on its receiver: an Intuos5 offers them as a
    /// model, but has none while on USB.
    func testWirelessKitOnlyThroughTheReceiver() throws {
        let i5 = try XCTUnwrap(WacomDeviceRegistry.spec(for: 0x0028))
        XCTAssertTrue(i5.offeredControls.contains(.wirelessKit))
        XCTAssertNil(TabletOutput(spec: i5, queue: HIDOutputQueue(label: "test")).controls.wirelessKit)
        XCTAssertFalse(try XCTUnwrap(WacomDeviceRegistry.spec(for: 0x0358)).offeredControls.contains(.wirelessKit))
    }

    func testRelinkAndResync() throws {
        let spec = TabletSpec(
            productID: 0x5203, name: "Quick Keys receiver", format: .xencelabs, maxX: 0, maxY: 0,
            maxPressure: 8191, buttonCount: 8, hasTouchRing: true, hasMechanicalDial: true,
            hasEraser: false, hasTilt: false, seizeUSB: false)
        let queue = HIDOutputQueue(label: "test")
        let out = TabletOutput(spec: spec, queue: queue)
        let tunnel = interface(productID: 0x5203, usagePage: 0xFF0A)
        out.attach(primary: tunnel, isBluetooth: false, isWireless: false)
        let identity: [UInt8] = [1, 2, 3, 4, 5, 6]
        let result = expectation(description: "relink result")
        out.relink(identity: identity) { ret in
            XCTAssertEqual(ret, kIOReturnSuccess)
            result.fulfill()
        }
        wait(for: [result], timeout: 1)
        XCTAssertEqual(tunnel.writes.first, "output 02 b0 04 00 00 00 00 00 00 00 01 02 03 04 05 06")

        out.setRingModeLabel("Zoom")
        queue.drain()
        let before = tunnel.writes.count
        out.setRingModeLabel("Zoom")
        queue.drain()
        XCTAssertEqual(tunnel.writes.count, before, "an unchanged label isn't resent")
        out.resyncAfterRelink()
        queue.drain()
        XCTAssertGreaterThan(tunnel.writes.count, before + 3, "polls, the LED, and the label again")
        out.stop()
    }
}
