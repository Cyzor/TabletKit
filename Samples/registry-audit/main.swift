// TabletKit — HID decoder layer for drawing tablets
// SPDX-FileCopyrightText: 2026 TabletKit contributors
// SPDX-License-Identifier: MPL-2.0
//
// registry-audit — lists the registry rows whose shape no other row shares
//
// A model that is alone in some trait, such as its pad layout, key count, or
// touch wiring, runs code no other model exercises. A mistake there stays
// hidden until an owner of that model reports it. This reads the compiled
// registry, so it sees what the decoders see, derived pad layouts included,
// and prints a review list: rows whose control layout is unique, weakest
// evidence first, then trait values that few rows share.
//
// A row on the list isn't wrong. It's where to compare against libwacom, the
// Linux driver, and captures first.
//
// Usage:
//     swift run registry-audit [--max-rows N] [--include-out-of-scope] [--json]
//
//   --max-rows N             A value is rare when at most N rows share it.
//                            Default 2.
//   --include-out-of-scope   Also audit models left out of gap lists.
//   --json                   Print every row's traits instead of the report.

import Foundation
import TabletKit

// MARK: - Options

var maxRows = 2
var includeOutOfScope = false
var printJSON = false
var arguments = CommandLine.arguments.dropFirst()
while let argument = arguments.popFirst() {
    switch argument {
    case "--max-rows":
        guard let value = arguments.popFirst().flatMap(Int.init), value > 0 else {
            fputs("registry-audit: --max-rows needs a positive number\n", stderr)
            exit(2)
        }
        maxRows = value
    case "--include-out-of-scope": includeOutOfScope = true
    case "--json": printJSON = true
    case "-h", "--help":
        print("Usage: registry-audit [--max-rows N] [--include-out-of-scope] [--json]")
        exit(0)
    default:
        fputs("registry-audit: unknown option \(argument)\n", stderr)
        exit(2)
    }
}

// MARK: - Traits

/// The traits that decide which code paths a row takes. Sizes and ranges
/// are left out: every model has its own, and the dimension audits in
/// tools/ check them against the kernel.
struct Trait {
    let key: String
    let value: String
    /// Part of the control layout: keys, rings, strips, dials, and touch.
    let isControl: Bool
    /// The value most rows have; descriptions leave it out.
    let isPlain: Bool
}

func hex(_ bytes: [UInt8]) -> String {
    bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
}

func describe(_ steps: [InitStep]) -> String {
    guard !steps.isEmpty else { return "none" }
    return steps.map { step in
        switch step {
        case .featureReport(let bytes): "feature \(hex(bytes))"
        case .outputReport(let bytes): "output \(hex(bytes))"
        case .delay(let seconds): "wait \(Int(seconds * 1000)) ms"
        case .stringDescriptor(let index): "string \(index)"
        }
    }.joined(separator: ", ")
}

func traits(of spec: TabletSpec) -> [Trait] {
    let digitizer = spec.digitizerSpec
    let padLayout: String = switch spec.format {
    case .cintiqV1: "\(digitizer.cintiqPadLayout)"
    case .intuosV2: "\(digitizer.intuosV2PadLayout)"
    default: "none"
    }
    let ring = !spec.hasTouchRing ? "none" : spec.hasDualRings ? "dual" : "single"
    let touch = !spec.hasFingerTouch ? "none"
        : "\(spec.maxTouchContacts) contacts" + (spec.touchCompanionPID == nil ? "" : " via companion")
    func control(_ key: String, _ value: String, plain: String) -> Trait {
        Trait(key: key, value: value, isControl: true, isPlain: value == plain)
    }
    func other(_ key: String, _ value: String, plain: String) -> Trait {
        Trait(key: key, value: value, isControl: false, isPlain: value == plain)
    }
    return [
        control("format", spec.format.rawValue, plain: ""),
        control("pad layout", padLayout, plain: "none"),
        control("keys", "\(spec.buttonCount)", plain: "0"),
        control("bezel keys", "\(spec.bezelButtonCount)", plain: "0"),
        control("ring", ring, plain: "none"),
        control("dial", spec.hasMechanicalDial ? "mechanical" : "none", plain: "none"),
        control("ring slots", "\(spec.ringSlotCount)", plain: "4"),
        control("strips", "\(spec.touchStripCount)", plain: "0"),
        control("key displays", spec.hasKeyOLEDs ? "yes" : "no", plain: "no"),
        control("touch", touch, plain: "none"),
        control("LED companion", spec.ledCompanionPID == nil ? "no" : "yes", plain: "no"),
        control("pen display", spec.isPenDisplay ? "yes" : "no", plain: "no"),
        other("family", spec.family.rawValue, plain: ""),
        other("pressure levels", "\(spec.maxPressure + 1)", plain: ""),
        other("eraser", spec.hasEraser ? "yes" : "no", plain: "yes"),
        other("tilt", spec.hasTilt ? "yes" : "no", plain: "yes"),
        other("init", describe(spec.initSteps), plain: "feature 02 02"),
        other("touch init", describe(spec.touchCompanionInitSteps), plain: "none"),
        other("seizes USB", spec.seizeUSB ? "yes" : "no", plain: ""),
        other("matched by name", spec.productStringMatch == nil ? "no" : "yes", plain: "no"),
    ]
}

/// The weakest evidence among the controls a row claims, or nil when it
/// claims none.
func controlEvidence(of spec: TabletSpec) -> EvidenceLevel? {
    let controls: Set<TabletFeature> = [.tabletButtons, .ring, .strips, .dial, .keyDisplays, .touch]
    return spec.evidence.filter { controls.contains($0.key) }.map(\.value.level).min()
}

func label(_ level: EvidenceLevel?) -> String {
    guard let level else { return "no controls" }
    return "controls \(level)"
}

struct Row {
    let spec: TabletSpec
    let traits: [Trait]
    var pid: String { String(format: "0x%04X", spec.productID) }
    var title: String { "\(pid)  \(spec.name)" }
    var controlKey: String {
        traits.filter(\.isControl).map { "\($0.key)=\($0.value)" }.joined(separator: "|")
    }
    /// The row's control layout in words, leaving out plain values.
    var controlSummary: String {
        let parts = traits.filter { $0.isControl && !$0.isPlain }.map { trait in
            switch trait.key {
            case "format": trait.value
            case "pen display": "pen display"
            case "key displays": "key displays"
            case "LED companion": "LED companion"
            default: "\(trait.key) \(trait.value)"
            }
        }
        return parts.joined(separator: ", ")
    }
}

// MARK: - Rows

let allRows = WacomDeviceRegistry.knownDevices.map { Row(spec: $0, traits: traits(of: $0)) }
let rows = allRows.filter { includeOutOfScope || $0.spec.scope == .inScope }

if printJSON {
    let objects: [[String: Any]] = rows.map { row in
        var traitObject: [String: String] = [:]
        for trait in row.traits { traitObject[trait.key] = trait.value }
        return [
            "productID": row.pid,
            "name": row.spec.name,
            "confidence": "\(row.spec.confidence)",
            "controlEvidence": controlEvidence(of: row.spec).map { "\($0)" } ?? NSNull(),
            "traits": traitObject,
        ]
    }
    let data = try JSONSerialization.data(withJSONObject: objects, options: [.prettyPrinted, .sortedKeys])
    FileHandle.standardOutput.write(data + Data("\n".utf8))
    exit(0)
}

// MARK: - Report

let verified = rows.filter { $0.spec.confidence == .verified }.count
let leftOut = allRows.count - rows.count
print("registry-audit: \(rows.count) rows, \(verified) verified"
      + (leftOut > 0 ? "; \(leftOut) out of scope left out (--include-out-of-scope)" : ""))

func evidenceOrder(_ a: Row, _ b: Row) -> Bool {
    let ea = controlEvidence(of: a.spec), eb = controlEvidence(of: b.spec)
    if ea != eb {
        // Rows without controls sort last; among the rest, weakest first.
        guard let ea else { return false }
        guard let eb else { return true }
        return ea < eb
    }
    return a.spec.productID < b.spec.productID
}

let byLayout = Dictionary(grouping: rows, by: \.controlKey)
let oneOffs = byLayout.values.filter { $0.count == 1 }.map { $0[0] }.sorted(by: evidenceOrder)
print("\nControl layouts no other row shares (\(oneOffs.count)), weakest evidence first\n")
for row in oneOffs {
    print("  \(row.title)")
    print("      \(row.spec.confidence); \(label(controlEvidence(of: row.spec)))")
    print("      \(row.controlSummary)")
}

print("\nValues at most \(maxRows) rows share\n")
let keys = rows.first?.traits.map(\.key) ?? []
var rareCount = 0
for key in keys {
    let groups = Dictionary(grouping: rows) { row in row.traits.first { $0.key == key }!.value }
    // Numbers in order: 5 before 11.
    let sorted = groups.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
    for (value, members) in sorted where members.count <= maxRows {
        rareCount += 1
        print("  \(key) = \(value)")
        for row in members.sorted(by: evidenceOrder) {
            print("      \(row.title)  (\(row.spec.confidence); \(label(controlEvidence(of: row.spec))))")
        }
    }
}
if rareCount == 0 { print("  none") }
