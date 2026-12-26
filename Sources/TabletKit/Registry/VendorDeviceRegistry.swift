// TabletKit — HID decoder layer for drawing tablets
// SPDX-FileCopyrightText: 2026 TabletKit contributors
// SPDX-License-Identifier: MPL-2.0
//
// Vendor-neutral recognition registry for non-Wacom tablets.
//
// Most entries come from OpenTabletDriver and live in
// OpenTabletDriverDevices.swift, under that project's license. They only name
// a device, so the app can offer a log capture instead of "unknown device".
// The hand-maintained `drivableProfile(forVendorID:productID:)` below marks
// the devices MockTab can drive.
//
// Lookup semantics: `profiles(forVendorID:productID:)` returns an *array*
// because the Huion line in particular packs dozens of distinct products
// behind the same (VID, PID) and discriminates only by USB string descriptor
// #201. `profile(forVendorID:productID:firmwareName:)` singles out one product
// from that answer.

import Foundation

public enum VendorDeviceRegistry: Sendable {

    // MARK: - Lookup

    /// All profiles matching the given USB Vendor/Product ID pair.  Returns
    /// an empty array when nothing matches.  Multiple results are normal for
    /// Huion (PID collisions across product families).
    public static func profiles(forVendorID vendorID: Int, productID: Int) -> [VendorDeviceProfile] {
        knownDevices.filter { $0.vendorID == vendorID && $0.productID == productID }
    }

    /// All profiles for a given vendor brand (case-sensitive — matches the
    /// `vendor` strings in the list: "Huion", "Gaomon", "XP-Pen", "UGEE", "Parblo", and "Xencelabs").
    public static func profiles(forVendor vendor: String) -> [VendorDeviceProfile] {
        knownDevices.filter { $0.vendor == vendor }
    }

    /// A profile matching a product ID alone, regardless of vendor ID.
    /// Useful when a caller has a canonical productID but can't reliably
    /// obtain the matching vendor ID (e.g. UI code reading a device context
    /// mid-connect). No PID collides across vendors here; if one ever does,
    /// this returns the first match.
    public static func profile(forProductID productID: Int) -> VendorDeviceProfile? {
        knownDevices.first { $0.productID == productID }
    }

    /// The profile for a non-Wacom device MockTab can actually *drive* (a
    /// decoder exists and the init handshake is known), or nil when the device
    /// is recognition-only.
    ///
    /// A hand-maintained allowlist, not a flag on the generated entries,
    /// which are regenerated wholesale: drivability depends on decoder
    /// coverage, not on the imported data.
    ///
    /// Covers the Xencelabs Pen Tablet Medium (0x5201), Small (0x5204), and
    /// Medium v2 (0x5211; 0x5214 for the SE); the Pen Display 24 (0x520D,
    /// 0x520A) and 16 (0x520B, 0x520C); and the Quick Keys (0x5202) and its
    /// dongle (0x5203), all through `XencelabsDecoder`. Captures confirm the
    /// layout on the Pen Display 24, Pen Tablet Medium, and Quick Keys; the
    /// others presumably share their firmware family. The dongle relays an
    /// already-paired puck's frames byte for byte, so it needs no decode path
    /// of its own; pairing stays the Xencelabs driver's job. Huion and XP-Pen
    /// entries need string-descriptor matching before they can join.
    public static func drivableProfile(
        forVendorID vendorID: Int, productID: Int
    ) -> VendorDeviceProfile? {
        guard vendorID == 0x28BD,
            [0x5201, 0x5202, 0x5203, 0x5204, 0x520A, 0x520B, 0x520C, 0x520D, 0x5211, 0x5214]
                .contains(productID)
        else {
            return nil
        }
        return profiles(forVendorID: vendorID, productID: productID).first
    }

    /// The spec a drivable device runs with, built from its
    /// ``drivableProfile(forVendorID:productID:)``, or nil when the device is
    /// recognition-only. Available whether or not the device is connected.
    ///
    /// A profile with no coordinate range is an aux-only device, the Quick
    /// Keys, whose dial is a bare encoder like the PTK-x70's. Only it gets a
    /// ring: the pen tablets and displays have no keys or ring of their own.
    public static func drivableSpec(forVendorID vendorID: Int, productID: Int) -> TabletSpec? {
        drivableSpec(forVendorID: vendorID, productID: productID, reportedSize: nil)
    }

    /// Whether the session asks a drivable device for its size at connect:
    /// tablets with no capture yet, whose rows hold published figures. As
    /// UGEE OEM hardware, they should answer string descriptor 100.
    package static func asksTabletForSize(vendorID: Int, productID: Int) -> Bool {
        vendorID == 0x28BD && (productID == 0x5211 || productID == 0x5214)
    }

    /// ``drivableSpec(forVendorID:productID:)`` with the coordinate range,
    /// pressure levels, and size the tablet reported, when the answer fits
    /// the row: positive ranges, and an active area within a fifth of the
    /// row's, so a garbled answer can't misplace the pen. Otherwise the
    /// row's values.
    package static func drivableSpec(
        forVendorID vendorID: Int, productID: Int, reportedSize: UCLogicTabletInfo?
    ) -> TabletSpec? {
        guard let profile = drivableProfile(forVendorID: vendorID, productID: productID) else {
            return nil
        }
        let isAuxOnly = profile.maxX == nil
        let reported = reportedSize.flatMap { fits($0, profile) ? $0 : nil }
        return TabletSpec(
            productID: productID,
            name: profile.productName,
            format: .xencelabs,
            maxX: reported?.maxX ?? profile.maxX ?? 0,
            maxY: reported?.maxY ?? profile.maxY ?? 0,
            maxPressure: reported?.maxPressure ?? profile.maxPressure ?? 8191,
            buttonCount: profile.auxButtonCount ?? 0,
            bezelButtonCount: profile.bezelButtonCount ?? 0,
            hasTouchRing: isAuxOnly, hasMechanicalDial: isAuxOnly,
            hasEraser: !isAuxOnly, hasTilt: !isAuxOnly,
            tiltMaxDegrees: isAuxOnly ? nil : ReportFormat.xencelabs.tiltMaxDegrees,
            isPenDisplay: profile.isPenDisplay,
            seizeUSB: false,
            // Tablet-mode setup; see `XencelabsDecoder`.
            initSteps: [.outputReport([0x02, 0xB0, 0x04])],
            confidence: .experimental,
            activeWidthMM: reported?.activeWidthMM ?? profile.activeWidthMM,
            activeHeightMM: reported?.activeHeightMM ?? profile.activeHeightMM)
    }

    private static func fits(_ answer: UCLogicTabletInfo, _ profile: VendorDeviceProfile) -> Bool {
        guard answer.maxX > 0, answer.maxY > 0, answer.maxPressure > 0,
            let width = answer.activeWidthMM, let height = answer.activeHeightMM,
            let rowWidth = profile.activeWidthMM, let rowHeight = profile.activeHeightMM
        else { return false }
        return abs(width / rowWidth - 1) <= 0.2 && abs(height / rowHeight - 1) <= 0.2
    }

    /// If `productID` has a companion peripheral (per its profile's
    /// `companions` list) that's also present in `connectedProductIDs`,
    /// returns that companion's PID. Runtime-resolved rather than a static
    /// ownership record: a puck/dongle only gets folded into its tablet's
    /// settings UI while both are actually connected, so unplugging the
    /// tablet (or using the puck standalone with no paired tablet) leaves
    /// the puck free to show its own window again. Returns the first
    /// matching companion; this hardware family never has more than one.
    public static func connectedCompanion(
        forProductID productID: Int, connectedProductIDs: [Int]
    ) -> Int? {
        guard let companions = profile(forProductID: productID)?.companions,
            !companions.isEmpty
        else { return nil }
        return connectedProductIDs.first { companions.contains($0) }
    }

    /// True if `productID` is itself claimed as a companion by some other
    /// currently-connected device — i.e. it should be folded into that
    /// device's settings UI rather than getting a window of its own.
    public static func isConnectedCompanion(
        productID: Int, connectedProductIDs: [Int]
    ) -> Bool {
        connectedCompanionOwner(forProductID: productID, connectedProductIDs: connectedProductIDs) != nil
    }

    /// The PID of the currently-connected device that claims `productID` as
    /// a companion, or nil if `productID` isn't a claimed companion right
    /// now. Lets call sites (menu builders, window-open routing) redirect a
    /// companion PID to its owner instead of just suppressing it.
    public static func connectedCompanionOwner(
        forProductID productID: Int, connectedProductIDs: [Int]
    ) -> Int? {
        connectedProductIDs.first { ownerPID in
            guard ownerPID != productID else { return false }
            return profile(forProductID: ownerPID)?.companions.contains(productID) == true
        }
    }

    /// Canonical product ID for multi-transport accessories, mirroring
    /// `WacomDeviceRegistry.canonicalProductID(for:)`: the Xencelabs Quick
    /// Keys wireless dongle (0x5203) is the wired puck (0x5202) reached over
    /// a different transport, so both fold into one identity — one settings
    /// namespace, one window, one device row. Unmapped PIDs return
    /// unchanged. Only PIDs unique to a single vendor across the catalog may
    /// be mapped here, since callers don't always know the vendor. The
    /// driver layer must keep the raw PID: relay handling (relink handshake,
    /// address-suffixed writes) is transport-specific.
    public static func canonicalProductID(for productID: Int) -> Int {
        productID == 0x5203 ? 0x5202 : productID
    }

    /// Transport priority among simultaneously-connected raw PIDs that fold
    /// to the same `canonicalProductID`. Higher wins. Unranked PIDs return 0,
    /// so a lone connection is always installed and promoted regardless of
    /// what this returns — a rank only matters when two slots are live at
    /// once, which is the case this exists for.
    ///
    /// Xencelabs Quick Keys: USB wins, so a wired puck owns the context over
    /// the dongle. 0x520D is the Pen Display carrying the dongle's traffic,
    /// so it ranks with the dongle; the two shouldn't compete, but the order
    /// stays decidable.
    ///
    /// Wacom Bluetooth and dongle PIDs (keys of
    /// `WacomDeviceRegistry.canonicalPIDMap`) rank below their USB PID: USB
    /// has been more reliable on every axis traced (init timing, proximity
    /// signal, tool announcements). Without a rank, a Bluetooth-then-USB
    /// hotplug picked a slot by dictionary order.
    ///
    /// The Wacom ACK-40401 RF dongle (0x0084) ranks with them. It has no
    /// canonical-PID entry because its paired tablet is only known at
    /// runtime, but it joins that tablet's slots all the same.
    public static func transportPriority(forRawProductID rawProductID: Int) -> Int {
        switch rawProductID {
        case 0x5202: return 2  // wired puck
        case 0x5203, 0x520D: return 1  // wireless dongle / display-relayed
        case 0x0084: return -1  // Wacom ACK-40401 RF dongle
        default:
            // A Wacom BT/dongle-variant PID ranks below its canonical USB
            // sibling; the canonical PID itself (and anything not in the
            // map at all) stays at the 0 default.
            return WacomDeviceRegistry.canonicalPIDMap[rawProductID] != nil ? -1 : 0
        }
    }

    // MARK: - Registry

    /// Every listed device: those from OpenTabletDriver, then the ones below.
    public static let knownDevices: [VendorDeviceProfile] = openTabletDriverDevices + [
        // Hand-added, not from OpenTabletDriver. Corner sweeps of the raw HID
        // stream clamp at 105000 × 59000: isotropic, ~200 units/mm, consistent
        // with 5080 lpi over the 527.04 × 296.46 mm area. X exceeds 16 bits
        // (see XencelabsDecoder). The report-7 descriptor's maxima are
        // meaningless; that collection never carries data. maxPressure per
        // spec (8192 levels); hard pressure reaches about 6.4k.
        // penButtonCount covers the 3-button pen. auxButtonCount is nil: the
        // Quick Keys keys belong to the puck/dongle companion (see
        // `companions` below). The display's own 3 capacitive buttons
        // (bezelButtonCount) arrive in the same 0xF0 aux frame as the puck's
        // keys, bits 0-2, and `TabletInput` moves them to the bezel slots.
        // Probably covers the Pen Display 24+ (2025) too: a curated catalog
        // lists both under model LPH2412U-A, the plus adding host-side color
        // software. A 24+ with its own PID would be the signal to revisit.
        VendorDeviceProfile(
            vendor: "Xencelabs",
            vendorID: 0x28BD, productID: 0x520D,
            productName: "Xencelabs Pen Display",
            // Xencelabs' published active area, 527.04 x 296.46 mm, 16:9.
            activeWidthMM: 527.04, activeHeightMM: 296.46,
            maxX: 105000, maxY: 59000,
            maxPressure: 8191,
            penButtonCount: 3, auxButtonCount: nil, bezelButtonCount: 3,
            isPenDisplay: true,
            companions: [0x5202, 0x5203]),

        // A second product ID for the Pen Display 24, with the same values.
        // No capture yet. The dongle relay stays with 0x520D until this ID
        // is seen relaying (`XencelabsRelayWatcher.relayProductIDs`).
        VendorDeviceProfile(
            vendor: "Xencelabs",
            vendorID: 0x28BD, productID: 0x520A,
            productName: "Xencelabs Pen Display",
            activeWidthMM: 527.04, activeHeightMM: 296.46,
            maxX: 105000, maxY: 59000,
            maxPressure: 8191,
            penButtonCount: 3, auxButtonCount: nil, bezelButtonCount: 3,
            isPenDisplay: true,
            companions: [0x5202, 0x5203]),

        // Hand-added from libwacom
        // (`upstream/libwacom/data/xencelabs-pen-display-16.tablet`, model
        // LPH1612U-A), which confirms the PID and dimensions. maxX/maxY apply
        // the 24's density (~199.32 units/mm) to 344x194mm: a strong
        // estimate until a capture. bezelButtonCount and companions mirror
        // the 24's, unverified.
        //
        // A descriptor dump (linuxwacom/wacom-hid-descriptors#618) confirms
        // the PID and vendor page but gives no usable maxima: its report-7
        // values (22352 x 13970) belong to the collection that never carries
        // data, and the 0xFF0A report is opaque.
        VendorDeviceProfile(
            vendor: "Xencelabs",
            vendorID: 0x28BD, productID: 0x520B,
            productName: "Xencelabs Pen Display 16",
            activeWidthMM: 344, activeHeightMM: 194,
            maxX: 68577, maxY: 38669,
            maxPressure: 8191,
            penButtonCount: 3, auxButtonCount: nil, bezelButtonCount: 3,
            isPenDisplay: true,
            companions: [0x5202, 0x5203]),

        // A second product ID for the Pen Display 16, with the same values.
        // No capture yet.
        VendorDeviceProfile(
            vendor: "Xencelabs",
            vendorID: 0x28BD, productID: 0x520C,
            productName: "Xencelabs Pen Display 16",
            activeWidthMM: 344, activeHeightMM: 194,
            maxX: 68577, maxY: 38669,
            maxPressure: 8191,
            penButtonCount: 3, auxButtonCount: nil, bezelButtonCount: 3,
            isPenDisplay: true,
            companions: [0x5202, 0x5203]),

        // Hand-added from OpenTabletDriver's configs (XenceLabs/Pen Tablet
        // Medium.json, Pen Tablet Small.json). A Medium's capture confirms its
        // layout, Y range, pressure levels, and three buttons. The rest is a
        // strong estimate, like the Pen Display 16 above, because:
        //
        // 1. Both land on exactly 200 units/mm (52324/261.62 and 29600/148;
        //    35600/178 and 20200/101), the family's density.
        // 2. OTD gives them `XenceLabsReportParser`, the displays' parser.
        // 3. OTD's init string is 0x02 0xB0 0x04, the family's tablet-mode init.
        //
        // The three onboard buttons are bezel buttons, following the Pen
        // Display 24. auxButtonCount is nil: the express
        // keys belong to the puck/dongle companion (see `companions` below).
        VendorDeviceProfile(
            vendor: "Xencelabs",
            vendorID: 0x28BD, productID: 0x5201,
            productName: "Xencelabs Pen Tablet Medium",
            activeWidthMM: 261.62, activeHeightMM: 148,
            maxX: 52324, maxY: 29600,
            maxPressure: 8191,
            penButtonCount: 3, auxButtonCount: nil, bezelButtonCount: 3,
            companions: [0x5202, 0x5203]),

        VendorDeviceProfile(
            vendor: "Xencelabs",
            vendorID: 0x28BD, productID: 0x5204,
            productName: "Xencelabs Pen Tablet Small",
            activeWidthMM: 178, activeHeightMM: 101,
            maxX: 35600, maxY: 20200,
            maxPressure: 8191,
            penButtonCount: 3, auxButtonCount: nil, bezelButtonCount: 3,
            companions: [0x5202, 0x5203]),

        // Pen Tablet Medium v2 and its white SE edition, with the v2 pens.
        // The session asks each for its size at connect (`asksTabletForSize`);
        // these values stand in without a usable answer. They are what a
        // Medium v2 reports, from its owner's data in OpenTabletDriver pull
        // request 5312, and match the first Medium; the SE is assumed to be
        // the same. Buttons and companions follow the Medium.
        VendorDeviceProfile(
            vendor: "Xencelabs",
            vendorID: 0x28BD, productID: 0x5211,
            productName: "Xencelabs Pen Tablet Medium v2",
            activeWidthMM: 261.62, activeHeightMM: 148,
            maxX: 52324, maxY: 29600,
            maxPressure: 8191,
            penButtonCount: 3, auxButtonCount: nil, bezelButtonCount: 3,
            companions: [0x5202, 0x5203]),

        VendorDeviceProfile(
            vendor: "Xencelabs",
            vendorID: 0x28BD, productID: 0x5214,
            productName: "Xencelabs Pen Tablet Medium SE v2",
            activeWidthMM: 261.62, activeHeightMM: 148,
            maxX: 52324, maxY: 29600,
            maxPressure: 8191,
            penButtonCount: 3, auxButtonCount: nil, bezelButtonCount: 3,
            companions: [0x5202, 0x5203]),

        // Hand-added, confirmed over USB on real hardware.
        // Aux-only device (8 express keys, bottom mode button, clickable dial):
        // no pen digitizer, so no coordinate maxima or pressure. Mute until it
        // receives the family's standard tablet-mode init (`[0x02, 0xB0, 0x04]`
        // zero-padded to MaxOutputReportSize, 64 on its main interface), then
        // streams the same report-2 0xF0 aux frames as the Pen Display, as
        // 10-byte reports. XencelabsDecoder handles them unchanged.
        VendorDeviceProfile(
            vendor: "Xencelabs",
            vendorID: 0x28BD, productID: 0x5202,
            productName: "Xencelabs Quick Keys",
            penButtonCount: nil, auxButtonCount: 9),

        // A capture with a paired puck shows the dongle relaying its report-2
        // aux frames byte for byte, so it's aux-only and XencelabsDecoder
        // handles it unchanged.
        VendorDeviceProfile(
            vendor: "Xencelabs",
            vendorID: 0x28BD, productID: 0x5203,
            productName: "Xencelabs Dongle",
            penButtonCount: nil, auxButtonCount: 9),
    ]
}
