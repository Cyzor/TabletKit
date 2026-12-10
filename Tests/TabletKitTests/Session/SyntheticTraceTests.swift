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

    // MARK: - Other traces

    /// Each ExpressKey presses and releases, key 2 stays down after the pen
    /// leaves, and the battery reports its change to charging and a percent.
    func testCTL4100BluetoothKeysAndBattery() throws {
        let events = try replay("ctl4100-bt")
        let keys = runs(events.compactMap { event -> [Bool]? in
            guard case .pad(let pad) = event else { return nil }
            return pad.buttons
        })
        let none = [false, false, false, false]
        func key(_ n: Int) -> [Bool] { (0..<4).map { $0 == n } }
        XCTAssertEqual(keys, [none, key(0), none, key(1), none, key(2), none, key(3), none, key(1), none])

        let leave = events.firstIndex { if case .pen(let p) = $0 { !p.inProximity } else { false } }
        let lastKey2 = events.lastIndex { if case .pad(let pad) = $0 { pad.buttons == key(1) } else { false } }
        XCTAssertNotNil(leave)
        XCTAssertGreaterThan(lastKey2 ?? 0, leave ?? .max, "key 2 still reads held after the pen leaves")

        let battery = runs(events.compactMap { event -> DeviceEvent.Battery? in
            guard case .device(let e) = event else { return nil }
            return e.battery
        })
        XCTAssertEqual(battery.map(\.percent), [21, 21, 22])
        XCTAssertEqual(battery.map(\.charging), [false, true, true])
    }

    /// The mouse enters once as a mouse, and its buttons arrive in order.
    func testKC100Buttons() throws {
        let events = try replay("pth860-kc100")
        let enters = events.compactMap { event -> ToolIdentity? in
            guard case .tool(let t) = event, t.phase == .enter else { return nil }
            return t.identity
        }
        XCTAssertEqual(enters.map(\.toolCode), [0x0806])
        XCTAssertEqual(enters.map(\.isMouse), [true])
        let buttons = events.compactMap { event -> UInt8? in
            guard case .device(let e) = event else { return nil }
            return e.mouseButtons
        }
        XCTAssertEqual(buttons, [1, 0, 2, 0, 4, 0, 1, 0])
    }

    /// Each barrel case shows as its own run of buttons and tip.
    func testCTL6100BarrelButtons() throws {
        let events = try replay("ctl6100-barrel")
        struct State: Equatable { var lower, upper, tip, inRange: Bool }
        let states = runs(events.compactMap { event -> State? in
            guard case .pen(let p) = event else { return nil }
            return State(lower: p.penButton1, upper: p.penButton2, tip: p.pressure > 0, inRange: p.inProximity)
        })
        let hover = State(lower: false, upper: false, tip: false, inRange: true)
        var lower = hover; lower.lower = true
        var upper = hover; upper.upper = true
        var tip = hover; tip.tip = true
        var lowerTip = lower; lowerTip.tip = true
        var upperTip = upper; upperTip.tip = true
        let out = State(lower: false, upper: false, tip: false, inRange: false)
        XCTAssertEqual(states, [
            hover, lower, hover,                      // 1
            lower, lowerTip, lower, hover,            // 2
            tip, upperTip, tip, hover,                // 3
            lower, hover,                             // 4
            upper, hover,                             // 5
            lower, lowerTip, tip, hover, tip, lowerTip, lower, hover,  // 6
            out,
        ])
    }

    /// `values` with repeats in a row folded into one.
    private func runs<T: Equatable>(_ values: [T]) -> [T] {
        values.reduce(into: []) { result, value in
            if result.last != value { result.append(value) }
        }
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
