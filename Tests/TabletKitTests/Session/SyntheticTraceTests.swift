// TabletKit — HID decoder layer for drawing tablets
// SPDX-FileCopyrightText: 2026 TabletKit contributors
// SPDX-License-Identifier: MPL-2.0
//
// Replays the made-up traces in Tests/Fixtures/Traces through a session, as
// the driver runs one, and compares what each report decodes to with the
// trace's .expected.txt. The scripts in tools/traces write the traces.
//
// UPDATE_GOLDENS=1 rewrites the expected files; say in the commit what
// changed and why.
import XCTest
@testable import TabletKit

@MainActor
final class SyntheticTraceTests: XCTestCase {

    private static var directory: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/Traces")
    }

    // MARK: - Misreads (tools/traces/make-pth860-misreads.py)

    private static let penA: UInt32 = 0x5A5A_5A5A
    private static let penB: UInt32 = 0x3C3C_3C3C
    private static let artPen: UInt32 = 0x0F0F_0F0F

    /// Eight sessions, so eight tool enters, each naming a real pen and its
    /// real tool code, whatever the tablet misread.
    private func checkMisreads(_ name: String) throws {
        let events = try replay(name)
        let enters = events.compactMap { event -> ToolIdentity? in
            guard case .tool(let t) = event, t.phase == .enter else { return nil }
            return t.identity
        }
        let expected: [(UInt32, UInt16)] = [
            (Self.penA, 0x0842), (Self.penA, 0x0842), (Self.penA, 0x0842), (Self.penA, 0x0842),
            (Self.penB, 0x0842), (Self.artPen, 0x0804), (Self.artPen, 0x0804), (Self.penA, 0x0842),
        ]
        XCTAssertEqual(enters.map(\.serial), expected.map(\.0), "\(name): tool enter serials")
        XCTAssertEqual(enters.map(\.toolCode), expected.map(\.1), "\(name): tool enter codes")
    }

    func testUSBMisreadsResolveToThePen() throws {
        try checkMisreads("pth860-usb-misreads")
    }

    func testBluetoothMisreadsResolveToThePen() throws {
        try checkMisreads("pth860-bt-misreads")
    }

    // MARK: - Replay

    /// Plays one trace, checks its output against the expected file, and
    /// returns every event the session delivered.
    private func replay(_ name: String) throws -> [TabletEvent] {
        let trace = Self.directory.appendingPathComponent("\(name).jsonl")
        let recording = try ReplayRecording(trace: String(contentsOf: trace, encoding: .utf8))
        let backend = ReplayBackend(recording)
        let delegate = RecordingDelegate()
        let session = TabletSession(backend: backend, delegate: delegate)
        session.start()
        var all: [TabletEvent] = []
        var lines: [String] = []
        for (n, event) in recording.events.enumerated() {
            delegate.lastBatch = []
            backend.play(through: n + 1)
            guard case .report = event else { continue }
            all += delegate.lastBatch
            for decoded in delegate.lastBatch {
                lines.append("\(n) \(goldenDescription(decoded).text)")
            }
        }
        session.stop()
        XCTAssertFalse(lines.isEmpty, "\(name): nothing decoded")

        let output = (delegate.log + lines).joined(separator: "\n") + "\n"
        let expectedURL = Self.directory.appendingPathComponent("\(name).expected.txt")
        if ProcessInfo.processInfo.environment["UPDATE_GOLDENS"] == "1" {
            try output.write(to: expectedURL, atomically: true, encoding: .utf8)
            return all
        }
        let stored = try String(contentsOf: expectedURL, encoding: .utf8)
        if stored != output {
            let old = stored.split(separator: "\n", omittingEmptySubsequences: false)
            let new = output.split(separator: "\n", omittingEmptySubsequences: false)
            let first = zip(old, new).enumerated().first { $0.element.0 != $0.element.1 }?.offset
                ?? min(old.count, new.count)
            let was = first < old.count ? String(old[first]) : "(end)"
            let now = first < new.count ? String(new[first]) : "(end)"
            XCTFail("\(name): output differs from line \(first + 1)\n- \(was)\n+ \(now)")
        }
        return all
    }
}
