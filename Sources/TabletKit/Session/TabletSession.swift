// TabletKit — HID decoder layer for drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: MPL-2.0

import Foundation
import IOKit
import OSLog

private let logger = Logger(subsystem: "com.cyzor.tabletkit", category: "session")

/// Finds tablets, connects them, and hands their events to a delegate.
///
/// Each interface the backend reports is gated by vendor, routed by what it
/// carries, and grouped: interfaces of one product and
/// transport share a ``TabletTransport``, and a tablet's transports share a
/// ``ConnectedTablet``. Interfaces that arrive before the one that takes
/// them are held until it does, and a touch sensor whose tablet never
/// appears is routed on its own after 10 seconds.
///
/// Three executors, as the delegate's methods say: the main actor for
/// lifecycle, the input thread for reports and events, and one output queue
/// per transport for the connect sequence and control writes. The main
/// thread must run its run loop, as an app does; a command-line tool calls
/// `RunLoop.main.run()`, not `dispatchMain()`.
@MainActor
public final class TabletSession {
    public private(set) weak var delegate: (any TabletSessionDelegate)?
    public private(set) var tablets: [ConnectedTablet] = []
    /// Interfaces routed to no driver here, which the delegate may drive itself.
    public private(set) var unclaimed: [any HIDInterface] = []
    /// Products routed as if the registry didn't know them. For testing
    /// the guesses for unknown tablets on a known one; set it before
    /// ``start()``.
    public var unregisteredProductIDs: Set<Int> = []
    /// Reads an unknown Wacom as any other maker's standard pen, from its
    /// descriptor alone. For testing that path on a Wacom.
    public var readsUnknownWacomAsGeneric = false
    /// Brands whose tablets the session switches on and reads as
    /// ``ReportFormat/ucLogic``, sized from their own answer. Experimental, and
    /// empty by default, which leaves these tablets to the standard pen
    /// path. Set it before ``start()``.
    public var experimentalTabletBrands: Set<TabletBrand> = []
    /// Reads Xencelabs pen tablets and displays as UGEE tablets, switched on
    /// and sized from their own answer. For testing that path on a Xencelabs.
    public var readsXencelabsAsUGEE = false
    /// How long a touch sensor waits for its tablet, or a watched interface
    /// for a sibling that decodes, before routing alone.
    package var heldSensorTimeout: TimeInterval = 10

    private let backend: any HIDBackend
    private var transportOf: [ObjectIdentifier: TabletTransport] = [:]
    private var ledInterfaces: Set<ObjectIdentifier> = []
    private var heldSiblings = HeldInterfaces<Holder>()
    private var heldSensors = HeldInterfaces<Holder>()
    /// Interfaces of a tablet whose switch-on hasn't been answered yet.
    private var switchingOn: [DeviceInstanceKey: [any HIDInterface]] = [:]
    /// Each receiver's tablet, by the receiver's own identity, so its later
    /// interfaces find it after it joins the tablet it relays.
    private var receiverHomes: [DeviceInstanceKey: ConnectedTablet] = [:]
    private var nextID = 1
    /// One holder per interface, since held interfaces compare by identity.
    private var holders: [ObjectIdentifier: Holder] = [:]

    private static let receiverProductID = 0x0084

    /// A session over the system's HID stack. It matches every interface
    /// from `vendorIDs`, and any vendor's pen digitizer when
    /// `anyPenDigitizer` is set.
    public convenience init(vendorIDs: [Int], anyPenDigitizer: Bool, delegate: any TabletSessionDelegate) {
        self.init(backend: IOKitBackend(vendorIDs: vendorIDs, anyPenDigitizer: anyPenDigitizer), delegate: delegate)
    }

    package init(backend: any HIDBackend, delegate: any TabletSessionDelegate) {
        self.backend = backend
        self.delegate = delegate
    }

    /// Starts listening. Returns the result of opening HID access: an error
    /// when the system refuses any interface, as it refuses those that
    /// present as a mouse or keyboard without Input Monitoring. The rest
    /// still open.
    @discardableResult
    public func start() -> IOReturn {
        backend.start(
            attached: { [weak self] in self?.attach($0) },
            detached: { [weak self] in self?.detach($0) })
    }

    /// Tries HID access again, as after Input Monitoring is granted.
    public func retryOpen() -> IOReturn { backend.retryOpen() }

    public func stop() {
        // Transports first: closing puts touch sensor modes back, which
        // needs the devices still open. One bounded wait for all of them,
        // so a dead Bluetooth link can't hold up quit.
        let transports = tablets.flatMap(\.transports)
        for transport in transports { transport.close() }
        let deadline = DispatchTime.now() + .milliseconds(250)
        for transport in transports where !transport.connection.output.drain(until: deadline) {
            logger.info("\(transport.spec.name, privacy: .public): writes still pending at stop")
        }
        backend.stop()
        tablets.removeAll()
        unclaimed.removeAll()
        transportOf.removeAll()
        ledInterfaces.removeAll()
        heldSiblings = HeldInterfaces()
        heldSensors = HeldInterfaces()
        holders.removeAll()
        receiverHomes.removeAll()
        switchingOn.removeAll()
    }

    /// Sends every tablet's init again, as after the Mac wakes.
    public func reawakenAll() {
        for tablet in tablets {
            for transport in tablet.transports { transport.reawaken() }
        }
    }

    /// The transport an interface belongs to.
    public func transport(for interface: any HIDInterface) -> TabletTransport? {
        transportOf[ObjectIdentifier(interface)]
    }

    // MARK: - Attach

    private func attach(_ interface: any HIDInterface, holdingSensor: Bool = true, switchingOn: Bool = true) {
        if switchingOn, attachSwitchingOn(interface) { return }
        guard case .proceed(let overrideSpec) = SessionRouting.vendorGate(interface) else {
            logger.info("recognized 0x\(String(interface.vendorID, radix: 16), privacy: .public)/0x\(String(interface.productID, radix: 16), privacy: .public), no decoder support")
            return giveUp(interface, as: .recognizedOnly)
        }
        if SessionRouting.isBluetoothGhostMouse(interface) { return }
        let identity = SessionRouting.identity(of: interface)
        let rawProductID = interface.productID
        let tablet = group(for: identity, rawProductID: rawProductID)

        // Another interface of a transport that's already connected.
        if let existing = tablet?.transports.first(where: { $0.rawProductID == rawProductID }) {
            transportOf[ObjectIdentifier(interface)] = existing
            existing.register(interface)
            return
        }

        let facts = InterfaceRouting.Facts(
            vendorID: interface.vendorID, productID: identity.productID, usagePage: interface.usagePage,
            usagePairs: interface.usagePairs.map { (page: $0.page, usage: $0.usage) },
            isBluetooth: identity.isBluetooth, overrideSpec: overrideSpec,
            isUnregistered: unregisteredProductIDs.contains(identity.productID))
        let attached = tablets.filter { !$0.transports.isEmpty }.map(\.productID)
        let decision = InterfaceRouting.decide(
            facts, attachedProductIDs: attached, holdTouchCompanion: holdingSensor
        ) { SessionRouting.descriptorProbe(of: interface) }

        switch decision {
        case .wirelessDongle:
            install(interface, spec: SessionRouting.receiverSpec(for: interface), seize: false,
                    isWireless: true, identity: identity, joining: tablet)

        case .driver(let spec, let seize):
            install(
                interface, spec: sizedByTablet(spec, interface), seize: seize, isWireless: false,
                identity: identity, joining: tablet)

        case .deferToSibling:
            heldSiblings.hold(holder(interface), under: rawProductID)

        case .touchCompanion(let parentProductID):
            guard let parent = activeTransport(ofProductID: parentProductID) else { return }
            transportOf[ObjectIdentifier(interface)] = parent
            parent.attachTouchSensor(interface)

        case .holdTouchCompanion:
            let productID = identity.productID
            heldSensors.hold(holder(interface), under: productID)
            DispatchQueue.main.asyncAfter(deadline: .now() + heldSensorTimeout) { [weak self] in
                guard let self, self.heldSensors.take(self.holder(interface), under: productID) else { return }
                logger.info("0x\(String(productID, radix: 16, uppercase: true), privacy: .public): touch sensor's tablet never appeared, routing on its own")
                self.attach(interface, holdingSensor: false)
            }

        case .ledCompanion(let parentProductID):
            guard let parent = activeTransport(ofProductID: parentProductID) else { return }
            transportOf[ObjectIdentifier(interface)] = parent
            ledInterfaces.insert(ObjectIdentifier(interface))
            parent.registerLED(interface)

        case .observeTouchOnly:
            // A watched interface mustn't become the primary of a tablet
            // whose pen arrives second, so it waits for a sibling that
            // decodes, as a touch sensor waits for its tablet.
            heldSiblings.hold(holder(interface), under: rawProductID)
            DispatchQueue.main.asyncAfter(deadline: .now() + heldSensorTimeout) { [weak self] in
                guard let self, self.heldSiblings.take(self.holder(interface), under: rawProductID) else { return }
                let identity = SessionRouting.identity(of: interface)
                self.installGuess(
                    interface, as: .observeTouchOnly, identity: identity,
                    joining: self.group(for: identity, rawProductID: rawProductID))
            }
        case .wacomFallback:
            installGuess(
                interface, as: readsUnknownWacomAsGeneric ? .genericDigitizer : .wacomFallback,
                identity: identity, joining: tablet)
        case .genericDigitizer:
            installGuess(interface, as: .genericDigitizer, identity: identity, joining: tablet)
        case .skip:
            break
        }
    }

    /// `spec` with the tablet's own size, for tablets whose rows hold only
    /// published figures. The interface that declares the switch-on command
    /// sends it first, as UGEE tablets expect; any other reads the answer
    /// directly.
    private func sizedByTablet(_ spec: TabletSpec, _ interface: any HIDInterface) -> TabletSpec {
        let vendorID = interface.vendorID, productID = interface.productID
        guard VendorDeviceRegistry.asksTabletForSize(vendorID: vendorID, productID: productID) else { return spec }
        let answer: UCLogicTabletInfo?
        if let switchOn = UCLogicTabletInfo.switchOns(for: interface).first {
            answer = switchOn.run(on: interface)
        } else {
            answer = interface.readString(index: 100).flatMap(UCLogicTabletInfo.init(ugeeDescriptor100:))
        }
        guard let answer,
            let sized = VendorDeviceRegistry.drivableSpec(
                forVendorID: vendorID, productID: productID, reportedSize: answer),
            sized.maxX == answer.maxX
        else {
            logger.info("\(spec.name, privacy: .public): no usable size from the tablet, using \(spec.maxX, privacy: .public) × \(spec.maxY, privacy: .public)")
            return spec
        }
        logger.info("\(spec.name, privacy: .public): sized by the tablet, \(sized.maxX, privacy: .public) × \(sized.maxY, privacy: .public)")
        return sized
    }

    /// Switches on an interface of an enabled brand, or holds it until a
    /// sibling answers. False when the interface isn't one.
    private func attachSwitchingOn(_ interface: any HIDInterface) -> Bool {
        guard !experimentalTabletBrands.isEmpty || readsXencelabsAsUGEE,
            [0x256C, 0x28BD, 0x5543].contains(interface.vendorID)
        else { return false }
        let identity = SessionRouting.identity(of: interface)
        let rawProductID = interface.productID
        let tablet = group(for: identity, rawProductID: rawProductID)
        if let existing = tablet?.transports.first(where: { $0.rawProductID == rawProductID }) {
            transportOf[ObjectIdentifier(interface)] = existing
            existing.register(interface)
            return true
        }
        // Reading 201 doesn't switch a tablet on; UGEE tablets don't answer it.
        let firmwareName = interface.vendorID == 0x28BD
            ? nil : interface.readString(index: 201).flatMap(UCLogicTabletInfo.text(ofStringDescriptor:))
        let brands = TabletBrand.brands(
            vendorID: interface.vendorID, productID: rawProductID, firmwareName: firmwareName)
        // Quick Keys has no pen, so it keeps its own path.
        let isXencelabsPen = VendorDeviceRegistry.drivableProfile(
            forVendorID: interface.vendorID, productID: rawProductID)?.maxX != nil
        guard !brands.isDisjoint(with: experimentalTabletBrands) || (readsXencelabsAsUGEE && isXencelabsPen)
        else { return false }

        let key = identity.key
        for attempt in UCLogicTabletInfo.switchOns(for: interface) {
            guard let info = attempt.run(on: interface) else { continue }
            let profile = VendorDeviceRegistry.profile(
                forVendorID: interface.vendorID, productID: rawProductID, firmwareName: firmwareName)
            let name = profile?.productName ?? interface.productName ?? String(format: "Tablet 0x%04X", rawProductID)
            logger.info("\(name, privacy: .public): switched on (\(String(describing: info.tabletProtocol), privacy: .public)), \(info.maxX, privacy: .public) × \(info.maxY, privacy: .public)")
            let spec = info.spec(
                productID: identity.productID, name: name, isPenDisplay: profile?.isPenDisplay ?? false,
                initSteps: attempt.steps)
            let transport = install(interface, spec: spec, seize: false, isWireless: false, identity: identity, joining: tablet)
            for held in self.switchingOn.removeValue(forKey: key) ?? [] {
                transportOf[ObjectIdentifier(held)] = transport
                transport.register(held)
            }
            return true
        }

        let isFirst = self.switchingOn[key] == nil
        self.switchingOn[key, default: []].append(interface)
        if isFirst {
            DispatchQueue.main.asyncAfter(deadline: .now() + heldSensorTimeout) { [weak self] in
                guard let self, let held = self.switchingOn.removeValue(forKey: key) else { return }
                logger.info("0x\(String(rawProductID, radix: 16, uppercase: true), privacy: .public): no interface answered the switch-on, routing as usual")
                for interface in held { self.attach(interface, switchingOn: false) }
            }
        }
        return true
    }

    /// The tablet an interface joins, if one is connected: its receiver's
    /// home, the same identity, or the same product where either side has
    /// no serial. A serial-less tablet that gains a serial takes it on.
    private func group(for identity: SessionRouting.Identity, rawProductID: Int) -> ConnectedTablet? {
        let key = identity.key
        if rawProductID == Self.receiverProductID, let home = receiverHomes[key] { return home }
        if let same = tablets.first(where: { $0.key == key }) { return same }
        if key.instance.isEmpty {
            return tablets.first { $0.productID == identity.productID }
        }
        if let serialless = tablets.first(where: { $0.productID == identity.productID && $0.key.instance.isEmpty }) {
            let old = serialless.key
            serialless.key = key
            delegate?.session(self, didRekey: serialless, from: old)
            return serialless
        }
        return nil
    }

    /// Installs an interface the registry doesn't know, with a spec guessed
    /// from what it says about itself.
    private func installGuess(
        _ interface: any HIDInterface, as kind: UnclaimedKind,
        identity: SessionRouting.Identity, joining existing: ConnectedTablet?
    ) {
        let productID = identity.productID
        let name = interface.productName ?? String(format: "Tablet 0x%04X", productID)
        let descriptor = interface.reportDescriptor
        let spec: TabletSpec
        switch kind {
        case .wacomFallback:
            spec = .guessed(
                forUnknownWacom: productID, name: name,
                maxInputReportSize: interface.maxInputReportSize, descriptor: descriptor)
        case .genericDigitizer:
            spec = TabletSpec.described(by: descriptor, productID: productID, name: name)
                ?? .observing(productID: productID, name: name)
        case .observeTouchOnly, .recognizedOnly:
            spec = .observing(productID: productID, name: name)
        }
        logger.info("\(name, privacy: .public): not in the registry, read as \(String(describing: kind), privacy: .public) (\(String(describing: spec.format), privacy: .public))")
        install(interface, spec: spec, seize: false, isWireless: false, identity: identity, joining: existing, guessedAs: kind)
    }

    @discardableResult
    private func install(
        _ interface: any HIDInterface, spec: TabletSpec, seize: Bool, isWireless: Bool,
        identity: SessionRouting.Identity, joining existing: ConnectedTablet?, guessedAs: UnclaimedKind? = nil
    ) -> TabletTransport {
        logger.info("\(spec.name, privacy: .public) connected\(seize ? " (seized)" : "", privacy: .public)")
        let tablet = existing ?? newTablet(key: identity.key)
        let transport = TabletTransport(
            id: takeID(), primary: interface, spec: spec, seize: seize, isWireless: isWireless,
            key: identity.key, guessedAs: guessedAs, backend: backend, session: self)
        tablet.transports.append(transport)
        transport.tablet = tablet
        transportOf[ObjectIdentifier(interface)] = transport
        if isWireless { receiverHomes[identity.key] = tablet }
        delegate?.session(self, didAttach: transport, to: tablet)
        if !transport.open(sink: delegate?.session(self, inputSinkFor: transport)) { delegate?.session(self, transportDidChangeState: transport) }

        // Interfaces that arrived first, waiting for this one.
        for held in heldSiblings.release(interface.productID).map(\.interface) {
            transportOf[ObjectIdentifier(held)] = transport
            transport.register(held)
        }
        if let sensorProductID = WacomDeviceRegistry.spec(for: identity.productID)?.touchCompanionPID {
            for held in heldSensors.release(sensorProductID).map(\.interface) {
                transportOf[ObjectIdentifier(held)] = transport
                transport.attachTouchSensor(held)
            }
        }
        return transport
    }

    private func holder(_ interface: any HIDInterface) -> Holder {
        if let existing = holders[ObjectIdentifier(interface)] { return existing }
        let holder = Holder(interface)
        holders[ObjectIdentifier(interface)] = holder
        return holder
    }

    private func newTablet(key: DeviceInstanceKey) -> ConnectedTablet {
        let tablet = ConnectedTablet(id: takeID(), key: key)
        tablets.append(tablet)
        return tablet
    }

    private func takeID() -> Int {
        defer { nextID += 1 }
        return nextID
    }

    private func activeTransport(ofProductID productID: Int) -> TabletTransport? {
        tablets.first { $0.productID == productID && !$0.transports.isEmpty }?.activeTransport
    }

    private func giveUp(_ interface: any HIDInterface, as kind: UnclaimedKind) {
        unclaimed.append(interface)
        delegate?.session(self, didFindUnclaimed: interface, as: kind)
    }

    // MARK: - Detach

    private func detach(_ interface: any HIDInterface) {
        if let holder = holders.removeValue(forKey: ObjectIdentifier(interface)) {
            heldSensors.drop(holder)
            heldSiblings.drop(holder)
        }
        for (key, held) in switchingOn where held.contains(where: { $0 === interface }) {
            switchingOn[key] = held.filter { $0 !== interface }
        }
        if let index = unclaimed.firstIndex(where: { $0 === interface }) {
            unclaimed.remove(at: index)
            delegate?.session(self, didLoseUnclaimed: interface)
            return
        }
        let key = ObjectIdentifier(interface)
        guard let transport = transportOf.removeValue(forKey: key) else { return }
        if ledInterfaces.remove(key) != nil {
            transport.forget(interface)
            return
        }
        // Any interface leaving takes its transport with it; the others of
        // one USB device or link leave together.
        transportOf = transportOf.filter { $0.value !== transport }
        ledInterfaces = ledInterfaces.filter { transportOf[$0] != nil }
        transport.close()
        guard let tablet = transport.tablet else { return }
        tablet.transports.removeAll { $0 === transport }
        if transport.isWireless {
            receiverHomes = receiverHomes.filter { $0.value !== tablet }
        }
        logger.info("\(transport.spec.name, privacy: .public): transport 0x\(String(transport.rawProductID, radix: 16), privacy: .public) disconnected")
        delegate?.session(self, didDetach: transport, from: tablet)
        if tablet.transports.isEmpty { tablets.removeAll { $0 === tablet } }
    }

    // MARK: - From transports

    func transportDidChangeState(_ transport: TabletTransport) {
        delegate?.session(self, transportDidChangeState: transport)
    }

    func transport(_ transport: TabletTransport, didReadSerial serial: UInt32) {
        delegate?.session(self, transport: transport, didReadSerial: serial)
    }

    /// A receiver named its tablet: it joins that tablet's group, so one
    /// tablet keeps one identity across cable and receiver.
    func transport(_ transport: TabletTransport, didPairWith productID: Int) {
        delegate?.session(self, transport: transport, didPairWith: productID)
        guard transport.isWireless, let source = transport.tablet, source.productID != productID,
            WacomDeviceRegistry.spec(for: productID) != nil
        else { return }
        let target = tablets.first { $0.productID == productID && $0 !== source }
            ?? newTablet(key: DeviceInstanceKey(productID: productID, instance: ""))
        source.transports.removeAll { $0 === transport }
        target.transports.append(transport)
        transport.tablet = target
        receiverHomes[transport.key] = target
        logger.info("ACK-40401 now relaying for 0x\(String(productID, radix: 16, uppercase: true), privacy: .public)")
        delegate?.session(self, didRegroup: transport, from: source, to: target)
        if source.transports.isEmpty { tablets.removeAll { $0 === source } }
    }
}

/// One physical tablet: every transport it's connected over, under one
/// identity.
@MainActor
public final class ConnectedTablet: Identifiable {
    public nonisolated let id: Int
    public internal(set) var key: DeviceInstanceKey
    public internal(set) var transports: [TabletTransport] = []

    init(id: Int, key: DeviceInstanceKey) {
        self.id = id
        self.key = key
    }

    /// Transport variants folded onto one product ID.
    public var productID: Int { key.productID }

    /// The transport that drives the tablet when it has more than one, as
    /// the Quick Keys puck does on its cable and receiver at once.
    public var activeTransport: TabletTransport? {
        transports.max {
            VendorDeviceRegistry.transportPriority(forRawProductID: $0.rawProductID)
                < VendorDeviceRegistry.transportPriority(forRawProductID: $1.rawProductID)
        }
    }
}

/// Why the session left an interface to someone else.
public enum UnclaimedKind: Sendable, Equatable {
    /// A known vendor's device with no decoder.
    case recognizedOnly
    /// A multitouch interface the registry doesn't know: watch, inject nothing.
    case observeTouchOnly
    /// A Wacom pen digitizer the registry doesn't know.
    case wacomFallback
    /// Another vendor's standard pen digitizer.
    case genericDigitizer
}

/// What a session tells its owner.
///
/// Everything runs on the main actor except ``transport(_:didRun:)``, which
/// runs on the transport's output queue. Reports go to the transport's
/// ``TabletInputSink`` instead.
public protocol TabletSessionDelegate: AnyObject, Sendable {
    /// A transport connected, joining `tablet`. It opens right after this,
    /// so its reports can already arrive.
    @MainActor func session(_ session: TabletSession, didAttach transport: TabletTransport, to tablet: ConnectedTablet)
    /// Where a connecting transport's reports go, for as long as it's
    /// connected. Asked once, just before it opens.
    @MainActor func session(_ session: TabletSession, inputSinkFor transport: TabletTransport) -> any TabletInputSink
    /// A transport went. `tablet` is gone too if it has no transports left.
    @MainActor func session(_ session: TabletSession, didDetach transport: TabletTransport, from tablet: ConnectedTablet)
    /// A receiver moved to the tablet it relays. `old` is gone if it has no
    /// transports left.
    @MainActor func session(
        _ session: TabletSession, didRegroup transport: TabletTransport, from old: ConnectedTablet, to new: ConnectedTablet)
    /// A tablet with no serial took on a connecting interface's serial.
    @MainActor func session(_ session: TabletSession, didRekey tablet: ConnectedTablet, from old: DeviceInstanceKey)
    /// An interface joined a transport after it opened.
    @MainActor func session(_ session: TabletSession, didAdd interface: any HIDInterface, to transport: TabletTransport)
    /// The connect sequence finished, or the transport failed.
    @MainActor func session(_ session: TabletSession, transportDidChangeState transport: TabletTransport)
    @MainActor func session(_ session: TabletSession, transport: TabletTransport, didReadSerial serial: UInt32)
    /// A wireless receiver named its tablet. Called whether or not the
    /// session knows that tablet well enough to regroup.
    @MainActor func session(_ session: TabletSession, transport: TabletTransport, didPairWith productID: Int)
    @MainActor func session(_ session: TabletSession, didFindUnclaimed interface: any HIDInterface, as kind: UnclaimedKind)
    @MainActor func session(_ session: TabletSession, didLoseUnclaimed interface: any HIDInterface)

    /// Each write and read of the connect sequence. On the output queue.
    func transport(_ id: TabletTransport.ID, didRun step: ConnectStep)
}

/// Where one transport's reports arrive, on the input thread. Both methods
/// must return quickly: the next report waits.
public protocol TabletInputSink: AnyObject, Sendable {
    /// Every report, before decoding, as for capture.
    func didReceive(_ report: HIDReport, at receivedNs: UInt64, from interface: any HIDInterface)
    /// One report's events, none or more, with the report and when it arrived.
    func didDecode(_ events: [TabletEvent], from report: HIDReport, on interface: any HIDInterface, at receivedNs: UInt64)
}

extension TabletInputSink {
    public func didReceive(_ report: HIDReport, at receivedNs: UInt64, from interface: any HIDInterface) {}
}

extension TabletSessionDelegate {
    @MainActor public func session(
        _ session: TabletSession, didRegroup transport: TabletTransport, from old: ConnectedTablet, to new: ConnectedTablet) {}
    @MainActor public func session(_ session: TabletSession, didRekey tablet: ConnectedTablet, from old: DeviceInstanceKey) {}
    @MainActor public func session(_ session: TabletSession, didAdd interface: any HIDInterface, to transport: TabletTransport) {}
    @MainActor public func session(_ session: TabletSession, transportDidChangeState transport: TabletTransport) {}
    @MainActor public func session(_ session: TabletSession, transport: TabletTransport, didReadSerial serial: UInt32) {}
    @MainActor public func session(_ session: TabletSession, transport: TabletTransport, didPairWith productID: Int) {}
    @MainActor public func session(_ session: TabletSession, didFindUnclaimed interface: any HIDInterface, as kind: UnclaimedKind) {}
    @MainActor public func session(_ session: TabletSession, didLoseUnclaimed interface: any HIDInterface) {}
    public func transport(_ id: TabletTransport.ID, didRun step: ConnectStep) {}
}

/// Holds an interface for ``HeldInterfaces``, which compares by identity.
private final class Holder {
    let interface: any HIDInterface
    init(_ interface: any HIDInterface) { self.interface = interface }
}
