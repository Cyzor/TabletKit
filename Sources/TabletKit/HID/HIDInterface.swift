// TabletKit — HID decoder layer for drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: MPL-2.0

import Foundation
import IOKit.hid

public enum HIDReportKind: Sendable {
    case input, output, feature
}

/// One HID interface of a tablet, as the code that drives it sees it.
///
/// The seam between TabletKit's device logic and the system's HID stack:
/// ``IOKitHIDInterface`` is the system implementation, and tests supply
/// their own.
public protocol HIDInterface: AnyObject, Sendable {
    var vendorID: Int { get }
    var productID: Int { get }
    var usagePage: Int { get }
    var usage: Int { get }
    /// The longest output report the interface declares, or 0.
    var maxOutputReportSize: Int { get }

    /// Sends a report. `bytes` starts with the report ID.
    func setReport(_ kind: HIDReportKind, bytes: [UInt8]) -> IOReturn
    /// Reads a report into a buffer of `length` bytes.
    func getReport(_ kind: HIDReportKind, id: UInt8, length: Int) -> (IOReturn, [UInt8])
    /// A USB string descriptor, header included, or `nil`.
    func readString(index: UInt8) -> [UInt8]?

    /// How the interface is connected, as the system names it, such as
    /// "USB" or "Bluetooth Low Energy".
    var transport: String { get }
    var productName: String? { get }
    var serialNumber: String? { get }
    var locationID: Int { get }
    /// The longest input report the interface declares, or 0.
    var maxInputReportSize: Int { get }
    /// Every usage page and usage its top-level collections declare.
    var usagePairs: [HIDUsagePair] { get }
    /// The raw report descriptor, or empty when the system doesn't expose one.
    var reportDescriptor: [UInt8] { get }

    /// Opens the interface and starts delivering its input reports on
    /// ``HIDThread``, each with the time it arrived, in nanoseconds of system
    /// uptime. The report's storage is valid only during the call.
    func open(seize: Bool, onReport: @escaping @Sendable (HIDReport, UInt64) -> Void) -> IOReturn
    /// Stops delivery and closes the interface.
    func close()
}

/// One usage page and usage a top-level collection declares.
public struct HIDUsagePair: Sendable, Equatable {
    public var page: Int
    public var usage: Int

    public init(page: Int, usage: Int) {
        self.page = page
        self.usage = usage
    }
}

extension HIDInterface {
    public var transport: String { "" }
    public var productName: String? { nil }
    public var serialNumber: String? { nil }
    public var locationID: Int { 0 }
    public var maxInputReportSize: Int { 0 }
    public var usagePairs: [HIDUsagePair] { [] }
    public var reportDescriptor: [UInt8] { [] }
    public func open(seize: Bool, onReport: @escaping @Sendable (HIDReport, UInt64) -> Void) -> IOReturn {
        kIOReturnUnsupported
    }
    public func close() {}
}

/// An ``HIDInterface`` backed by an `IOHIDDevice`.
///
/// `@unchecked Sendable`: IOKit's report calls are safe from any thread, and
/// the open state is touched only by `open` and `close`, which callers
/// never run at the same time.
public final class IOKitHIDInterface: HIDInterface, @unchecked Sendable {
    public let device: IOHIDDevice
    /// The open callback's state, while one is registered.
    private var sink: ReportSink?

    /// False for another reference to a service already read through one:
    /// it still takes writes, but reading it too would deliver every report
    /// twice.
    let readsInput: Bool

    public convenience init(_ device: IOHIDDevice) { self.init(device, readsInput: true) }

    init(_ device: IOHIDDevice, readsInput: Bool) {
        self.device = device
        self.readsInput = readsInput
    }

    public var vendorID: Int { hidIntProperty(device, kIOHIDVendorIDKey) }
    public var productID: Int { hidIntProperty(device, kIOHIDProductIDKey) }
    public var usagePage: Int { hidIntProperty(device, kIOHIDPrimaryUsagePageKey) }
    public var usage: Int { hidIntProperty(device, kIOHIDPrimaryUsageKey) }
    public var maxOutputReportSize: Int { hidIntProperty(device, kIOHIDMaxOutputReportSizeKey) }

    public func setReport(_ kind: HIDReportKind, bytes: [UInt8]) -> IOReturn {
        guard let id = bytes.first else { return kIOReturnBadArgument }
        return IOHIDDeviceSetReport(device, kind.ioKit, CFIndex(id), bytes, bytes.count)
    }

    public func getReport(_ kind: HIDReportKind, id: UInt8, length: Int) -> (IOReturn, [UInt8]) {
        var buffer = [UInt8](repeating: 0, count: length)
        buffer[0] = id
        var count = CFIndex(length)
        let ret = IOHIDDeviceGetReport(device, kind.ioKit, CFIndex(id), &buffer, &count)
        return (ret, Array(buffer.prefix(max(0, count))))
    }

    public func readString(index: UInt8) -> [UInt8]? {
        readStringDescriptor(device, index: index)
    }

    public var transport: String { stringProperty(kIOHIDTransportKey) ?? "" }
    public var productName: String? { stringProperty(kIOHIDProductKey) }
    public var serialNumber: String? { stringProperty(kIOHIDSerialNumberKey) }
    public var locationID: Int { hidIntProperty(device, kIOHIDLocationIDKey) }
    public var maxInputReportSize: Int { hidIntProperty(device, kIOHIDMaxInputReportSizeKey) }

    public var usagePairs: [HIDUsagePair] {
        let pairs = IOHIDDeviceGetProperty(device, kIOHIDDeviceUsagePairsKey as CFString) as? [[String: Any]] ?? []
        return pairs.compactMap { pair in
            guard let page = pair[kIOHIDDeviceUsagePageKey] as? Int,
                let usage = pair[kIOHIDDeviceUsageKey] as? Int
            else { return nil }
            return HIDUsagePair(page: page, usage: usage)
        }
    }

    public var reportDescriptor: [UInt8] {
        (IOHIDDeviceGetProperty(device, kIOHIDReportDescriptorKey as CFString) as? Data).map { Array($0) } ?? []
    }

    public func open(seize: Bool, onReport: @escaping @Sendable (HIDReport, UInt64) -> Void) -> IOReturn {
        let options = IOOptionBits(seize ? kIOHIDOptionsTypeSeizeDevice : kIOHIDOptionsTypeNone)
        let ret = IOHIDDeviceOpen(device, options)
        guard ret == kIOReturnSuccess, readsInput else { return ret }
        let sink = ReportSink(size: max(maxInputReportSize, 192), onReport: onReport)
        self.sink = sink
        IOHIDDeviceRegisterInputReportWithTimeStampCallback(
            device, sink.buffer, sink.size, Self.reportCallback, Unmanaged.passUnretained(sink).toOpaque())
        IOHIDDeviceScheduleWithRunLoop(device, HIDThread.shared.runLoop, RunLoop.Mode.common.rawValue as CFString)
        return ret
    }

    /// Stops delivery and closes the device, including an open this object
    /// didn't make, such as the HID manager's: a seize only takes effect on
    /// a device no one has open.
    public func close() {
        if let sink {
            IOHIDDeviceRegisterInputReportWithTimeStampCallback(device, sink.buffer, sink.size, nil, nil)
            IOHIDDeviceUnscheduleFromRunLoop(device, HIDThread.shared.runLoop, RunLoop.Mode.common.rawValue as CFString)
            self.sink = nil
            // A callback may be running on HIDThread right now. The block
            // keeps the sink and its buffer alive until after it returns.
            CFRunLoopPerformBlock(HIDThread.shared.runLoop, CFRunLoopMode.commonModes.rawValue) {
                withExtendedLifetime(sink) {}
            }
            CFRunLoopWakeUp(HIDThread.shared.runLoop)
        }
        IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    /// Converts the kernel's mach-tick report timestamps to nanoseconds.
    private static let nanosecondsPerMachTick: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom)
    }()

    private static let reportCallback: IOHIDReportWithTimeStampCallback = {
        context, _, _, _, _, report, length, timestamp in
        guard let context else { return }
        let sink = Unmanaged<ReportSink>.fromOpaque(context).takeUnretainedValue()
        let ns = timestamp == 0 ? 0 : UInt64(Double(timestamp) * nanosecondsPerMachTick)
        sink.onReport(HIDReport(pointer: report, count: length), ns)
    }

    private func stringProperty(_ key: String) -> String? {
        IOHIDDeviceGetProperty(device, key as CFString) as? String
    }
}

/// What one open of an ``IOKitHIDInterface`` hands IOKit's callback: the
/// report buffer and the handler, neither of which changes after open.
private final class ReportSink: @unchecked Sendable {
    let buffer: UnsafeMutablePointer<UInt8>
    let size: Int
    let onReport: @Sendable (HIDReport, UInt64) -> Void

    init(size: Int, onReport: @escaping @Sendable (HIDReport, UInt64) -> Void) {
        buffer = .allocate(capacity: size)
        buffer.initialize(repeating: 0, count: size)
        self.size = size
        self.onReport = onReport
    }

    deinit { buffer.deallocate() }
}

extension HIDReportKind {
    var ioKit: IOHIDReportType {
        switch self {
        case .input: kIOHIDReportTypeInput
        case .output: kIOHIDReportTypeOutput
        case .feature: kIOHIDReportTypeFeature
        }
    }
}
