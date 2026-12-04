// TabletKit — HID decoder layer for drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: MPL-2.0

/// Consecutive weak frames after which a pen counts as having left. Bridges
/// brief dropouts at the edge of range, such as an Art Pen's rotation sensor
/// causes.
package let proximityExitFrames = 3

/// Settings for how decoders treat a pen at the edge of range. Set them
/// before any tablet connects.
@_spi(TabletKitInternals) public enum EdgeOfRange {
    /// USB IntuosV2 weak frames (status 0x40: sensed, not in range) that
    /// follow the pen's position before it counts as having left. The tablet
    /// sends these at the edge of range and while it switches between a
    /// sideways pen's tip and eraser; their positions are mostly real, with
    /// occasional large jumps, which `senseBandMaxStep` skips. While
    /// following, exit frames (status 0x00) count as weak frames too, so the
    /// pen leaves only on the limit or, in the app, on silence. 0 repeats the
    /// last position for `proximityExitFrames` frames and exits on the first
    /// exit frame, as before.
    nonisolated(unsafe) public static var senseBandFollowFrames = 0
    /// Largest step, in tablet counts per frame, a weak frame may move the
    /// pen; a larger one keeps the previous position.
    public static let senseBandMaxStep = 1000
}
