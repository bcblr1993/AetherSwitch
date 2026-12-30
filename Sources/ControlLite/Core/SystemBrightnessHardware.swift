import AppKit
import Darwin
import IOKit
import os

/// Validate VCP replies, including non-continuous power modes.
enum BrightnessDDC {
    enum Command: UInt8 { case brightness = 0x10, powerMode = 0xD6 }
    struct Reading: Equatable { let current: UInt16; let maximum: UInt16 }
    struct Identity: Equatable, Hashable, Codable, Sendable { let vendor: UInt32; let product: UInt32; let serial: UInt32 }
    static func uniquelyMatches(_ key: Identity, displays: [Identity], endpoints: [Identity]) -> Bool {
        displays.filter { $0 == key }.count == 1 && endpoints.filter { $0 == key }.count == 1
    }

    static func request(_ command: Command = .brightness, includeSourceAddress: Bool = false) -> [UInt8] {
        let bytes: [UInt8] = [0x82, 0x01, command.rawValue]
        // Apple Silicon IOAV Get VCP defaults to destination seed (0x6E); strict VESA DDC/CI 1.1
        // monitors expect destination ^ source (0x6E ^ 0x51), tried automatically on retry.
        let seed: UInt8 = includeSourceAddress ? (0x6E ^ 0x51) : 0x6E
        return bytes + [bytes.reduce(seed, ^)]
    }
    static func write(_ value: UInt16, command: Command = .brightness) -> [UInt8] {
        let bytes: [UInt8] = [0x84, 0x03, command.rawValue, UInt8(value >> 8), UInt8(value & 255)]
        return bytes + [bytes.reduce(0x6E ^ 0x51, ^)]
    }
    static func parse(_ bytes: [UInt8], command: Command = .brightness) -> Reading? {
        guard bytes.count >= 11, bytes[0] == 0x6E, bytes[1] == 0x88,
              bytes[2] == 0x02, bytes[3] == 0, bytes[4] == command.rawValue,
              (command == .powerMode ? bytes[5] <= 1 : bytes[5] == 0),
              bytes.prefix(11).reduce(UInt8(0x50), ^) == 0 else { return nil }
        let maximum = UInt16(bytes[6]) << 8 | UInt16(bytes[7])
        let current = UInt16(bytes[8]) << 8 | UInt16(bytes[9])
        if command == .powerMode {
            guard (1...5).contains(current) else { return nil }
        } else { guard maximum > 0, current <= maximum else { return nil } }
        return Reading(current: current, maximum: maximum)
    }
    static func identity(_ edid: [UInt8]) -> Identity? {
        guard edid.count >= 128, Array(edid.prefix(8)) == [0,255,255,255,255,255,255,0],
              edid.prefix(128).reduce(UInt8(0), &+) == 0 else { return nil }
        return Identity(vendor: UInt32(edid[8]) << 8 | UInt32(edid[9]),
                        product: UInt32(edid[10]) | UInt32(edid[11]) << 8,
                        serial: UInt32(edid[12]) | UInt32(edid[13]) << 8 | UInt32(edid[14]) << 16 | UInt32(edid[15]) << 24)
    }
    static func rawValue(_ value: Double, maximum: UInt16) -> UInt16 {
        guard value.isFinite else { return 0 }
        return UInt16((min(1, max(0, value)) * Double(maximum)).rounded())
    }
    static func displayName(fromEDID edid: [UInt8]) -> String? {
        guard edid.count >= 128 else { return nil }
        return stride(from: 54, through: 108, by: 18).compactMap { start -> String? in
            guard edid[start...start + 3].elementsEqual([0, 0, 0, 0xFC]) else { return nil }
            let raw = edid[(start + 5)..<(start + 18)].prefix { $0 != 0x0A && $0 != 0x00 }
            let decoded = String(bytes: raw, encoding: .ascii)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return decoded?.isEmpty == false ? decoded : nil
        }.first
    }
}

/// Retained IOAV service is immutable. Transactions from the actor and synchronous
/// termination recovery are serialized per endpoint so slow monitors never block others.
struct BrightnessDDCEndpoint: @unchecked Sendable {
    let identity: BrightnessDDC.Identity
    let name: String?
    let service: CFTypeRef
    let chip: UInt32
}

final class BrightnessDDCTransport: @unchecked Sendable {
    static let shared = BrightnessDDCTransport()
    typealias I2CTransferClosure = @Sendable (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
    private typealias Transfer = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
    private let ioKit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY)
    private let discoveryLock = NSRecursiveLock()
    private let endpointLocks = OSAllocatedUnfairLock(initialState: [BrightnessDDC.Identity: NSRecursiveLock]())
    private let preferredRequestSourceFlag = OSAllocatedUnfairLock(initialState: [BrightnessDDC.Identity: Bool]())
    private let customReadI2C: I2CTransferClosure?
    private let customWriteI2C: I2CTransferClosure?
    private let customDiscoverEndpoints: (@Sendable () -> [BrightnessDDCEndpoint])?
    private let sleepMicroseconds: @Sendable (useconds_t) -> Void

    init(
        readI2C: I2CTransferClosure? = nil,
        writeI2C: I2CTransferClosure? = nil,
        discoverEndpoints: (@Sendable () -> [BrightnessDDCEndpoint])? = nil,
        sleepMicroseconds: @escaping @Sendable (useconds_t) -> Void = { usleep($0) }
    ) {
        self.customReadI2C = readI2C
        self.customWriteI2C = writeI2C
        self.customDiscoverEndpoints = discoverEndpoints
        self.sleepMicroseconds = sleepMicroseconds
    }

    deinit {
        if let ioKit {
            dlclose(ioKit)
        }
    }

    private func endpointLock(for identity: BrightnessDDC.Identity) -> NSRecursiveLock {
        endpointLocks.withLock { map in
            if let existing = map[identity] { return existing }
            let created = NSRecursiveLock()
            map[identity] = created
            return created
        }
    }

    private func function(_ name: String) -> Transfer? {
        guard let ioKit, let pointer = dlsym(ioKit, name) else { return nil }
        return unsafeBitCast(pointer, to: Transfer.self)
    }

    private func performRead(_ service: CFTypeRef, _ address: UInt32, _ subAddress: UInt32, _ buffer: UnsafeMutableRawPointer, _ length: UInt32) -> IOReturn? {
        if let customReadI2C { return customReadI2C(service, address, subAddress, buffer, length) }
        guard let read = function("IOAVServiceReadI2C") else { return nil }
        return read(service, address, subAddress, buffer, length)
    }

    private func performWrite(_ service: CFTypeRef, _ address: UInt32, _ subAddress: UInt32, _ buffer: UnsafeMutableRawPointer, _ length: UInt32) -> IOReturn? {
        if let customWriteI2C { return customWriteI2C(service, address, subAddress, buffer, length) }
        guard let write = function("IOAVServiceWriteI2C") else { return nil }
        return write(service, address, subAddress, buffer, length)
    }

    func endpoints() -> [BrightnessDDCEndpoint] {
        if let customDiscoverEndpoints { return customDiscoverEndpoints() }
        discoveryLock.lock(); defer { discoveryLock.unlock() }
        typealias Create = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
        guard let ioKit, let pointer = dlsym(ioKit, "IOAVServiceCreateWithService"),
              function("IOAVServiceReadI2C") != nil else { return [] }
        let create = unsafeBitCast(pointer, to: Create.self)
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var endpoints: [BrightnessDDCEndpoint] = []
        while case let proxy = IOIteratorNext(iterator), proxy != 0 {
            defer { IOObjectRelease(proxy) }
            guard IORegistryEntryCreateCFProperty(proxy, "Location" as CFString, nil, 0)?.takeRetainedValue() as? String == "External",
                  let service = create(nil, proxy)?.takeRetainedValue() else { continue }
            var edid = [UInt8](repeating: 0, count: 128)
            guard edid.withUnsafeMutableBytes({ performRead(service, 0x50, 0, $0.baseAddress!, 128) }) == 0,
                  let key = BrightnessDDC.identity(edid) else { continue }
            var parent: io_registry_entry_t = 0
            var chip: UInt32 = 0x37
            if IORegistryEntryGetParentEntry(proxy, kIOServicePlane, &parent) == KERN_SUCCESS {
                let provider = IORegistryEntryCreateCFProperty(parent, "EPICProviderClass" as CFString, nil, 0)?.takeRetainedValue() as? String
                if provider == "AppleDCPMCDP29XX" { chip = 0xB7 }
                IOObjectRelease(parent)
            }
            let name = BrightnessDDC.displayName(fromEDID: edid)
            endpoints.append(BrightnessDDCEndpoint(identity: key, name: name, service: service, chip: chip))
        }
        return endpoints
    }

    func endpoint(_ identity: BrightnessDDC.Identity) -> BrightnessDDCEndpoint? {
        let matching = endpoints().filter { $0.identity == identity }
        return matching.count == 1 ? matching[0] : nil
    }

    func matches(_ endpoint: BrightnessDDCEndpoint) -> Bool {
        let lock = endpointLock(for: endpoint.identity)
        lock.lock(); defer { lock.unlock() }
        var edid = [UInt8](repeating: 0, count: 128)
        return edid.withUnsafeMutableBytes { performRead(endpoint.service, 0x50, 0, $0.baseAddress!, 128) } == 0 &&
            BrightnessDDC.identity(edid) == endpoint.identity
    }

    func write(_ endpoint: BrightnessDDCEndpoint, packet: [UInt8]) -> Bool {
        write(endpoint, packet: packet, while: { true })
    }

    func write(_ endpoint: BrightnessDDCEndpoint, packet: [UInt8], while mayWrite: @Sendable () -> Bool) -> Bool {
        sendPacket(endpoint, packet: packet, repeats: 2, while: mayWrite)
    }

    private func sendPacket(_ endpoint: BrightnessDDCEndpoint, packet: [UInt8], repeats: Int, while mayWrite: @Sendable () -> Bool) -> Bool {
        let lock = endpointLock(for: endpoint.identity)
        lock.lock(); defer { lock.unlock() }
        var bytes = packet
        for _ in 0..<max(1, repeats) {
            sleepMicroseconds(10_000)
            guard mayWrite() else { return false }
            guard bytes.withUnsafeMutableBytes({ performWrite(endpoint.service, endpoint.chip, 0x51, $0.baseAddress!, UInt32(packet.count)) }) == 0 else { return false }
        }
        return true
    }

    func read(_ endpoint: BrightnessDDCEndpoint, command: BrightnessDDC.Command = .brightness, attempts: Int = 5) -> BrightnessDDC.Reading? {
        let lock = endpointLock(for: endpoint.identity)
        lock.lock(); defer { lock.unlock() }
        let baseIncludeSource = preferredRequestSourceFlag.withLock { $0[endpoint.identity] ?? false }
        for attempt in 0..<attempts {
            // 首次采用已缓存/默认种子（单包）；若严格 VESA 显示器未响应，重试轮次自动切换含源地址 0x51 校验并记住成功模式。
            let includeSource = attempt.isMultiple(of: 2) ? baseIncludeSource : !baseIncludeSource
            guard sendPacket(endpoint, packet: BrightnessDDC.request(command, includeSourceAddress: includeSource), repeats: 1, while: { true }) else {
                sleepMicroseconds(20_000)
                continue
            }
            sleepMicroseconds(endpoint.chip == 0xB7 ? 100_000 : 50_000)
            var reply = [UInt8](repeating: 0, count: 11)
            if reply.withUnsafeMutableBytes({ performRead(endpoint.service, endpoint.chip, 0, $0.baseAddress!, 11) }) == 0,
               let reading = BrightnessDDC.parse(reply, command: command) {
                if includeSource != baseIncludeSource {
                    preferredRequestSourceFlag.withLock { $0[endpoint.identity] = includeSource }
                }
                return reading
            }
            sleepMicroseconds(20_000)
        }
        return nil
    }

    /// Caches the matched endpoint for DPMS power transitions so termination (`shutdownAndRestore`)
    /// reuses the verified IOAV service without scanning IOKit EDID 6 times on the main thread.
    func powerLink(
        for endpoint: BrightnessDDCEndpoint,
        now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) -> DisplayBacklightLink {
        let identity = endpoint.identity
        let cached = OSAllocatedUnfairLock(initialState: (endpoint: endpoint, verifiedAt: -Double.infinity))

        @Sendable func resolve(forceVerify: Bool = false) -> BrightnessDDCEndpoint? {
            let currentNow = now()
            let snapshot = cached.withLock { $0 }
            if !forceVerify, currentNow - snapshot.verifiedAt < 1.0 {
                return snapshot.endpoint
            }
            if self.matches(snapshot.endpoint) {
                cached.withLock { $0.verifiedAt = currentNow }
                return snapshot.endpoint
            }
            guard let fresh = self.endpoint(identity) else {
                cached.withLock { $0.verifiedAt = -Double.infinity }
                return nil
            }
            cached.withLock { $0 = (fresh, currentNow) }
            return fresh
        }

        return DisplayBacklightLink(
            identity: identity,
            isCurrent: { resolve() != nil },
            read: {
                if let current = resolve(), let val = self.read(current, command: .powerMode, attempts: 2)?.current {
                    return val
                }
                guard let refreshed = resolve(forceVerify: true) else { return nil }
                return self.read(refreshed, command: .powerMode, attempts: 1)?.current
            },
            write: { value in
                let packet = BrightnessDDC.write(value, command: .powerMode)
                if let current = resolve(), self.write(current, packet: packet) {
                    return true
                }
                guard let refreshed = resolve(forceVerify: true) else { return false }
                return self.write(refreshed, packet: packet)
            }
        )
    }
}

/// Blocking I2C calls run on a dedicated non-cooperative GCD queue off both
/// the AppKit main thread and Swift Concurrency's cooperative thread pool.
actor SystemBrightnessHardware: BrightnessHardware {
    private static let blockingIOQueue = DispatchQueue(
        label: "com.aethernative.aetherswitch.brightness.io",
        qos: .userInitiated
    )

    private nonisolated func runBlockingIO<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            Self.blockingIOQueue.async {
                continuation.resume(returning: work())
            }
        }
    }

    private typealias Endpoint = BrightnessDDCEndpoint
    private struct Target: Sendable { let identity: BrightnessDDC.Identity; let endpoint: Endpoint? }
    private var targets: [UInt32: Target] = [:]
    private let blackout = DisplayGammaBlackout.shared
    private let power = DisplayBacklightControl.shared
    private let transport = BrightnessDDCTransport.shared
    private var lastExternal: [UInt32: BrightnessDisplay] = [:]
    private let recoverPower: Bool
    private nonisolated let nativeControl = NativeBrightnessControl.shared
    private nonisolated let runtimes = OSAllocatedUnfairLock(initialState: [UInt32: ExternalBrightnessRuntime]())
    private nonisolated let requests = OSAllocatedUnfairLock(initialState: [UInt32: Double]())
    private nonisolated let nativeIdentities = OSAllocatedUnfairLock(initialState: [UInt32: BrightnessDDC.Identity]())
    private nonisolated let cancellation = OSAllocatedUnfairLock(initialState: UInt64(0))
    nonisolated func cancelPendingTransition() {
        cancellation.withLock { $0 &+= 1 }
        runtimes.withLock { state in
            for runtime in state.values { runtime.stop() }
            state.removeAll()
        }
    }
    @MainActor func updateBrightnessTarget(_ value: Double, displays: [BrightnessDisplay]) -> Set<UInt32> {
        guard value.isFinite, (0...1).contains(value) else { return [] }
        let animated = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        var scheduled: Set<UInt32> = []
        for display in displays where display.isControllable {
            requests.withLock { $0[display.id] = value }
            if display.control == .native,
               let key = nativeIdentities.withLock({ $0[display.id] }),
               CGDisplayIsOnline(display.id) != 0,
               CGDisplayVendorNumber(display.id) == key.vendor, CGDisplayModelNumber(display.id) == key.product,
               CGDisplaySerialNumber(display.id) == key.serial,
               nativeControl.set(value, on: display.id, animated: animated) {
                scheduled.insert(display.id)
            } else if display.control == .ddc, !DisplayBacklightControl.shared.hasRecovery(display.id),
                      let runtime = runtimes.withLock({ $0[display.id] }), !runtime.isStopped,
                      runtime.fade.retarget(value, animated: animated) {
                scheduled.insert(display.id)
            }
        }
        return scheduled
    }

    init(recoverPower: Bool = true) { self.recoverPower = recoverPower }

    private nonisolated func identity(_ id: UInt32) -> BrightnessDDC.Identity {
        .init(vendor: CGDisplayVendorNumber(id), product: CGDisplayModelNumber(id), serial: CGDisplaySerialNumber(id))
    }
    private func onlineIDs() -> [UInt32] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [UInt32](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    func discover() async -> [BrightnessDisplay] {
        let previousTargets = targets
        targets.removeAll()
        let online = onlineIDs()
        let recovering = previousTargets.keys.filter { power.hasRecovery($0) }
        let ids = Array(Set(online + recovering)).sorted { CGDisplayIsBuiltin($0) > CGDisplayIsBuiltin($1) }
        let transport = self.transport
        let power = self.power
        let blackout = self.blackout
        let nativeControl = self.nativeControl
        let recoverPower = self.recoverPower
        let previousExternal = self.lastExternal
        let runtimes = self.runtimes
        let discovered = await runBlockingIO { () -> (displays: [BrightnessDisplay], targets: [UInt32: Target], external: [UInt32: BrightnessDisplay]) in
            blackout.reconcile(online: online, preserving: Set(recovering))
            let endpoints = transport.endpoints()
            var newTargets: [UInt32: Target] = [:]
            var newExternal = previousExternal
            let displays: [BrightnessDisplay] = ids.map { id in
                let key = online.contains(id)
                    ? BrightnessDDC.Identity(vendor: CGDisplayVendorNumber(id), product: CGDisplayModelNumber(id), serial: CGDisplaySerialNumber(id))
                    : previousTargets[id]!.identity
                let isBuiltIn = CGDisplayIsBuiltin(id) != 0
                let name = isBuiltIn
                    ? L10n.string("brightness.builtin_display")
                    : endpoints.first(where: { $0.identity == key })?.name ?? L10n.format("brightness.external_display_format", id)
                if let value = nativeControl.read(id) {
                    newTargets[id] = Target(identity: key, endpoint: nil)
                    return BrightnessDisplay(id: id, name: name, control: .native, value: value, isBuiltIn: isBuiltIn)
                }
                let matching = endpoints.filter { $0.identity == key }
                let onlineIdentities = online.map {
                    BrightnessDDC.Identity(vendor: CGDisplayVendorNumber($0), product: CGDisplayModelNumber($0), serial: CGDisplaySerialNumber($0))
                }
                guard (online.contains(id) ? BrightnessDDC.uniquelyMatches(key, displays: onlineIdentities, endpoints: endpoints.map(\.identity)) : matching.count == 1) else {
                    return BrightnessDisplay(id: id, name: name, control: .unavailable, issue: L10n.string("brightness.error.no_interface"), isBuiltIn: isBuiltIn)
                }
                let endpoint = matching[0]
                newTargets[id] = Target(identity: key, endpoint: endpoint)
                guard !recoverPower || power.recoverPreviousSession(id, link: transport.powerLink(for: endpoint)) else {
                    return BrightnessDisplay(id: id, name: name, control: .ddc, value: 0, issue: L10n.string("brightness.error.restore_backlight"), isBuiltIn: isBuiltIn)
                }
                if power.hasRecovery(id), var previous = newExternal[id] {
                    previous.isBacklightOff = power.isOff(id)
                    previous.isBuiltIn = isBuiltIn
                    return previous
                }
                guard let reading = transport.read(endpoint) else {
                    return BrightnessDisplay(id: id, name: name, control: .unavailable, issue: L10n.string("brightness.error.ddc_unreadable"), isBuiltIn: isBuiltIn)
                }
                let hardwareValue = Double(reading.current) / Double(reading.maximum)
                let software = blackout.dimmingFactor(id)
                let display = BrightnessDisplay(id: id, name: name, control: .ddc,
                    value: BrightnessScale.combined(hardware: hardwareValue, software: software),
                    isSoftwareBlackout: software == 0, hardwareValue: hardwareValue, softwareDimming: software,
                    supportsBacklightOff: power.canTurnOff(key) && transport.read(endpoint, command: .powerMode, attempts: 1)?.current == 1,
                    isBuiltIn: isBuiltIn)
                newExternal[id] = display
                let existing = runtimes.withLock { $0[id] }
                if existing == nil || existing!.identity != key || !existing!.isRunning {
                    existing?.stop()
                    let runtime = ExternalBrightnessRuntime(id: id, endpoint: endpoint, reading: reading,
                        software: software, dimmer: blackout, transport: transport)
                    runtimes.withLock { $0[id] = runtime }
                }
                return display
            }
            return (displays, newTargets, newExternal)
        }
        targets = discovered.targets
        lastExternal = discovered.external
        let displays = discovered.displays
        nativeIdentities.withLock { state in
            state = Dictionary(uniqueKeysWithValues: displays.filter { $0.control == .native }.map { ($0.id, identity($0.id)) })
        }
        let externalIDs = Set(displays.filter { $0.control == .ddc }.map(\.id))
        runtimes.withLock { state in
            for id in Array(state.keys) where !externalIDs.contains(id) { state.removeValue(forKey: id)?.stop() }
        }
        return displays
    }

    nonisolated func readNativeBrightness(displays: [BrightnessDisplay]) async -> [BrightnessDisplay] {
        return displays.compactMap { original in
            guard original.control == .native, CGDisplayIsOnline(original.id) != 0,
                  let key = nativeIdentities.withLock({ $0[original.id] }),
                  CGDisplayVendorNumber(original.id) == key.vendor, CGDisplayModelNumber(original.id) == key.product,
                  CGDisplaySerialNumber(original.id) == key.serial,
                  let value = nativeControl.read(original.id) else { return nil }
            var display = original
            display.value = value
            display.issue = nil
            display.wasInterruptedBySystem = false
            return display
        }
    }

    func setBrightness(_ value: Double, displays: [BrightnessDisplay]) async -> [BrightnessDisplay] {
        await applyBrightness(value, displays: displays, useLiveTarget: false)
    }
    func settleBrightness(_ value: Double, displays: [BrightnessDisplay]) async -> [BrightnessDisplay] {
        await applyBrightness(value, displays: displays, useLiveTarget: true)
    }
    private func applyBrightness(_ requested: Double, displays: [BrightnessDisplay], useLiveTarget: Bool) async -> [BrightnessDisplay] {
        guard requested.isFinite else { return displays }
        let revision = cancellation.withLock { $0 }
        let animated = await MainActor.run { !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
        var result = displays
        var prepared: [Int: ExternalBrightnessRuntime] = [:]
        for (index, original) in displays.enumerated() where original.isControllable {
            guard cancellation.withLock({ $0 == revision }) else { break }
            var display = original
            let id = original.id
            guard let target = targets[display.id],
                  (CGDisplayIsOnline(display.id) != 0 && identity(display.id) == target.identity) || power.hasRecovery(display.id) else {
                display.issue = L10n.string("brightness.error.disconnected"); result[index] = display; continue
            }
            let value = min(1, max(0, useLiveTarget ? requests.withLock { $0[id] ?? requested } : requested))
            guard target.endpoint != nil else {
                let success = nativeControl.set(value, on: display.id, animated: animated)
                display.value = nativeControl.read(display.id)
                display.issue = success ? nil : L10n.string("brightness.error.system_failed")
                result[index] = display
                continue
            }
            if value > 0 || !power.enabled {
                let powerRef = self.power
                let displayID = display.id
                let restored = await runBlockingIO { powerRef.restore(displayID) }
                guard restored else {
                    display.issue = L10n.string("brightness.error.restore_backlight"); result[index] = display; continue
                }
            }
            var runtime = runtimes.withLock { $0[id] }
            if runtime == nil || runtime!.isStopped || runtime!.writer.failed || runtime!.fade.failed || runtime!.identity != target.identity || original.isBacklightOff {
                let transportRef = self.transport
                let targetIdentity = target.identity
                let reconnected = await runBlockingIO { () -> (Endpoint, BrightnessDDC.Reading)? in
                    guard let current = transportRef.endpoint(targetIdentity),
                          let reading = transportRef.read(current) else { return nil }
                    return (current, reading)
                }
                guard let (current, reading) = reconnected else {
                    display.issue = L10n.string("brightness.error.reconnect_failed"); result[index] = display; continue
                }
                guard cancellation.withLock({ $0 == revision }) else { break }
                targets[display.id] = Target(identity: target.identity, endpoint: current)
                runtime?.stop()
                let replacement = ExternalBrightnessRuntime(id: display.id, endpoint: current, reading: reading,
                    software: blackout.dimmingFactor(display.id), dimmer: blackout, transport: transport)
                runtime = replacement
                runtimes.withLock { $0[id] = replacement }
            }
            guard let runtime else { continue }
            let latest = min(1, max(0, useLiveTarget ? requests.withLock { $0[id] ?? value } : value))
            guard runtime.fade.retarget(latest, animated: animated) else {
                display.issue = L10n.string("brightness.error.software_dim_failed"); result[index] = display; continue
            }
            prepared[index] = runtime
        }
        for index in prepared.keys.sorted() {
            guard let runtime = prepared[index] else { continue }
            await runtime.waitUntilIdle()
            guard cancellation.withLock({ $0 == revision }) else { break }
            var display = result[index]
            let id = display.id
            guard CGDisplayIsOnline(display.id) != 0, identity(display.id) == runtime.identity else {
                display.issue = L10n.string("brightness.error.disconnected"); result[index] = display; continue
            }
            let intended = runtime.fade.target
            let expectedRaw = BrightnessDDC.rawValue(BrightnessScale.components(intended).hardware, maximum: runtime.maximum)
            let latest = useLiveTarget ? requests.withLock { $0[id] ?? intended } : intended
            let needsSoftwareReassert = BrightnessScale.components(intended).software < 1 && !runtime.isRunning
            let transportRef = self.transport
            let powerRef = self.power
            let requestsRef = self.requests
            let cancellationRef = self.cancellation
            let runtimeIdentity = runtime.identity
            let runtimeStillRunning = runtime.isRunning
            let runtimeFadeFailed = runtime.fade.failed
            let runtimeWriterFailed = runtime.writer.failed
            let settled = await runBlockingIO { () -> (endpoint: Endpoint?, reading: BrightnessDDC.Reading?, issue: String?) in
                // 复用单次 endpoint 查找完成稳态回写、读回校验与 DPMS 关背光，避免单次拖动扫描 3~4 次全量 EDID。
                guard let fresh = transportRef.endpoint(runtimeIdentity) else {
                    return (nil, nil, L10n.string("brightness.error.ddc_write_failed"))
                }
                if needsSoftwareReassert {
                    let success = transportRef.write(fresh, packet: BrightnessDDC.write(expectedRaw), while: {
                        cancellationRef.withLock { $0 == revision } &&
                        (!useLiveTarget || requestsRef.withLock { $0[id] ?? intended } == intended)
                    })
                    if success { BrightnessTrace.shared.record("ddc-settle", display: id, value: Double(expectedRaw)) }
                }
                var issue: String?
                let reading = transportRef.read(fresh)
                if let reading {
                    let raw = BrightnessDDC.rawValue(BrightnessScale.components(intended).hardware, maximum: reading.maximum)
                    if !runtimeStillRunning && abs(Int(reading.current) - Int(raw)) > 1 {
                        issue = L10n.string("brightness.error.ddc_rejected")
                    }
                } else {
                    issue = L10n.string("brightness.error.ddc_write_failed")
                }
                if runtimeFadeFailed { issue = L10n.string("brightness.error.software_dim_failed") }
                if runtimeWriterFailed { issue = L10n.string("brightness.error.ddc_write_failed") }
                if intended == 0, latest == 0, !runtimeStillRunning, issue == nil,
                   powerRef.enabled, powerRef.canTurnOff(runtimeIdentity) {
                    _ = powerRef.turnOff(id, link: transportRef.powerLink(for: fresh))
                }
                return (fresh, reading, issue)
            }
            if let fresh = settled.endpoint {
                targets[display.id] = Target(identity: runtime.identity, endpoint: fresh)
            }
            if let reading = settled.reading {
                display.hardwareValue = Double(reading.current) / Double(reading.maximum)
            }
            display.issue = settled.issue
            display.softwareDimming = blackout.dimmingFactor(display.id)
            display.isSoftwareBlackout = display.softwareDimming == 0
            display.isBacklightOff = power.isOff(display.id)
            if display.isBacklightOff { display.issue = nil }
            else if latest == 0, power.hasRecovery(display.id) { display.issue = L10n.string("brightness.error.backlight_unconfirmed") }
            display.value = display.isBacklightOff ? 0 : BrightnessScale.combined(hardware: display.hardwareValue ?? 0, software: display.softwareDimming)
            lastExternal[display.id] = display
            result[index] = display
        }
        return result
    }

    private func freshEndpoint(_ key: BrightnessDDC.Identity) -> Endpoint? {
        let matching = externalEndpoints().filter { $0.identity == key }
        return matching.count == 1 ? matching[0] : nil
    }

    private func externalEndpoints() -> [Endpoint] { transport.endpoints() }

    private func readBrightness(_ endpoint: Endpoint) -> BrightnessDDC.Reading? {
        transport.read(endpoint)
    }

    private func powerLink(_ endpoint: Endpoint) -> DisplayBacklightLink {
        transport.powerLink(for: endpoint)
    }
}
