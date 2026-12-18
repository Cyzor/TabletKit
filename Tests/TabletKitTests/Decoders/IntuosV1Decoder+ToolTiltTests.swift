// TabletKit — HID decoder layer for drawing tablets
// SPDX-FileCopyrightText: 2026 TabletKit contributors
// SPDX-License-Identifier: MPL-2.0
//
// Tilt for pens without a tilt sensor. The CTH-690's Intuos Pen (0x08E2)
// leaves bytes 7–8 empty apart from pressure bits, which decode as the pen
// lying flat on both axes. The pen packet below is the first pen report of
// our own CTH-690 discovery capture (2026-07-03); the tool change uses the
// tool-code bytes seen there, with the serial zeroed.
import XCTest

@testable import TabletKit

final class IntuosV1DecoderToolTiltTests: XCTestCase {

    private let cth690 = WacomDeviceRegistry.spec(for: 0x033E)!

    private let penPacket: [UInt8] = [0x10, 0xE0, 0x10, 0x82, 0x15, 0x4F, 0x00, 0x00, 0x00, 0xFF]

    /// Tool change for `toolCode`, serial 0.
    private func toolChange(_ toolCode: UInt16) -> [UInt8] {
        [0x10, 0xC2, UInt8(toolCode >> 4), UInt8((toolCode & 0x0F) << 4), 0, 0, 0, 0, 0, 0]
    }

    private func decode(_ reports: [[UInt8]]) -> [DecodeResult] {
        var state = IntuosV1Decoder.State()
        return reports.flatMap { bytes in
            HIDReport.withReport(bytes) { report in
                IntuosV1Decoder().decode(
                    report: report, spec: cth690.digitizerSpec, state: &state,
                    deviceFamily: cth690.family)
            }
        }
    }

    private func penPoints(_ results: [DecodeResult]) -> [TabletPoint] {
        results.compactMap { if case .pen(let p) = $0 { return p } else { return nil } }
    }

    func testIntuosPenReportsNoTilt() throws {
        let point = try XCTUnwrap(penPoints(decode([toolChange(0x08E2), penPacket])).last)
        XCTAssertEqual(point.tiltX, 0)
        XCTAssertEqual(point.tiltY, 0)
        XCTAssertEqual(point.x, 0x1082 << 1 | 1)
        XCTAssertEqual(point.y, 0x154F << 1 | 1)
    }

    func testIntuosPenIsSupportedOnItsTablet() {
        let results = decode([toolChange(0x08E2)])
        XCTAssertFalse(results.contains { if case .toolCompatibility = $0 { return true } else { return false } })
    }

    /// A pen with tilt still reads it from the same bytes.
    func testGripPenKeepsTilt() throws {
        let point = try XCTUnwrap(penPoints(decode([toolChange(0x0802), penPacket])).last)
        XCTAssertEqual(point.tiltX, -64.0 / 63.0)
        XCTAssertEqual(point.tiltY, -64.0 / 63.0)
    }

    /// An unknown pen keeps reading tilt, as before the catalog knew any pen without it.
    func testUnknownPenKeepsTilt() throws {
        let point = try XCTUnwrap(penPoints(decode([toolChange(0x0FF2), penPacket])).last)
        XCTAssertEqual(point.tiltX, -64.0 / 63.0)
    }
}
