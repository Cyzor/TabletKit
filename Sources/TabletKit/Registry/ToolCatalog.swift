// TabletKit — HID decoder layer for drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: MPL-2.0

import Foundation

// MARK: - Tool Catalog

/// Registry of all known Wacom tool specifications.
/// Keys are tool codes (UInt16).
public enum ToolCatalog: Sendable {

    /// All known tool specifications, keyed by tool code.
    public static let allTools: [UInt16: ToolSpec] = {
        var catalog: [UInt16: ToolSpec] = [:]

        // MARK: - Intuos Pro / Intuos5 Series (0x08xx family)

        // Grip Pen (standard Intuos Pro pen). Seen on a PTH-860 over
        // Bluetooth and on a PTK-870.
        //
        // Every family, because decoders also announce this code and its
        // eraser for a pen that reports none. Guarded by
        // `testStandInPenCodesAreSupportedOnEveryFamily`.
        catalog[0x0802] = ToolSpec(
            toolCode: 0x0802,
            name: "Grip Pen",
            toolType: .stylus,
            buttonCount: 2,
            maxPressure: nil,
            hasTilt: true,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: true,
            eraserToolCode: 0x080A,
            supportedFamilies: []
        )

        // Grip Pen Eraser
        catalog[0x080A] = ToolSpec(
            toolCode: 0x080A,
            name: "Grip Pen (Eraser)",
            toolType: .eraser,
            buttonCount: 2,
            maxPressure: nil,
            hasTilt: true,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: false,
            eraserToolCode: nil,
            supportedFamilies: []
        )

        // Art Pen. Rotation decoded on gen 2 and gen 3.
        catalog[0x0804] = ToolSpec(
            toolCode: 0x0804,
            name: "Art Pen",
            toolType: .artPen,
            buttonCount: 2,
            maxPressure: nil,
            hasTilt: true,
            hasRotation: true,
            hasWheel: false,
            hasEraserVariant: true,
            eraserToolCode: 0x080C,
            supportedFamilies: [.cintiq, .intuos4, .intuosProGen2, .intuosProGen3]
        )

        // Marker Pen Eraser
        catalog[0x080C] = ToolSpec(
            toolCode: 0x080C,
            name: "Art Pen (Eraser)",
            toolType: .eraser,
            buttonCount: 2,
            maxPressure: nil,
            hasTilt: true,
            hasRotation: true,
            hasWheel: false,
            hasEraserVariant: false,
            eraserToolCode: nil,
            supportedFamilies: [.cintiq, .intuos4, .intuosProGen3]
        )

        // Standard pen for Cintiq 24HD (DTK-2400) - toolCode 0x1802
        // This is the default pen that ships with the DTK-2400
        //
        // The Intuos Pro generations carry the Intuos4/5 accessory line
        // forward — the PTH-850 ships with this pen. Omitting them made a
        // stock pen report "not fully supported" with pressure and tilt
        // listed missing, and zeroed maxPressure for anything reading
        // capabilities. Same for the eight sibling tools below.
        catalog[0x1802] = ToolSpec(
            toolCode: 0x1802,
            name: "Intuos4 Grip Pen",
            toolType: .stylus,
            buttonCount: 2,
            maxPressure: 2047,
            hasTilt: true,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: true,
            eraserToolCode: 0x180A,
            supportedFamilies: [.cintiq, .intuos4, .intuos5, .intuosProGen1, .intuosProGen2, .intuosProGen3]
        )

        // Intuos4 Grip Pen Eraser (0x180A)
        catalog[0x180A] = ToolSpec(
            toolCode: 0x180A,
            name: "Intuos4 Grip Pen (Eraser)",
            toolType: .eraser,
            buttonCount: 2,
            maxPressure: 2047,
            hasTilt: true,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: false,
            eraserToolCode: nil,
            supportedFamilies: [.cintiq, .intuos4, .intuos5, .intuosProGen1, .intuosProGen2, .intuosProGen3]
        )

        // Art Pen extended ID (0x1804) - appears on Cintiq 24HD (DTK-2400)
        // This is the Art Pen when used with older IntuosV1 devices
        catalog[0x1804] = ToolSpec(
            toolCode: 0x1804,
            name: "Art Pen",
            toolType: .artPen,
            buttonCount: 2,
            maxPressure: 2047,
            hasTilt: true,
            hasRotation: true,
            hasWheel: false,
            hasEraserVariant: true,
            eraserToolCode: 0x180C,
            supportedFamilies: [.cintiq, .intuos4, .intuos5, .intuosProGen1, .intuosProGen2, .intuosProGen3]
        )

        // Art Pen 0x1804 eraser
        catalog[0x180C] = ToolSpec(
            toolCode: 0x180C,
            name: "Art Pen (Eraser)",
            toolType: .eraser,
            buttonCount: 2,
            maxPressure: 2047,
            hasTilt: true,
            hasRotation: true,
            hasWheel: false,
            hasEraserVariant: false,
            eraserToolCode: nil,
            supportedFamilies: [.cintiq, .intuos4, .intuos5, .intuosProGen1, .intuosProGen2, .intuosProGen3]
        )

        // Pro Pen (KP-503E), shipped with the Cintiq 13HD and 27QHD. Linux id
        // 0x16802; the 16-bit tool-code fold overlaps its 0x6000 bits onto
        // 0x0802, giving 0x1E02. Seen from two DTH-2700 units (#14).
        catalog[0x1E02] = ToolSpec(
            toolCode: 0x1E02,
            name: "Pro Pen",
            toolType: .stylus,
            buttonCount: 2,
            maxPressure: 2047,
            hasTilt: true,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: true,
            eraserToolCode: 0x1E0A,
            supportedFamilies: [.cintiq, .intuos4, .intuos5, .intuosProGen1, .intuosProGen2, .intuosProGen3]
        )

        catalog[0x1E0A] = ToolSpec(
            toolCode: 0x1E0A,
            name: "Pro Pen (Eraser)",
            toolType: .eraser,
            buttonCount: 2,
            maxPressure: 2047,
            hasTilt: true,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: false,
            eraserToolCode: nil,
            supportedFamilies: [.cintiq, .intuos4, .intuos5, .intuosProGen1, .intuosProGen2, .intuosProGen3]
        )

        // Intuos Mouse (cordless)
        catalog[0x0806] = ToolSpec(
            toolCode: 0x0806,
            name: "Intuos Mouse",
            toolType: .mouse,
            buttonCount: 2,
            maxPressure: nil,
            hasTilt: false,
            hasRotation: false,
            hasWheel: true,
            hasEraserVariant: false,
            eraserToolCode: nil,
            // The Intuos Pro gen 2 tracks it but reports no buttons.
            supportedFamilies: [.intuos4, .intuos5, .intuosProGen1, .intuosProGen3]
        )

        // MARK: - Intuos Pro Gen2 / IntuosV2 Series (0x08xx extended)

        // Stroke Pen, per the kernel's tool table. Never seen on hardware;
        // properties below are unverified.
        catalog[0x0832] = ToolSpec(
            toolCode: 0x0832,
            name: "Stroke Pen",
            toolType: .stylus,
            buttonCount: 2,
            maxPressure: 8191,
            hasTilt: true,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: true,
            eraserToolCode: 0x083A,
            supportedFamilies: [.intuosProGen2]
        )

        // Stroke Pen eraser
        catalog[0x083A] = ToolSpec(
            toolCode: 0x083A,
            name: "Stroke Pen (Eraser)",
            toolType: .eraser,
            buttonCount: 2,
            maxPressure: 8191,
            hasTilt: true,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: false,
            eraserToolCode: nil,
            supportedFamilies: [.intuosProGen2]
        )

        // Pro Pen 2 (KP-504E, bundled with the PTH-660), per libwacom. It
        // also decodes correctly on a PTK-870 through IntuosV3Decoder. Not
        // the same pen as 0x0200 (Pro Pen 3, native to gen 3; see below).
        catalog[0x0842] = ToolSpec(
            toolCode: 0x0842,
            name: "Pro Pen 2",
            toolType: .stylus,
            buttonCount: 2,
            maxPressure: 8191,
            hasTilt: true,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: true,
            eraserToolCode: 0x084A,
            supportedFamilies: [.intuosProGen2, .intuosProGen3]
        )

        // Pro Pen 2 Eraser
        catalog[0x084A] = ToolSpec(
            toolCode: 0x084A,
            name: "Pro Pen 2 (Eraser)",
            toolType: .eraser,
            buttonCount: 2,
            maxPressure: 8191,
            hasTilt: true,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: false,
            eraserToolCode: nil,
            supportedFamilies: [.intuosProGen2, .intuosProGen3]
        )

        // Intuos2 Grip Pen, per libwacom. Was misnamed "Pen 4K"; not seen on
        // hardware.
        catalog[0x0852] = ToolSpec(
            toolCode: 0x0852,
            name: "Intuos2 Grip Pen",
            toolType: .stylus,
            buttonCount: 2,
            maxPressure: 4095,
            hasTilt: true,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: true,
            eraserToolCode: 0x085A,
            supportedFamilies: [.intuosProGen2]
        )

        // Intuos2 Grip Pen eraser
        catalog[0x085A] = ToolSpec(
            toolCode: 0x085A,
            name: "Intuos2 Grip Pen (Eraser)",
            toolType: .eraser,
            buttonCount: 2,
            maxPressure: 4095,
            hasTilt: true,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: false,
            eraserToolCode: nil,
            supportedFamilies: [.intuosProGen2]
        )

        // Intuos Pen, per libwacom: no tilt, no eraser. Was listed as
        // "Pen 5K" with both, plus an invented 0x086A eraser. 4096 levels,
        // as on every CTL-x100.
        catalog[0x0862] = ToolSpec(
            toolCode: 0x0862,
            name: "Intuos Pen",
            toolType: .stylus,
            buttonCount: 2,
            maxPressure: 4095,
            hasTilt: false,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: false,
            eraserToolCode: nil,
            // Gen 2 covers the CTL-4100/6100, which ship with this pen.
            supportedFamilies: [.intuosProGen1, .intuosProGen2]
        )

        // Intuos Pen (LP-190) for the 2015 Intuos (CTL/CTH-490 and -690),
        // per libwacom: pressure and hover distance, no tilt, no eraser.
        // Seen from a CTH-690.
        catalog[0x08E2] = ToolSpec(
            toolCode: 0x08E2,
            name: "Intuos Pen",
            toolType: .stylus,
            buttonCount: 2,
            maxPressure: 2047,
            hasTilt: false,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: false,
            eraserToolCode: nil,
            supportedFamilies: [.intuosProGen1]
        )

        // MARK: - Art Pen (rotatable, ABS_Z barrel)

        // Art Marker / Art Pen (Intuos3 ZP-600 + Intuos4 — same code, same kernel is_art_pen flag)
        catalog[0x0885] = ToolSpec(
            toolCode: 0x0885,
            name: "Art Pen",
            toolType: .artPen,
            buttonCount: 2,
            maxPressure: 1023,
            hasTilt: true,
            hasRotation: true,
            hasWheel: false,
            hasEraserVariant: true,
            eraserToolCode: 0x088D,
            supportedFamilies: [.cintiq, .intuos3, .intuos4]
        )

        // Art Pen Eraser
        catalog[0x088D] = ToolSpec(
            toolCode: 0x088D,
            name: "Art Pen (Eraser)",
            toolType: .eraser,
            buttonCount: 2,
            maxPressure: 1023,
            hasTilt: true,
            hasRotation: true,
            hasWheel: false,
            hasEraserVariant: false,
            eraserToolCode: nil,
            supportedFamilies: [.cintiq, .intuos3, .intuos4]
        )

        // The Intuos4 Art Pen KP-701E-2 reports as 0x10804 (extended ID assembled from
        // multiple nibbles by the kernel's wacom_intuos_id_mangle). This value exceeds UInt16.
        // toolCode must be widened to UInt32 to catalog these extended IDs — tracked separately.

        // Art Pen 2, the Intuos Pro gen 3 companion to Pro Pen 3. Confirmed
        // on a PTK-870: three side buttons, pressure, and tilt, with no eraser
        // end, as libwacom lists it.
        catalog[0x0204] = ToolSpec(
            toolCode: 0x0204,
            name: "Art Pen 2",
            toolType: .artPen,
            buttonCount: 3,
            maxPressure: 8191,
            hasTilt: true,
            hasRotation: true,
            hasWheel: false,
            hasEraserVariant: false,
            eraserToolCode: nil,
            supportedFamilies: [.intuosProGen3]
        )

        // MARK: - Inking Pen

        // Inking Pen (fine tip). A ballpoint refill on a plain barrel: no side
        // buttons and no eraser end, as libwacom and the kernel driver list it.
        catalog[0x0812] = ToolSpec(
            toolCode: 0x0812,
            name: "Inking Pen",
            toolType: .inkingPen,
            buttonCount: 0,
            maxPressure: 1023,
            hasTilt: true,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: false,
            eraserToolCode: nil,
            supportedFamilies: [.intuos4, .intuos5, .intuosProGen1, .intuosProGen2, .intuosProGen3]
        )

        // MARK: - Intuos3 / Graphire Era (0x00xx family)

        // Intuos3 Grip Pen
        catalog[0x0002] = ToolSpec(
            toolCode: 0x0002,
            name: "Intuos3 Grip Pen",
            toolType: .stylus,
            buttonCount: 2,
            maxPressure: 1023,
            hasTilt: true,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: true,
            eraserToolCode: 0x000A,
            supportedFamilies: [.intuos3]
        )

        // Intuos3 Grip Pen Eraser
        catalog[0x000A] = ToolSpec(
            toolCode: 0x000A,
            name: "Intuos3 Grip Pen (Eraser)",
            toolType: .eraser,
            buttonCount: 2,
            maxPressure: 1023,
            hasTilt: true,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: false,
            eraserToolCode: nil,
            supportedFamilies: [.intuos3]
        )

        // Intuos3 Inking Pen: no side buttons and no eraser end, like 0x0812.
        catalog[0x0092] = ToolSpec(
            toolCode: 0x0092,
            name: "Intuos3 Inking Pen",
            toolType: .inkingPen,
            buttonCount: 0,
            maxPressure: 1023,
            hasTilt: true,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: false,
            eraserToolCode: nil,
            supportedFamilies: [.intuos3]
        )

        // Intuos3 Airbrush
        catalog[0x0004] = ToolSpec(
            toolCode: 0x0004,
            name: "Intuos3 Airbrush",
            toolType: .airbrush,
            buttonCount: 2,
            maxPressure: 1023,
            hasTilt: true,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: true,
            eraserToolCode: 0x000C,
            supportedFamilies: [.intuos3]
        )

        // Intuos3 Airbrush Eraser
        catalog[0x000C] = ToolSpec(
            toolCode: 0x000C,
            name: "Intuos3 Airbrush (Eraser)",
            toolType: .eraser,
            buttonCount: 2,
            maxPressure: 1023,
            hasTilt: true,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: false,
            eraserToolCode: nil,
            supportedFamilies: [.intuos3]
        )

        // MARK: - Mouse and Cursor Tools

        // Lens Cursor (Intuos 1/2 era and Intuos4 — kernel maps 0x006 → BTN_TOOL_LENS)
        catalog[0x0006] = ToolSpec(
            toolCode: 0x0006,
            name: "Lens Cursor",
            toolType: .mouse,
            buttonCount: 5,
            maxPressure: nil,
            hasTilt: false,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: false,
            eraserToolCode: nil,
            supportedFamilies: [.intuos4]
        )

        // Cordless Mouse / 4D Mouse (Intuos 1/2 legacy — kernel 0x007/0x094/0x09C → BTN_TOOL_MOUSE)
        catalog[0x0007] = ToolSpec(
            toolCode: 0x0007,
            name: "Cordless Mouse",
            toolType: .mouse,
            buttonCount: 5,
            maxPressure: nil,
            hasTilt: false,
            hasRotation: false,
            hasWheel: true,
            hasEraserVariant: false,
            eraserToolCode: nil,
            supportedFamilies: []
        )

        // 4D Mouse Eraser (legacy)
        catalog[0x000E] = ToolSpec(
            toolCode: 0x000E,
            name: "4D Mouse (Eraser)",
            toolType: .eraser,
            buttonCount: 2,
            maxPressure: nil,
            hasTilt: false,
            hasRotation: false,
            hasWheel: true,
            hasEraserVariant: false,
            eraserToolCode: nil,
            supportedFamilies: []
        )

        // 2D Mouse (Intuos3 ZC-100)
        catalog[0x0017] = ToolSpec(
            toolCode: 0x0017,
            name: "2D Mouse",
            toolType: .mouse,
            buttonCount: 5,
            maxPressure: nil,
            hasTilt: false,
            hasRotation: false,
            hasWheel: true,
            hasEraserVariant: false,
            eraserToolCode: nil,
            supportedFamilies: [.intuos3]
        )

        // Intuos3 Mouse fallback (code from subtype-0x08 path — actual Intuos3 mouse sends 0x0017)
        // `.intuos1And2` because subtype 0x08 is the "Intuos 1–3 cursor"
        // path, so those tablets' 4D Mouse and Lens Cursor land here too.
        catalog[0x0016] = ToolSpec(
            toolCode: 0x0016,
            name: "Mouse",
            toolType: .mouse,
            buttonCount: 2,
            maxPressure: nil,
            hasTilt: false,
            hasRotation: false,
            hasWheel: true,
            hasEraserVariant: false,
            eraserToolCode: nil,
            supportedFamilies: [.intuos1And2, .intuos3]
        )

        // Lens Cursor (Intuos3 — large tablets only: PTZ-930/1231)
        catalog[0x0097] = ToolSpec(
            toolCode: 0x0097,
            name: "Lens Cursor",
            toolType: .mouse,
            buttonCount: 5,
            maxPressure: nil,
            hasTilt: false,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: false,
            eraserToolCode: nil,
            supportedFamilies: [.intuos3]
        )

        // Lens Cursor (Intuos1/2)
        catalog[0x0096] = ToolSpec(
            toolCode: 0x0096,
            name: "Lens Cursor",
            toolType: .mouse,
            buttonCount: 5,
            maxPressure: nil,
            hasTilt: false,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: false,
            eraserToolCode: nil,
            supportedFamilies: []
        )

        // Lens Cursor (unverified legacy code — kept for compatibility)
        catalog[0x0076] = ToolSpec(
            toolCode: 0x0076,
            name: "Lens Cursor",
            toolType: .mouse,
            buttonCount: 0,
            maxPressure: nil,
            hasTilt: false,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: false,
            eraserToolCode: nil,
            supportedFamilies: []
        )

        // MARK: - Bamboo Series (CTL/CTH)

        // Bamboo Pen (CTL-460, CTH-460, etc.)
        catalog[0x0090] = ToolSpec(
            toolCode: 0x0090,
            name: "Bamboo Pen",
            toolType: .stylus,
            buttonCount: 2,
            maxPressure: 1023,
            hasTilt: false,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: true,
            eraserToolCode: 0x0098,
            supportedFamilies: [.bamboo]
        )

        // Bamboo Pen Eraser
        catalog[0x0098] = ToolSpec(
            toolCode: 0x0098,
            name: "Bamboo Pen (Eraser)",
            toolType: .eraser,
            buttonCount: 0,
            maxPressure: 1023,
            hasTilt: false,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: false,
            eraserToolCode: nil,
            supportedFamilies: [.bamboo]
        )

        // Bamboo Touch (finger input on touch-capable devices)
        catalog[0x0094] = ToolSpec(
            toolCode: 0x0094,
            name: "Bamboo Touch",
            toolType: .touch,
            buttonCount: 0,
            maxPressure: nil,
            hasTilt: false,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: false,
            eraserToolCode: nil,
            supportedFamilies: [.bamboo]
        )

        // MARK: - Graphire / PenPartner (legacy)

        // Graphire Pen
        catalog[0x0020] = ToolSpec(
            toolCode: 0x0020,
            name: "Graphire Pen",
            toolType: .stylus,
            buttonCount: 2,
            maxPressure: 511,
            hasTilt: false,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: true,
            eraserToolCode: 0x0028,
            supportedFamilies: [.graphire]
        )

        // Graphire Pen Eraser
        catalog[0x0028] = ToolSpec(
            toolCode: 0x0028,
            name: "Graphire Pen (Eraser)",
            toolType: .eraser,
            buttonCount: 0,
            maxPressure: 511,
            hasTilt: false,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: false,
            eraserToolCode: nil,
            supportedFamilies: [.graphire]
        )

        // Graphire Mouse
        catalog[0x0024] = ToolSpec(
            toolCode: 0x0024,
            name: "Graphire Mouse",
            toolType: .mouse,
            buttonCount: 2,
            maxPressure: nil,
            hasTilt: false,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: false,
            eraserToolCode: nil,
            supportedFamilies: [.graphire]
        )

        // PenPartner Pen (no eraser)
        catalog[0x0010] = ToolSpec(
            toolCode: 0x0010,
            name: "PenPartner Pen",
            toolType: .stylus,
            buttonCount: 0,
            maxPressure: 255,
            hasTilt: false,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: false,
            eraserToolCode: nil,
            supportedFamilies: [.graphire]
        )

        // MARK: - Airbrush (Intuos1/2/3/4)

        // Airbrush (original Intuos)
        catalog[0x0D12] = ToolSpec(
            toolCode: 0x0D12,
            name: "Airbrush",
            toolType: .airbrush,
            buttonCount: 1,
            maxPressure: 1023,
            hasTilt: true,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: true,
            eraserToolCode: 0x0D1A,
            supportedFamilies: []
        )

        catalog[0x0D1A] = ToolSpec(
            toolCode: 0x0D1A,
            name: "Airbrush (Eraser)",
            toolType: .eraser,
            buttonCount: 1,
            maxPressure: 1023,
            hasTilt: true,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: false,
            eraserToolCode: nil,
            supportedFamilies: []
        )

        // Airbrush (Intuos2)
        catalog[0x0912] = ToolSpec(
            toolCode: 0x0912,
            name: "Airbrush",
            toolType: .airbrush,
            buttonCount: 1,
            maxPressure: 1023,
            hasTilt: true,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: true,
            eraserToolCode: 0x091A,
            supportedFamilies: []
        )

        catalog[0x091A] = ToolSpec(
            toolCode: 0x091A,
            name: "Airbrush (Eraser)",
            toolType: .eraser,
            buttonCount: 1,
            maxPressure: 1023,
            hasTilt: true,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: false,
            eraserToolCode: nil,
            supportedFamilies: []
        )

        // Airbrush (Intuos3 ZP-400E) — 1 side button, ABS_WHEEL fingerwheel
        catalog[0x0913] = ToolSpec(
            toolCode: 0x0913,
            name: "Airbrush",
            toolType: .airbrush,
            buttonCount: 1,
            maxPressure: 1023,
            hasTilt: true,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: true,
            eraserToolCode: 0x091B,
            supportedFamilies: [.cintiq, .intuos3]
        )

        catalog[0x091B] = ToolSpec(
            toolCode: 0x091B,
            name: "Airbrush (Eraser)",
            toolType: .eraser,
            buttonCount: 1,
            maxPressure: 1023,
            hasTilt: true,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: false,
            eraserToolCode: nil,
            supportedFamilies: [.cintiq, .intuos3]
        )

        // Airbrush (Intuos4 KP-400E-2) — 1 side button, ABS_WHEEL fingerwheel
        catalog[0x0902] = ToolSpec(
            toolCode: 0x0902,
            name: "Airbrush",
            toolType: .airbrush,
            buttonCount: 1,
            maxPressure: nil,
            hasTilt: true,
            hasRotation: false,
            hasWheel: true,
            hasEraserVariant: true,
            eraserToolCode: 0x090A,
            supportedFamilies: [.cintiq, .intuos4, .intuos5, .intuosProGen1, .intuosProGen2, .intuosProGen3]
        )

        catalog[0x090A] = ToolSpec(
            toolCode: 0x090A,
            name: "Airbrush (Eraser)",
            toolType: .eraser,
            buttonCount: 1,
            maxPressure: nil,
            hasTilt: true,
            hasRotation: false,
            hasWheel: true,
            hasEraserVariant: false,
            eraserToolCode: nil,
            supportedFamilies: [.cintiq, .intuos4, .intuos5, .intuosProGen1, .intuosProGen2, .intuosProGen3]
        )

        // MARK: - Intuos3/4 Specialty Pens

        // MARK: - Movink Pens

        // Pro Pen 3 (PTK-470/670/870 Intuos Pro gen 3, 2025). Distinct
        // from 0x0842 (Pro Pen 2, an older pen) and from 0x0202
        // (Pro Pen 3E, Movink 13's bundled pen — a different physical pen
        // entirely). Per Wacom's own product page, this pen has no eraser
        // end at all and ships with 3 configurable side-switch positions
        // (buttonCount 3), not the traditional 2.
        catalog[0x0200] = ToolSpec(
            toolCode: 0x0200,
            name: "Pro Pen 3",
            toolType: .stylus,
            buttonCount: 3,
            maxPressure: 8191,
            hasTilt: true,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: false,
            eraserToolCode: nil,
            supportedFamilies: [.intuosProGen3]
        )

        // Pro Pen 3E (Movink 13 bundled pen). Wire has no tool-identity field
        // for this family (see IntuosV3Decoder) — the session synthesizes
        // this code on first proximity as the device's known default, not
        // read from a report.
        catalog[0x0202] = ToolSpec(
            toolCode: 0x0202,
            name: "Pro Pen 3E",
            toolType: .stylus,
            buttonCount: 3,
            maxPressure: 8191,
            hasTilt: true,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: true,
            eraserToolCode: 0x020A,
            supportedFamilies: [.intuosProGen3]
        )

        catalog[0x020A] = ToolSpec(
            toolCode: 0x020A,
            name: "Pro Pen 3E (Eraser)",
            toolType: .eraser,
            buttonCount: 3,
            maxPressure: 8191,
            hasTilt: true,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: false,
            eraserToolCode: nil,
            supportedFamilies: [.intuosProGen3]
        )

        // Lite Pen (ACP-502), which ships with the 2026 Intuos (CTK-4120 and
        // CTK-6120): two side buttons and tilt, with no eraser end. Public
        // recordings of both tablets carry this code.
        catalog[0x0206] = ToolSpec(
            toolCode: 0x0206,
            name: "Lite Pen",
            toolType: .stylus,
            buttonCount: 2,
            maxPressure: 8191,
            hasTilt: true,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: false,
            eraserToolCode: nil,
            supportedFamilies: [.intuosProGen3]
        )

        // MARK: - Xencelabs Pens (synthetic codes — no wire tool IDs)

        // Xencelabs ships two pens with the Pen Display 24 and Pen Tablets:
        // the 3 Button Pen v2 (XMCPH35) and the Thin Pen v2 (XMCPH36, two
        // barrel buttons). Neither sends a serial or tool ID, but bit 7 of
        // the status byte tells them apart; see
        // XencelabsDecoder. 0xE8xx is outside Wacom's code space; each eraser
        // code keeps the Wacom eraser-bit convention (base | 0x0008).
        catalog[0xE802] = ToolSpec(
            toolCode: 0xE802,
            name: "Xencelabs 3 Button Pen",
            toolType: .stylus,
            buttonCount: 3,
            maxPressure: nil,
            hasTilt: true,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: true,
            eraserToolCode: 0xE80A,
            supportedFamilies: [.xencelabs]
        )

        catalog[0xE80A] = ToolSpec(
            toolCode: 0xE80A,
            name: "Xencelabs 3 Button Pen (Eraser)",
            toolType: .eraser,
            buttonCount: 3,
            maxPressure: nil,
            hasTilt: true,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: false,
            eraserToolCode: nil,
            supportedFamilies: [.xencelabs]
        )

        catalog[0xE812] = ToolSpec(
            toolCode: 0xE812,
            name: "Xencelabs Thin Pen",
            toolType: .stylus,
            buttonCount: 2,
            maxPressure: nil,
            hasTilt: true,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: true,
            eraserToolCode: 0xE81A,
            supportedFamilies: [.xencelabs]
        )

        catalog[0xE81A] = ToolSpec(
            toolCode: 0xE81A,
            name: "Xencelabs Thin Pen (Eraser)",
            toolType: .eraser,
            buttonCount: 2,
            maxPressure: nil,
            hasTilt: true,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: false,
            eraserToolCode: nil,
            supportedFamilies: [.xencelabs]
        )

        // Huion, Gaomon, XP-Pen, and UGEE pens send no serial or tool code,
        // so one entry covers them all. Two barrel buttons and tilt, per the
        // kernel's hid-uclogic report descriptors; pressure comes from the
        // tablet. No family restriction, since every such tablet uses it.
        catalog[0xE902] = ToolSpec(
            toolCode: 0xE902,
            name: "Pen",
            toolType: .stylus,
            buttonCount: 2,
            maxPressure: nil,
            hasTilt: true,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: true,
            eraserToolCode: 0xE90A,
            supportedFamilies: []
        )

        catalog[0xE90A] = ToolSpec(
            toolCode: 0xE90A,
            name: "Pen (Eraser)",
            toolType: .eraser,
            buttonCount: 2,
            maxPressure: nil,
            hasTilt: true,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: false,
            eraserToolCode: nil,
            supportedFamilies: []
        )

        // MARK: - Intuos 1 / Intuos 2 (GD/XD-series, 0x88xx family)

        // GD-series Grip Pen and its eraser end. `spec(forToolCodeRaw:)`
        // masks only the eraser bit, so 0x882A falls back to 0x8822; both
        // need rows, or the pen shows unnamed and its eraser reads as the tip.
        catalog[0x8822] = ToolSpec(
            toolCode: 0x8822,
            name: "Grip Pen",
            toolType: .stylus,
            buttonCount: 2,
            maxPressure: 1023,
            hasTilt: true,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: true,
            eraserToolCode: 0x882A,
            supportedFamilies: [.intuos1And2]
        )

        catalog[0x882A] = ToolSpec(
            toolCode: 0x882A,
            name: "Grip Pen (Eraser)",
            toolType: .eraser,
            buttonCount: 2,
            maxPressure: 1023,
            hasTilt: true,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: false,
            eraserToolCode: nil,
            supportedFamilies: [.intuos1And2]
        )

        // Inking Pen (Intuos3 ZP-130 — ink cartridge, no eraser end, pressure only)
        catalog[0x0801] = ToolSpec(
            toolCode: 0x0801,
            name: "Inking Pen",
            toolType: .inkingPen,
            buttonCount: 0,
            maxPressure: 1023,
            hasTilt: false,
            hasRotation: false,
            hasWheel: false,
            hasEraserVariant: false,
            eraserToolCode: nil,
            supportedFamilies: [.intuos3]
        )

        // MARK: - Accessory pens

        // Names and buttons from libwacom, codes folded as the decoders fold
        // them. `eraser` adds the row for the other end.
        func add(
            _ code: UInt16, _ name: String, _ type: ToolKind = .stylus, buttons: Int = 2, levels: Int,
            wheel: Bool = false, eraser: Bool = true, _ families: [DeviceFamily]
        ) {
            catalog[code] = ToolSpec(
                toolCode: code, name: name, toolType: type, buttonCount: buttons, maxPressure: levels - 1,
                hasTilt: true, hasRotation: false, hasWheel: wheel,
                hasEraserVariant: eraser, eraserToolCode: eraser ? code | 0x0008 : nil, supportedFamilies: families)
            guard eraser else { return }
            catalog[code | 0x0008] = ToolSpec(
                toolCode: code | 0x0008, name: "\(name) (Eraser)", toolType: .eraser, buttonCount: buttons,
                maxPressure: levels - 1, hasTilt: true, hasRotation: false, hasWheel: wheel,
                hasEraserVariant: false, eraserToolCode: nil, supportedFamilies: families)
        }
        // The pen that came with the Intuos3 and the first Cintiqs. Seen on a
        // PTZ-930, a Cintiq 21UX, and a Cintiq 12WX.
        add(0x0823, "Intuos3 Grip Pen", levels: 1024, [.cintiq, .intuos3])
        add(0x0813, "Classic Pen", levels: 1024, [.cintiq, .intuos3])
        add(0x0822, "Classic Pen", levels: 1024, [.intuos1And2])
        // Intuos4 and later. Each pen has two IDs, with and without 0x10000.
        let intuos4On: [DeviceFamily] = [.cintiq, .intuos4, .intuos5, .intuosProGen1, .intuosProGen2, .intuosProGen3]
        add(0x1902, "Airbrush", .airbrush, buttons: 1, levels: 2048, wheel: true, intuos4On)
        for code: UInt16 in [0x0A02, 0x1A02] {
            add(code, "Inking Pen", .inkingPen, buttons: 0, levels: 2048, eraser: false, intuos4On)
        }
        for code: UInt16 in [0x0C02, 0x1C02] { add(code, "Classic Pen", levels: 2048, intuos4On) }
        // Pro Pen 2 generation.
        add(0x1842, "Pro Pen Slim", levels: 8192, [.cintiq, .intuosProGen2, .intuosProGen3])
        add(0x8842, "Pro Pen 3D", buttons: 3, levels: 8192, eraser: false, [.cintiq, .intuosProGen2, .intuosProGen3])
        // Seen on a PTK-870, without a serial number.
        add(0x1002, "UD Pen", levels: 8192, [.cintiq, .intuosProGen3])

        return catalog
    }()

    // MARK: - Lookup Methods

    /// Look up a tool specification by tool code.
    /// Returns nil if the tool code is unknown.
    public static func spec(forToolCode toolCode: UInt16) -> ToolSpec? {
        return allTools[toolCode]
    }

    /// Look up a tool specification by tool code, handling eraser bit.
    /// An unlisted code with the eraser bit (0x0008) set takes its tip's
    /// spec, for capabilities; what kind of tool it is comes from the bit
    /// (see `isUnlistedEraser`).
    public static func spec(forToolCodeRaw toolCode: UInt16) -> ToolSpec? {
        if let spec = allTools[toolCode] {
            return spec
        }
        return allTools[toolCode & ~UInt16(0x0008)]
    }

    /// An eraser end the catalog doesn't list, whose tip it does: its name,
    /// kind, and eraser flag mustn't be the tip's.
    private static func isUnlistedEraser(_ toolCode: UInt16) -> Bool {
        toolCode & 0x0008 != 0 && allTools[toolCode] == nil && (toolCode & 0x000F) != 0x0006
    }

    /// Returns the human-readable name for a tool code.
    /// Falls back to descriptive names based on tool code patterns for unknown codes.
    public static func name(forToolCode toolCode: UInt16) -> String {
        if !isUnlistedEraser(toolCode), let spec = spec(forToolCodeRaw: toolCode) {
            return spec.name
        }
        // Fallback heuristics for unknown codes - be more specific
        let highNibble = (toolCode >> 8) & 0xFF

        // Mouse tools (0x06, 0x07 family)
        if (toolCode & 0x000F) == 0x0006 {
            return "Mouse"
        }
        if (toolCode & 0x000F) == 0x0007 {
            return "Cordless Mouse"
        }

        // Eraser (bit 3 set)
        if (toolCode & 0x0008) != 0 {
            // Try to be more specific based on high nibble
            switch highNibble {
            case 0x08: return "Eraser (Intuos Pro)"
            case 0x00: return "Eraser (Intuos3)"
            case 0x09: return "Eraser (Bamboo)"
            case 0x02: return "Eraser (Graphire)"
            default: return "Eraser"
            }
        }

        // Stylus fallback - be specific about the family
        switch highNibble {
        case 0x08: return "Stylus (Intuos Pro)"
        case 0x00: return "Stylus (Intuos3)"
        case 0x09: return "Stylus (Bamboo)"
        case 0x02: return "Stylus (Graphire)"
        case 0x01: return "Stylus (PenPartner)"
        default: return "Stylus (0x\(String(format: "%04X", toolCode)))"
        }
    }

    /// Returns the tool type for a tool code.
    public static func toolType(forToolCode toolCode: UInt16) -> ToolKind {
        if !isUnlistedEraser(toolCode), let spec = spec(forToolCodeRaw: toolCode) {
            return spec.toolType
        }
        // Fallback heuristics
        if (toolCode & 0x000F) == 0x0006 {
            return .mouse
        }
        if (toolCode & 0x0008) != 0 {
            return .eraser
        }
        return .stylus
    }

    /// Returns true if the tool code represents a mouse/cursor.
    public static func isMouse(toolCode: UInt16) -> Bool {
        if !isUnlistedEraser(toolCode), let spec = spec(forToolCodeRaw: toolCode) {
            return spec.isMouse
        }
        return (toolCode & 0x000F) == 0x0006
    }

    /// Returns true if the tool code represents an eraser.
    public static func isEraser(toolCode: UInt16) -> Bool {
        if !isUnlistedEraser(toolCode), let spec = spec(forToolCodeRaw: toolCode) {
            return spec.isEraser
        }
        return (toolCode & 0x0008) != 0
    }

    /// Whether this tool carries a rotation sensor (Art Pen / Marker Pen).
    /// Decoders use this to scope the boundary-noise proximity-exit heuristic:
    /// only a rotation pen's sensor produces the confidence-bit oscillation that
    /// heuristic bridges, and applying it to a plain stylus misreads a sustained
    /// high hover (confidence low, position live, pressure zero) as the pen
    /// leaving. Unknown tool code → false, so the genuine both-bits-clear exit
    /// signal is the only thing that ends proximity for an unrecognized pen.
    public static func hasRotation(toolCode: UInt16) -> Bool {
        spec(forToolCodeRaw: toolCode)?.hasRotation ?? false
    }

    /// Whether this is the tip of an Art Pen made for the Intuos4 or later,
    /// under either of its IDs. The Art Pen 2 has its own rules.
    package static func isArtPen(_ toolCode: UInt16) -> Bool {
        toolCode == 0x0804 || toolCode == 0x1804
    }

    /// Whether this is a mouse or lens cursor. Most codes end in 6; the Intuos
    /// 2 and 3's mice, and the Intuos3's lens cursor, end in 7.
    package static func isMouse(_ toolCode: UInt16) -> Bool {
        toolCode & 0x000F == 0x0006 || toolCode == 0x0007 || toolCode == 0x0017 || toolCode == 0x0097
    }

    /// Whether this tool is known to have no tilt sensor. Such pens leave
    /// the tilt bytes empty, which decode as the pen lying flat, so decoders
    /// report no tilt for them. Unknown tool code → false.
    package static func lacksTilt(toolCode: UInt16) -> Bool {
        spec(forToolCodeRaw: toolCode)?.hasTilt == false
    }

    /// Returns all tool specifications for a given device family.
    /// A `nil` family (device family unknown) matches only universal tools.
    public static func tools(forFamily family: DeviceFamily?) -> [ToolSpec] {
        return allTools.values.filter { spec in
            spec.supportedFamilies.isEmpty
                || (family.map { spec.supportedFamilies.contains($0) } ?? false)
        }
    }

    /// Returns tool capabilities for a tool code on a specific device family.
    /// If the tool is unknown, returns a default unsupported capability set.
    public static func capabilities(forToolCode toolCode: UInt16, family: DeviceFamily?) -> ToolCapabilities {
        if let spec = spec(forToolCodeRaw: toolCode) {
            return spec.capabilities(forFamily: family)
        }
        // Unknown tool - return basic unsupported capabilities
        return ToolCapabilities(
            isSupported: false,
            hasPressure: false,
            hasTilt: false,
            hasRotation: false,
            hasWheel: false,
            maxPressure: 0
        )
    }
}

