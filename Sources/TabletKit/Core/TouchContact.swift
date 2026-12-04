// TabletKit — HID decoder layer for drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: MPL-2.0

/// A single capacitive contact point reported by a touch-capable Wacom display.
/// `id` is a per-contact tracking identifier reused across frames for the same
/// finger (typically 0–9 on 10-point devices). `contactArea` and
/// `contactMinor` are optional raw major/minor footprint axes. They are only
/// populated on devices that report those HID Digitizer usages.
///
/// Both producers agree on that quantity: `IntuosV2Decoder.decodeTouchReport`
/// takes report 0x21's per-slot Width/Height bytes, and
/// `PrecisionTouchDecoder` takes the HID Digitizer Width usage (0x0D/0x48).
/// Units still differ per device — these are raw sensor values, not normalized
/// ones, so any threshold tuned against them must be per-device.
public struct TouchContact: Equatable, Sendable {
    /// Tracking ID, stable for one finger across frames.
    public let id: Int
    /// X in the touch sensor's own units.
    public let x: Int
    /// Y in the touch sensor's own units.
    public let y: Int
    /// Contact width (major axis), raw; `nil` where not reported.
    public let contactArea: Int?
    /// Contact height (minor axis), raw; `nil` where not reported.
    public let contactMinor: Int?

    /// Creates a contact.
    public init(
        id: Int,
        x: Int,
        y: Int,
        contactArea: Int?,
        contactMinor: Int? = nil
    ) {
        self.id = id
        self.x = x
        self.y = y
        self.contactArea = contactArea
        self.contactMinor = contactMinor
    }
}
