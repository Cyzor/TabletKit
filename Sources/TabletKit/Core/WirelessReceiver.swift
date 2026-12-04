// TabletKit — HID decoder layer for drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: MPL-2.0

/// Link state reported by a wireless receiver.
public enum WirelessStatus: Sendable {
    /// A tablet is linked to the receiver.
    case active
    /// The link to the tablet has dropped.
    case lost
    /// The linked tablet reports a low battery.
    case lowBattery
    /// A status byte this decoder doesn't recognize, passed through.
    case unknown(UInt8)
}

/// One slot of a wireless receiver's pairing table. `serial` is the remote's
/// own 24-bit identifier, the same one its event frames carry.
///
/// `connected` is stored pairing state, not a live radio heartbeat: it stays
/// set for a remote that is paired but asleep, so it answers "is this slot
/// claimed" rather than "is this remote awake".
public struct RemotePairingSlot: Sendable, Equatable {
    /// The slot's position in the receiver's table, from 0.
    public let index: Int
    /// The paired remote's 24-bit serial, or 0 for an empty slot.
    public let serial: UInt32
    /// Whether the slot holds a pairing.
    public let connected: Bool

    /// Creates a pairing-table entry.
    public init(index: Int, serial: UInt32, connected: Bool) {
        self.index = index
        self.serial = serial
        self.connected = connected
    }
}
