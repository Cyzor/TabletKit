// TabletKit — HID decoder layer for drawing tablets
// SPDX-FileCopyrightText: 2026 TabletKit contributors
// SPDX-License-Identifier: MPL-2.0
//
// Pure-math tests for the synthetic-modifier bit logic extracted from
// InputInjector. These cover the algebra; the surrounding state machine
// (watchdogs, ref counts, thread ownership) lives in the app and is not
// testable from the SwiftPM package.
import XCTest
import CoreGraphics
@testable import TabletKit

final class ModifierMathTests: XCTestCase {

    // MARK: - managedMask

    func testManagedMaskCoversFourCanonicalModifiers() {
        XCTAssertNotEqual(ModifierMath.managedMask & CGEventFlags.maskCommand.rawValue, 0)
        XCTAssertNotEqual(ModifierMath.managedMask & CGEventFlags.maskShift.rawValue, 0)
        XCTAssertNotEqual(ModifierMath.managedMask & CGEventFlags.maskAlternate.rawValue, 0)
        XCTAssertNotEqual(ModifierMath.managedMask & CGEventFlags.maskControl.rawValue, 0)
    }

    func testManagedMaskExcludesNonManagedFlags() {
        // CapsLock, NumericPad, etc. must NOT be in the managed set — the driver
        // doesn't own those bits and must never clear them.
        XCTAssertEqual(ModifierMath.managedMask & CGEventFlags.maskAlphaShift.rawValue, 0)
        XCTAssertEqual(ModifierMath.managedMask & CGEventFlags.maskNumericPad.rawValue, 0)
        XCTAssertEqual(ModifierMath.managedMask & CGEventFlags.maskHelp.rawValue, 0)
        XCTAssertEqual(ModifierMath.managedMask & CGEventFlags.maskSecondaryFn.rawValue, 0)
    }

    // MARK: - releaseEventFlags

    func testReleaseEventFlagsPreservesNonManagedBits() {
        // CapsLock set in system; release event must retain it for downstream apps.
        let system = CGEventFlags.maskAlphaShift.rawValue
        let result = ModifierMath.releaseEventFlags(systemFlags: system, remainingSyntheticFlags: 0)
        XCTAssertEqual(result & CGEventFlags.maskAlphaShift.rawValue, CGEventFlags.maskAlphaShift.rawValue)
    }

    func testReleaseEventFlagsClearsManagedBitsByDefault() {
        // System has ⌘ set (from contaminated hidSystemState); release must clear it
        // because remainingSyntheticFlags is empty.
        let system = CGEventFlags.maskCommand.rawValue
        let result = ModifierMath.releaseEventFlags(systemFlags: system, remainingSyntheticFlags: 0)
        XCTAssertEqual(result & CGEventFlags.maskCommand.rawValue, 0)
    }

    func testReleaseEventFlagsKeepsRemainingSyntheticManagedBits() {
        // Releasing ⌘ while keeping ⌥: caller passes remainingSyntheticFlags = ⌥-only.
        let remaining = CGEventFlags.maskAlternate.rawValue
        let result = ModifierMath.releaseEventFlags(systemFlags: 0, remainingSyntheticFlags: remaining)
        XCTAssertEqual(result & CGEventFlags.maskAlternate.rawValue, CGEventFlags.maskAlternate.rawValue)
        XCTAssertEqual(result & CGEventFlags.maskCommand.rawValue, 0)
    }

    func testReleaseEventFlagsIgnoresNonManagedBitsFromRemainingSynth() {
        // Defensive: if a caller accidentally passes non-managed bits in
        // remainingSyntheticFlags, releaseEventFlags must not surface them.
        let remaining = CGEventFlags.maskAlphaShift.rawValue
        let result = ModifierMath.releaseEventFlags(systemFlags: 0, remainingSyntheticFlags: remaining)
        XCTAssertEqual(result & CGEventFlags.maskAlphaShift.rawValue, 0)
    }

    // MARK: - excessSyntheticBits

    func testExcessIsEmptyWhenGroundTruthMatchesExpected() {
        let mask = CGEventFlags.maskCommand.rawValue | CGEventFlags.maskShift.rawValue
        XCTAssertEqual(ModifierMath.excessSyntheticBits(groundTruth: mask, expected: mask), 0)
    }

    func testExcessIdentifiesOrphanedBits() {
        // Tool change: was holding ⌘+⌥; new tool only justifies ⌘. ⌥ is orphaned.
        let ground = CGEventFlags.maskCommand.rawValue | CGEventFlags.maskAlternate.rawValue
        let expected = CGEventFlags.maskCommand.rawValue
        let excess = ModifierMath.excessSyntheticBits(groundTruth: ground, expected: expected)
        XCTAssertEqual(excess, CGEventFlags.maskAlternate.rawValue)
    }

    func testExcessIgnoresNonManagedBitsInGroundTruth() {
        // Should never happen in practice (we never set non-managed bits in
        // groundTruth), but be defensive: if it does, don't flag them as excess.
        let ground = CGEventFlags.maskAlphaShift.rawValue
        let excess = ModifierMath.excessSyntheticBits(groundTruth: ground, expected: 0)
        XCTAssertEqual(excess, 0)
    }

    // MARK: - currentEventFlags

    func testCurrentEventFlagsUnionsPhysicalAndSyntheticForManagedBits() {
        // Physical ⌘ via the tap cache; synthetic ⌥ via groundTruth; should see both.
        let result = ModifierMath.currentEventFlags(
            systemFlags: 0,
            tapPhysicalManaged: CGEventFlags.maskCommand.rawValue,
            syntheticFlags: CGEventFlags.maskAlternate.rawValue)
        XCTAssertEqual(result & CGEventFlags.maskCommand.rawValue, CGEventFlags.maskCommand.rawValue)
        XCTAssertEqual(result & CGEventFlags.maskAlternate.rawValue, CGEventFlags.maskAlternate.rawValue)
    }

    func testCurrentEventFlagsPreservesNonManagedBits() {
        // CapsLock set in system; result must keep it.
        let result = ModifierMath.currentEventFlags(
            systemFlags: CGEventFlags.maskAlphaShift.rawValue,
            tapPhysicalManaged: 0,
            syntheticFlags: 0)
        XCTAssertEqual(result & CGEventFlags.maskAlphaShift.rawValue, CGEventFlags.maskAlphaShift.rawValue)
    }

    func testCurrentEventFlagsIgnoresSystemManagedBits() {
        // System reports ⌘ set (e.g. lag in hidSystemState); since neither the tap
        // cache nor synthetic state shows ⌘, the result must NOT include it.
        // This is the entire point of the cache: stale system state cannot leak through.
        let result = ModifierMath.currentEventFlags(
            systemFlags: CGEventFlags.maskCommand.rawValue,
            tapPhysicalManaged: 0,
            syntheticFlags: 0)
        XCTAssertEqual(result & CGEventFlags.maskCommand.rawValue, 0)
    }

    // MARK: - Device-dependent bits

    func testManagedMaskIncludesDeviceBits() {
        // The left-hand device bits ride along with every synthetic modifier,
        // so release math must own them too.
        XCTAssertEqual(
            ModifierMath.managedMask & ModifierMath.deviceBitsMask,
            ModifierMath.deviceBitsMask)
    }

    func testLeftDeviceBitsMapping() {
        XCTAssertEqual(
            ModifierMath.leftDeviceBits(for: CGEventFlags.maskCommand.rawValue),
            ModifierMath.deviceLeftCommand)
        XCTAssertEqual(
            ModifierMath.leftDeviceBits(for: CGEventFlags.maskShift.rawValue),
            ModifierMath.deviceLeftShift)
        XCTAssertEqual(
            ModifierMath.leftDeviceBits(for: CGEventFlags.maskAlternate.rawValue),
            ModifierMath.deviceLeftOption)
        XCTAssertEqual(
            ModifierMath.leftDeviceBits(for: CGEventFlags.maskControl.rawValue),
            ModifierMath.deviceLeftControl)
        XCTAssertEqual(ModifierMath.leftDeviceBits(for: 0), 0)
    }

    func testCurrentEventFlagsAddsDeviceBitForSyntheticCommand() {
        // A synthetic ⌘ must look like a real left-⌘ event: 0x100000 | 0x8.
        let result = ModifierMath.currentEventFlags(
            systemFlags: 0, tapPhysicalManaged: 0,
            syntheticFlags: CGEventFlags.maskCommand.rawValue)
        XCTAssertEqual(
            result & ModifierMath.deviceLeftCommand, ModifierMath.deviceLeftCommand)
    }

    func testReleaseEventFlagsClearsDeviceBitWithItsModifier() {
        // System still shows the released ⌘'s device bit (latched from our own
        // earlier down event); the release must clear it, not preserve it.
        let system = CGEventFlags.maskCommand.rawValue | ModifierMath.deviceLeftCommand
        let result = ModifierMath.releaseEventFlags(systemFlags: system, remainingSyntheticFlags: 0)
        XCTAssertEqual(result & ModifierMath.deviceLeftCommand, 0)
        XCTAssertEqual(result & CGEventFlags.maskCommand.rawValue, 0)
    }

    func testReleaseEventFlagsKeepsDeviceBitOfRemainingModifier() {
        let remaining = CGEventFlags.maskAlternate.rawValue
        let result = ModifierMath.releaseEventFlags(systemFlags: 0, remainingSyntheticFlags: remaining)
        XCTAssertEqual(
            result & ModifierMath.deviceLeftOption, ModifierMath.deviceLeftOption)
    }

    // MARK: - shouldUpdatePhysicalCache

    func testShouldUpdateCacheTrueForHIDSystem() {
        XCTAssertTrue(
            ModifierMath.shouldUpdatePhysicalCache(
                sourceStateID: CGEventSourceStateID.hidSystemState.rawValue))
    }

    func testShouldUpdateCacheFalseForPrivateState() {
        // Our own posts use a private source state ID; cache must ignore them.
        XCTAssertFalse(
            ModifierMath.shouldUpdatePhysicalCache(
                sourceStateID: CGEventSourceStateID.privateState.rawValue))
    }

    func testShouldUpdateCacheFalseForUnknownIDs() {
        XCTAssertFalse(ModifierMath.shouldUpdatePhysicalCache(sourceStateID: -1))
        XCTAssertFalse(ModifierMath.shouldUpdatePhysicalCache(sourceStateID: 999))
    }

    // MARK: - physicalCacheIsCurrent

    func testCacheIsCurrentWhenUpdatedAfterReport() {
        XCTAssertTrue(
            ModifierMath.physicalCacheIsCurrent(
                reportTimestampNs: 1_000, cacheUpdatedAtNs: 2_000))
    }

    func testCacheIsStaleWhenReportIsNewerThanCache() {
        // Report postdates the last keyboard update we saw, so a flagsChanged
        // may be queued behind it — the window behind issue #18.
        XCTAssertFalse(
            ModifierMath.physicalCacheIsCurrent(
                reportTimestampNs: 2_000, cacheUpdatedAtNs: 1_000))
    }

    func testCacheIsCurrentOnExactTie() {
        // A tie means the cache was written for this very report; treating it
        // as stale would drop bits whenever both land in the same nanosecond.
        XCTAssertTrue(
            ModifierMath.physicalCacheIsCurrent(
                reportTimestampNs: 1_000, cacheUpdatedAtNs: 1_000))
    }

    func testCacheIsAssumedCurrentWhenEitherTimestampMissing() {
        // Timer-fired posts carry no report stamp, and the cache has none before
        // the first keyboard event. Neither is evidence of staleness.
        XCTAssertTrue(
            ModifierMath.physicalCacheIsCurrent(
                reportTimestampNs: 0, cacheUpdatedAtNs: 5_000))
        XCTAssertTrue(
            ModifierMath.physicalCacheIsCurrent(
                reportTimestampNs: 5_000, cacheUpdatedAtNs: 0))
    }

    /// The tap delivers each `flagsChanged` more than once — three times, ~90µs
    /// apart, in the 2026-09-22 measurement. Stamping with the event's own time
    /// makes those duplicates write the same value, so a report that fell between
    /// two deliveries is judged against when the key moved rather than against
    /// whichever delivery happened to land last.
    func testRepeatedDeliveriesOfOneEventJudgeAReportIdentically() {
        let keyChangedAtNs: UInt64 = 1_000
        let reportAfterKeyNs: UInt64 = 1_500
        for _ in 0..<3 {
            XCTAssertTrue(
                ModifierMath.physicalCacheIsCurrent(
                    reportTimestampNs: reportAfterKeyNs,
                    cacheUpdatedAtNs: keyChangedAtNs + 2_000),
                "a cache written after the report vouches for it")
        }
        // A report predating the key change is never vouched for, however many
        // times the event is delivered.
        for _ in 0..<3 {
            XCTAssertFalse(
                ModifierMath.physicalCacheIsCurrent(
                    reportTimestampNs: reportAfterKeyNs,
                    cacheUpdatedAtNs: keyChangedAtNs),
                "a cache describing the keyboard before the report cannot vouch")
        }
    }

    // MARK: - physicalCacheAgrees

    /// Shift held since before the drag: the cache is older than every
    /// report, but the system agrees with it, so Shift must ride along.
    func testHeldModifierAgreesInSteadyState() {
        let shift = CGEventFlags.maskShift.rawValue
        XCTAssertTrue(ModifierMath.physicalCacheAgrees(
            systemFlags: shift, tapPhysicalManaged: shift, syntheticFlags: 0))
    }

    /// A press the tap hasn't delivered yet: the system has it, the cache doesn't.
    func testPendingChangeDisagrees() {
        let shift = CGEventFlags.maskShift.rawValue
        XCTAssertFalse(ModifierMath.physicalCacheAgrees(
            systemFlags: shift, tapPhysicalManaged: 0, syntheticFlags: 0))
        XCTAssertFalse(ModifierMath.physicalCacheAgrees(
            systemFlags: 0, tapPhysicalManaged: shift, syntheticFlags: 0))
    }

    /// Our own synthetic Option shows up in the system state; it must not
    /// read as a pending physical change.
    func testSyntheticBitsAreIgnored() {
        let option = CGEventFlags.maskAlternate.rawValue
        let shift = CGEventFlags.maskShift.rawValue
        XCTAssertTrue(ModifierMath.physicalCacheAgrees(
            systemFlags: option | shift, tapPhysicalManaged: shift, syntheticFlags: option))
    }

    /// Non-managed bits (Caps Lock, device-dependent side bits) don't count.
    func testUnmanagedBitsAreIgnored() {
        XCTAssertTrue(ModifierMath.physicalCacheAgrees(
            systemFlags: CGEventFlags.maskAlphaShift.rawValue | 0x2,
            tapPhysicalManaged: 0, syntheticFlags: 0))
    }

    // MARK: - moveEventFlags

    func testMoveEventFlagsIncludesPhysicalWhenCacheIsCurrent() {
        let result = ModifierMath.moveEventFlags(
            tapPhysicalManaged: CGEventFlags.maskCommand.rawValue,
            syntheticFlags: 0,
            physicalCacheIsCurrent: true)
        XCTAssertEqual(
            result & CGEventFlags.maskCommand.rawValue,
            CGEventFlags.maskCommand.rawValue)
    }

    func testMoveEventFlagsDropsPhysicalWhenCacheIsStale() {
        // Never assert a stale physical bit: omitting it lets the next report
        // correct the record, asserting it wrongly does not.
        let result = ModifierMath.moveEventFlags(
            tapPhysicalManaged: CGEventFlags.maskCommand.rawValue,
            syntheticFlags: 0,
            physicalCacheIsCurrent: false)
        XCTAssertEqual(result, 0)
    }

    func testMoveEventFlagsKeepsSyntheticBitsWhenCacheIsStale() {
        // Synthetic bits are our own state, not a cached observation, so a held
        // barrel-button modifier must survive a stale physical cache.
        let result = ModifierMath.moveEventFlags(
            tapPhysicalManaged: CGEventFlags.maskCommand.rawValue,
            syntheticFlags: CGEventFlags.maskAlternate.rawValue,
            physicalCacheIsCurrent: false)
        XCTAssertEqual(
            result & CGEventFlags.maskAlternate.rawValue,
            CGEventFlags.maskAlternate.rawValue)
        XCTAssertEqual(
            result & ModifierMath.deviceLeftOption, ModifierMath.deviceLeftOption)
        XCTAssertEqual(result & CGEventFlags.maskCommand.rawValue, 0)
    }

    func testMoveEventFlagsMatchesLegacyCompositionWhenCurrent() {
        // No-regression guard: a current cache must equal what the
        // pre-staleness-gate expression produced.
        let phys = CGEventFlags.maskShift.rawValue
        let synth = CGEventFlags.maskCommand.rawValue
        let legacy = (phys & ModifierMath.managedMask)
            | synth
            | ModifierMath.leftDeviceBits(for: synth)
        let result = ModifierMath.moveEventFlags(
            tapPhysicalManaged: phys,
            syntheticFlags: synth,
            physicalCacheIsCurrent: true)
        XCTAssertEqual(result, legacy)
    }

    func testMoveEventFlagsNeverEmitsBitsOutsideManagedMask() {
        let result = ModifierMath.moveEventFlags(
            tapPhysicalManaged: ~0,
            syntheticFlags: ~0,
            physicalCacheIsCurrent: true)
        XCTAssertEqual(result & ~ModifierMath.managedMask, 0)
    }
}
