// TabletKit — HID decoder layer for drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import TabletKit

/// Pins each family default to the behavior it replaced.
final class TabletQuirksTests: XCTestCase {

    func testFamilyDefaults() {
        let v2 = TabletQuirks.defaults(for: .intuosV2)
        XCTAssertTrue(v2.inputModeWriteOverUSB)
        XCTAssertFalse(v2.initOverBluetooth)
        XCTAssertFalse(v2.initNeedsDeclaringInterface)

        let v3 = TabletQuirks.defaults(for: .intuosV3)
        XCTAssertTrue(v3.initOverBluetooth)
        XCTAssertTrue(v3.initNeedsDeclaringInterface)
        XCTAssertEqual(v3.usbIdleReport?.reportID, 0x06)
        XCTAssertEqual(v3.usbIdleReport?.liveReportIDs, [0x1E, 0x1B])
        XCTAssertEqual(v3.usbIdleReport?.timeout, 5)

        for format in [ReportFormat.intuosV1, .bamboo] {
            XCTAssertTrue(TabletQuirks.defaults(for: format).initNeedsDeclaringInterface)
        }

        let xl = TabletQuirks.defaults(for: .xencelabs)
        XCTAssertFalse(xl.answersSerialQuery)
        XCTAssertTrue(xl.reinitOnReenumeration)

        let graphire = TabletQuirks.defaults(for: .graphire)
        XCTAssertEqual(graphire.usbIdleReport?.reportID, 0x01)
        XCTAssertEqual(graphire.usbIdleReport?.liveReportIDs, [0x02])
        XCTAssertNotNil(WacomDeviceRegistry.spec(for: 0x0013)?.quirks.usbIdleReport)

        XCTAssertTrue(TabletQuirks.defaults(for: .cintiqV1).seizesTouchSensor)
        XCTAssertEqual(TabletQuirks.defaults(for: .intuos3), TabletQuirks())
    }

    /// The wireless kit's receiver answers report 0x03 with its settings, so
    /// it's never read as a serial; the tablets it relays still are.
    func testWirelessKitReceiverSkipsTheSerialQuery() {
        XCTAssertEqual(WacomDeviceRegistry.spec(for: 0x0084)?.quirks.answersSerialQuery, false)
        XCTAssertEqual(WacomDeviceRegistry.spec(for: 0x0028)?.quirks.answersSerialQuery, true)
    }

    /// The One S and M send real pen data in report 0x06; only the three
    /// USB rows the driver exempted before quirks existed are exempt. The
    /// CTK models send report 0x1E and keep the rule.
    func testWacomOneRowsHaveNoIdleReport() {
        for pid in [0x0100, 0x0102, 0x0104] {
            XCTAssertNil(WacomDeviceRegistry.spec(for: pid)?.quirks.usbIdleReport, "0x\(String(pid, radix: 16))")
        }
        XCTAssertNotNil(WacomDeviceRegistry.spec(for: 0x0105)?.quirks.usbIdleReport)
        XCTAssertNotNil(WacomDeviceRegistry.spec(for: 0x03F9)?.quirks.usbIdleReport)  // PTK-870
        XCTAssertNotNil(WacomDeviceRegistry.spec(for: 0x0109)?.quirks.usbIdleReport)  // CTK-4120
        XCTAssertNotNil(WacomDeviceRegistry.spec(for: 0x010A)?.quirks.usbIdleReport)  // CTK-6120
    }

    /// Both Cintiq 16 rows share the Intuos Pro gen 3 format, but keep the
    /// restore; the rest of that family stays in its mode.
    func testMouseModeRestore() {
        for pid in [0x03E6, 0x03EE, 0x0390] {  // DTK-168, DTK-168E, Cintiq 16 (2018)
            XCTAssertEqual(WacomDeviceRegistry.spec(for: pid)?.mouseModeRestore, [0x02, 0x01], "0x\(String(pid, radix: 16))")
        }
        for pid in [0x03F9, 0x03F0, 0x0109, 0x010A] {  // PTK-870, Movink 13, CTK-4120, CTK-6120
            XCTAssertNil(WacomDeviceRegistry.spec(for: pid)?.mouseModeRestore, "0x\(String(pid, radix: 16))")
        }
    }

    func testOverrideKeepsOtherDefaults() {
        let spec = TabletSpec(
            productID: 1, name: "t", format: .intuosV3, maxX: 1, maxY: 1, maxPressure: 1,
            buttonCount: 0, hasTouchRing: false, hasEraser: false, seizeUSB: false)
        let changed = spec.withQuirks { $0.usbIdleReport = nil }
        XCTAssertNil(changed.quirks.usbIdleReport)
        XCTAssertTrue(changed.quirks.initOverBluetooth)
    }
}
