// TabletKit — HID decoder layer for drawing tablets
// SPDX-FileCopyrightText: 2026 TabletKit contributors
// SPDX-License-Identifier: MPL-2.0
//
// Tests for the shared wireless-status helper used by the IntuosV1 family
// over the ACK-40401 RF dongle.
import XCTest
@testable import TabletKit

final class BLEReportDecodingTests: XCTestCase {

    private func decode(_ bytes: [UInt8]) -> [DecodeResult] {
        HIDReport.withReport(bytes) { report in
            decodeWirelessReport(report: report)
        }
    }

    func testShortReportReturnsEmpty() {
        XCTAssertTrue(decode([]).isEmpty)
        XCTAssertTrue(decode([0x80]).isEmpty)
    }

    func testActiveBitSetEmitsActive() {
        let results = decode([0x80, 0x01])
        guard case .wireless(let s)? = results.first, case .active = s else {
            return XCTFail("Expected .wireless(.active), got \(results)")
        }
    }

    func testActiveBitClearEmitsLost() {
        let results = decode([0x80, 0x00])
        guard case .wireless(let s)? = results.first, case .lost = s else {
            return XCTFail("Expected .wireless(.lost), got \(results)")
        }
    }
}
