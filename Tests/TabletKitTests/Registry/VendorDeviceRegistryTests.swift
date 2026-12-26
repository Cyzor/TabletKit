// TabletKit — HID decoder layer for drawing tablets
// SPDX-FileCopyrightText: 2026 TabletKit contributors
// SPDX-License-Identifier: MPL-2.0
//
// Tests the `VendorDeviceRegistry` lookup surface and a handful of well-known
// imported entries (Huion H1060P, Xencelabs Pen Tablet Medium).  These act
// as canaries: if a future OTD-snapshot re-import accidentally drops one of
// these flagship products, a test breaks here before users notice.

import XCTest
@testable import TabletKit

final class VendorDeviceRegistryTests: XCTestCase {

    // MARK: - VendorDeviceProfile shape

    func testLPIDerivedWhenAllDimensionsPresent() {
        // Xencelabs Medium: 52324 / 261.62 mm × 25.4 ≈ 5079.6 LPI (matches the
        // published 5080 LPI sensor spec to within rounding).
        let profile = VendorDeviceProfile(
            vendor: "Xencelabs", vendorID: 0x28BD, productID: 0x5201,
            productName: "Pen Tablet Medium",
            activeWidthMM: 261.62, activeHeightMM: 148,
            maxX: 52324, maxY: 29600,
            maxPressure: 8191)
        guard let lpi = profile.lpi else {
            return XCTFail("LPI should derive when all four dimensions present")
        }
        XCTAssertEqual(lpi.x, 5080, accuracy: 1)
        XCTAssertEqual(lpi.y, 5080, accuracy: 1)
    }

    func testLPINilWhenAnyDimensionMissing() {
        let profile = VendorDeviceProfile(
            vendor: "Huion", vendorID: 0x256C, productID: 0x0001,
            productName: "Test",
            activeWidthMM: 100, activeHeightMM: nil,
            maxX: 50000, maxY: 30000)
        XCTAssertNil(profile.lpi)
    }

    // MARK: - Registry lookup

    func testEmptyLookupForUnknownPID() {
        XCTAssertTrue(VendorDeviceRegistry.profiles(forVendorID: 0xFFFF, productID: 0xFFFF).isEmpty)
    }

    func testHuionLookupReturnsAtLeastOneProfile() {
        // PID 0x0064 = Huion H1060P in the OTD snapshot. Other products,
        // Gaomon's among them, share the PID, so assert "at least one".
        let profiles = VendorDeviceRegistry.profiles(forVendorID: 0x256C, productID: 0x0064)
        XCTAssertGreaterThan(profiles.count, 0,
                             "Huion H1060P (0x256C/0x0064) should be present in the imported registry")
        XCTAssertTrue(profiles.contains { $0.productName == "Huion H1060P" })
    }

    func testXencelabsMediumPresent() {
        // Xencelabs Pen Tablet Medium: VID 10429 (0x28BD), PID 20993 (0x5201).
        let profiles = VendorDeviceRegistry.profiles(forVendorID: 0x28BD, productID: 0x5201)
        XCTAssertFalse(profiles.isEmpty, "Xencelabs Pen Tablet Medium should be present")
        guard let medium = profiles.first else { return }
        XCTAssertEqual(medium.vendor, "Xencelabs")
        XCTAssertTrue(medium.productName.lowercased().contains("medium"),
                      "Expected 'medium' in product name, got '\(medium.productName)'")
        XCTAssertEqual(medium.maxPressure, 8191)
    }

    func testVendorFilterReturnsOnlyMatchingBrand() {
        let huion = VendorDeviceRegistry.profiles(forVendor: "Huion")
        XCTAssertGreaterThan(huion.count, 50, "OTD snapshot should yield many Huion entries")
        XCTAssertTrue(huion.allSatisfy { $0.vendor == "Huion" })
    }

    /// A tablet's answer is its code and usually a date; a near miss names nothing.
    func testFirmwareCodeNamesOneProduct() {
        func name(_ answer: String) -> String? {
            VendorDeviceRegistry.profile(forVendorID: 0x256C, productID: 0x0064, firmwareName: answer)?.productName
        }
        XCTAssertEqual(name("OEM02_T183_190522"), "Gaomon M6")
        XCTAssertEqual(name("GM001_T223_210101"), "Gaomon M6", "a product can have two codes")
        XCTAssertNil(name("OEM02_T18_190522"))
        XCTAssertNil(name("OEM02_T1833_190522"))
    }

    func testAllImportedEntriesHaveNonEmptyProductName() {
        for profile in VendorDeviceRegistry.knownDevices {
            XCTAssertFalse(profile.productName.isEmpty,
                           "Profile with vid=0x\(String(profile.vendorID, radix: 16)) "
                           + "pid=0x\(String(profile.productID, radix: 16)) has empty name")
        }
    }

    func testAllImportedEntriesHaveRecognizedVendor() {
        let expected: Set<String> = ["Huion", "Gaomon", "XP-Pen", "UGEE", "Parblo", "Xencelabs"]
        let vendors = Set(VendorDeviceRegistry.knownDevices.map(\.vendor))
        XCTAssertEqual(vendors, expected,
                       "Unexpected vendor set: \(vendors). "
                       + "Re-import via tools/import-vendor-configs.py with --vendors Huion XP-Pen Gaomon UGEE Parblo.")
    }

    // MARK: - Huion same-PID-many-products invariant

    /// The whole point of returning `[Profile]` instead of `Profile?` is to
    /// surface Huion's PID-collision case to the caller.  This test verifies
    /// the snapshot contains at least one such collision — if it ever drops
    /// to zero, the array-returning API is overkill and the test reminds us.
    func testAtLeastOneHuionPIDCollisionExists() {
        let huion = VendorDeviceRegistry.profiles(forVendor: "Huion")
        var counts: [Int: Int] = [:]
        for profile in huion {
            counts[profile.productID, default: 0] += 1
        }
        let collisions = counts.filter { $0.value > 1 }
        XCTAssertFalse(collisions.isEmpty,
                       "Expected at least one Huion PID shared by multiple products "
                       + "(the OTD snapshot reliably has these).  If this test breaks, "
                       + "consider whether `profiles(forVendorID:productID:)` should "
                       + "still return an array.")
    }

    // MARK: - Drivable allowlist

    /// Only the confirmed Xencelabs PIDs are drivable; everything else stays
    /// recognition-only until its decoder lands.
    func testDrivableProfileCoversExactlyTheXencelabsDevices() {
        XCTAssertEqual(
            VendorDeviceRegistry.drivableProfile(forVendorID: 0x28BD, productID: 0x5201)?
                .productName,
            "Xencelabs Pen Tablet Medium")
        XCTAssertEqual(
            VendorDeviceRegistry.drivableProfile(forVendorID: 0x28BD, productID: 0x5204)?
                .productName,
            "Xencelabs Pen Tablet Small")
        // Quick Keys is drivable as an aux-only device (no pen digitizer).
        let puck = VendorDeviceRegistry.drivableProfile(forVendorID: 0x28BD, productID: 0x5202)
        XCTAssertEqual(puck?.productName, "Xencelabs Quick Keys")
        XCTAssertNil(puck?.maxX)
        XCTAssertEqual(puck?.auxButtonCount, 9)
        // Wireless dongle relays an already-paired puck's reports
        // transparently (confirmed 2026-07-06), so it's drivable the same
        // way as the puck itself: aux-only, no pen digitizer.
        let dongle = VendorDeviceRegistry.drivableProfile(forVendorID: 0x28BD, productID: 0x5203)
        XCTAssertEqual(dongle?.productName, "Xencelabs Dongle")
        XCTAssertNil(dongle?.maxX)
        XCTAssertEqual(dongle?.auxButtonCount, 9)
        // Recognition-only vendors are not drivable.
        XCTAssertNil(VendorDeviceRegistry.drivableProfile(forVendorID: 0x256C, productID: 0x0064))
    }

    /// Pen Display 16 (0x520B), added 2026-07-17 from the pinned libwacom
    /// snapshot. Coordinate maxima are an extrapolation from the 24's
    /// confirmed density, not a capture — this test only pins the values we
    /// actually wrote, so a future real capture correcting them will fail
    /// this assertion loudly rather than silently.
    func testPenDisplay16IsDrivableWithEstimatedCoordinates() {
        let profile = VendorDeviceRegistry.drivableProfile(forVendorID: 0x28BD, productID: 0x520B)
        XCTAssertEqual(profile?.productName, "Xencelabs Pen Display 16")
        XCTAssertEqual(profile?.maxX, 68577)
        XCTAssertEqual(profile?.maxY, 38669)
        XCTAssertEqual(profile?.activeWidthMM, 344)
        XCTAssertEqual(profile?.activeHeightMM, 194)
        XCTAssertTrue(profile?.isPenDisplay == true)
    }

    /// Second product IDs for both Pen Displays carry their values; the
    /// Medium v2 pair carries published figures. None has a capture yet.
    func testUncapturedXencelabsRowsAreDrivable() throws {
        func spec(_ productID: Int) throws -> TabletSpec {
            try XCTUnwrap(VendorDeviceRegistry.drivableSpec(forVendorID: 0x28BD, productID: productID))
        }
        for (sibling, original) in [(0x520A, 0x520D), (0x520C, 0x520B)] {
            let (a, b) = (try spec(sibling), try spec(original))
            XCTAssertEqual(a.name, b.name)
            XCTAssertEqual(a.maxX, b.maxX)
            XCTAssertEqual(a.maxY, b.maxY)
            XCTAssertEqual(a.activeWidthMM, b.activeWidthMM)
            XCTAssertTrue(a.isPenDisplay)
        }
        for (productID, name) in [(0x5211, "Xencelabs Pen Tablet Medium v2"), (0x5214, "Xencelabs Pen Tablet Medium SE v2")] {
            let v2 = try spec(productID)
            XCTAssertEqual(v2.name, name)
            XCTAssertEqual(v2.format, .xencelabs)
            XCTAssertEqual(v2.maxX, 52324)
            XCTAssertEqual(v2.maxY, 29600)
            XCTAssertEqual(v2.bezelButtonCount, 3)
            XCTAssertFalse(v2.isPenDisplay)
            XCTAssertTrue(VendorDeviceRegistry.asksTabletForSize(vendorID: 0x28BD, productID: productID))
        }
        XCTAssertFalse(VendorDeviceRegistry.asksTabletForSize(vendorID: 0x28BD, productID: 0x5201))
    }

    /// A reported size replaces the row's only when it's close to the row's
    /// active area and says its resolution.
    func testReportedSizeMustFitTheRow() throws {
        func answer(maxX: Int, maxY: Int, lpi: Int) -> UCLogicTabletInfo? {
            UCLogicTabletInfo(ugeeDescriptor100: [
                0x0E, 0x03, UInt8(maxX & 0xFF), UInt8(maxX >> 8), UInt8(maxY & 0xFF), UInt8(maxY >> 8),
                0x00, 0x00, 0xFF, 0x1F, UInt8(lpi & 0xFF), UInt8(lpi >> 8)])
        }
        func maxX(_ reported: UCLogicTabletInfo?) -> Int? {
            VendorDeviceRegistry.drivableSpec(forVendorID: 0x28BD, productID: 0x5211, reportedSize: reported)?.maxX
        }
        // Close to the row's 52324, but not equal, so each shows which was used.
        XCTAssertEqual(maxX(answer(maxX: 52400, maxY: 29640, lpi: 5080)), 52400)
        XCTAssertEqual(maxX(answer(maxX: 52400, maxY: 29640, lpi: 0)), 52324, "no resolution")
        XCTAssertEqual(maxX(answer(maxX: 35600, maxY: 20200, lpi: 5080)), 52324, "a Small's size")
        XCTAssertEqual(maxX(nil), 52324)
    }

    // MARK: - transportPriority

    func testWiredPuckOutranksWirelessDongle() {
        let wired = VendorDeviceRegistry.transportPriority(forRawProductID: 0x5202)
        let dongle = VendorDeviceRegistry.transportPriority(forRawProductID: 0x5203)
        XCTAssertGreaterThan(wired, dongle)
    }

    func testDisplayRelayedSharesWirelessDonglePriority() {
        let dongle = VendorDeviceRegistry.transportPriority(forRawProductID: 0x5203)
        let relayed = VendorDeviceRegistry.transportPriority(forRawProductID: 0x520D)
        XCTAssertEqual(dongle, relayed)
    }

    func testUnrankedRawProductIDReturnsZero() {
        XCTAssertEqual(VendorDeviceRegistry.transportPriority(forRawProductID: 0x0316), 0)
    }

    func testWacomUSBOutranksItsBluetoothSibling() {
        // PTK-870 (Intuos Pro L gen 3): 0x03F9 USB, 0x03FA Bluetooth.
        let usb = VendorDeviceRegistry.transportPriority(forRawProductID: 0x03F9)
        let bluetooth = VendorDeviceRegistry.transportPriority(forRawProductID: 0x03FA)
        XCTAssertGreaterThan(usb, bluetooth)
    }

    func testWacomRFDongleRanksBelowUSB() {
        // ACK-40401 relaying a PTH-850 (Intuos5 L, 0x0028 USB).
        let usb = VendorDeviceRegistry.transportPriority(forRawProductID: 0x0028)
        let dongle = VendorDeviceRegistry.transportPriority(forRawProductID: 0x0084)
        XCTAssertLessThan(dongle, usb)
    }

    func testWacomCanonicalUSBPIDStaysAtDefaultPriority() {
        // The canonical PID itself is not a key in canonicalPIDMap, so it
        // must fall through to the unranked default rather than being
        // treated as if it were its own Bluetooth variant.
        XCTAssertEqual(VendorDeviceRegistry.transportPriority(forRawProductID: 0x03F9), 0)
    }

    func testAllWacomCanonicalPIDMapKeysRankBelowDefault() {
        for (btPID, usbPID) in WacomDeviceRegistry.canonicalPIDMap {
            let btPriority = VendorDeviceRegistry.transportPriority(forRawProductID: btPID)
            let usbPriority = VendorDeviceRegistry.transportPriority(forRawProductID: usbPID)
            XCTAssertLessThan(
                btPriority, usbPriority,
                "0x\(String(btPID, radix: 16)) should rank below its canonical 0x\(String(usbPID, radix: 16))")
        }
    }
}
