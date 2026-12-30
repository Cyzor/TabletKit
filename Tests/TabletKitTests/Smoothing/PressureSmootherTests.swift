// TabletKit — HID decoder layer for drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: MPL-2.0

import XCTest

@testable import TabletKit

final class PressureSmootherTests: XCTestCase {

    /// The invariant that makes this filter safe to ship as a drop-in:
    /// strength=0 must be bit-for-bit identical to raw input.
    func testStrengthZeroIsExactPassthrough() {
        var s = PressureSmoother()
        s.smoothingStrength = 0.0
        _ = s.applySmoothing(rawPressure: 0.02, strokeStarting: true, dt: 1.0 / 133.0)
        for p in [0.02, 0.021, 0.3, 0.019, 0.9] {
            XCTAssertEqual(s.applySmoothing(rawPressure: p, strokeStarting: false, dt: 1.0 / 133.0), p)
        }
    }

    /// A new stroke's first sample must not be delayed by a fade-in — the
    /// initial line width should track the pen's actual starting pressure.
    func testStrokeStartAdoptsRawVerbatim() {
        var s = PressureSmoother()
        s.smoothingStrength = 1.0
        _ = s.applySmoothing(rawPressure: 0.5, strokeStarting: true, dt: 1.0 / 133.0)
        _ = s.applySmoothing(rawPressure: 0.5, strokeStarting: false, dt: 1.0 / 133.0)
        // New stroke begins at a very different pressure — should snap, not slide.
        let out = s.applySmoothing(rawPressure: 0.05, strokeStarting: true, dt: 1.0 / 133.0)
        XCTAssertEqual(out, 0.05)
    }

    /// The core adaptive property: the same jitter amplitude riding on light
    /// pressure should be damped more than on firm pressure, since firm
    /// pressure's cutoff is pinned near the ceiling regardless of strength.
    func testLightPressureIsDampenedMoreThanFirmPressure() {
        func residualAmplitude(basePressure: Double) -> Double {
            var s = PressureSmoother()
            s.smoothingStrength = 1.0
            _ = s.applySmoothing(rawPressure: basePressure, strokeStarting: true, dt: 1.0 / 133.0)
            var maxResidual = 0.0
            for i in 0..<40 {
                let jitter = (i % 2 == 0) ? 0.02 : -0.02
                let out = s.applySmoothing(
                    rawPressure: basePressure + jitter, strokeStarting: false, dt: 1.0 / 133.0)
                if i > 20 {  // skip warm-up
                    maxResidual = max(maxResidual, (out - basePressure).magnitude)
                }
            }
            return maxResidual
        }

        let lightResidual = residualAmplitude(basePressure: 0.03)
        let firmResidual = residualAmplitude(basePressure: 0.8)
        XCTAssertLessThan(lightResidual, firmResidual)
    }

    /// Each quarter of the strength range should calm a light stroke by a
    /// clear step, rather than all of it arriving near the top.
    func testStrengthSpreadsEvenlyAcrossItsRange() {
        func residualAmplitude(strength: Double) -> Double {
            var s = PressureSmoother()
            s.smoothingStrength = strength
            var lowest = 1.0, highest = 0.0
            for i in 0..<200 {
                let raw = 0.05 + (i % 2 == 0 ? 0.01 : -0.01)
                let out = s.applySmoothing(rawPressure: raw, strokeStarting: i == 0, dt: 1.0 / 200.0)
                if i > 100 {
                    lowest = min(lowest, out)
                    highest = max(highest, out)
                }
            }
            return (highest - lowest) / 0.02
        }
        let residuals = [0, 0.25, 0.5, 0.75, 1].map(residualAmplitude)
        for (weaker, stronger) in zip(residuals, residuals.dropFirst()) {
            XCTAssertGreaterThan(weaker - stronger, 0.05, "\(residuals)")
        }
        XCTAssertLessThan(residuals[2], 0.75, "half strength should already show")
    }

    func testResetClearsHistoryButPreservesStrength() {
        var s = PressureSmoother()
        s.smoothingStrength = 0.6
        _ = s.applySmoothing(rawPressure: 0.5, strokeStarting: true, dt: 1.0 / 133.0)
        _ = s.applySmoothing(rawPressure: 0.5, strokeStarting: false, dt: 1.0 / 133.0)
        XCTAssertTrue(s.smoothedPressure > 0)

        s.reset()

        XCTAssertEqual(s.smoothingStrength, 0.6)
        // Post-reset sample without strokeStarting should still snap, since
        // reset cleared hasSmoothedPressure.
        let out = s.applySmoothing(rawPressure: 0.9, strokeStarting: false, dt: 1.0 / 133.0)
        XCTAssertEqual(out, 0.9)
    }
}
