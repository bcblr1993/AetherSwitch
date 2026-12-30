import Foundation
import Darwin
import SystemConfiguration
import CoreWLAN
import os

struct NetworkSnapshot: Sendable {
    var interfaces: [String] = []
    var selection = "auto"
    var interface = "不可用"
    var address = "不可用"
    var wifiName: String?
    var wifiTransmitMbps: Double?
    var wifiRSSI: Int?
    var available = false
    var pending = true
    var downloadRate = 0.0
    var uploadRate = 0.0
    var downloaded: UInt64 = 0
    var uploaded: UInt64 = 0
}

struct NetworkCounter: Equatable {
    var received: UInt64
    var sent: UInt64
}

/// Interface-local baselines prevent spikes on reconnect, selection and wake.
final class NetworkMonitor {
    private static let allowedInterfacePrefixes = ["en", "utun", "ppp", "bridge", "ipsec", "vlan", "bond", "pdp_ip"]
    private static let notificationQueue = DispatchQueue(
        label: "com.aethernative.aetherswitch.network.sc",
        qos: .utility
    )

    private final class StoreObserverToken: @unchecked Sendable {
        let changeGeneration = OSAllocatedUnfairLock<UInt64>(initialState: 0)
        func markChanged() {
            changeGeneration.withLock { $0 &+= 1 }
        }
    }

    private let defaults: UserDefaults
    private let nowProvider: () -> TimeInterval
    private var selection: String
    private let storeObserver = StoreObserverToken()
    private let dynamicStore: SCDynamicStore?
    private var observedStoreGeneration: UInt64 = 0
    private var previous: NetworkCounter?
    private var timestamp = 0.0
    private var active = ""
    private var downloaded: UInt64 = 0
    private var uploaded: UInt64 = 0
    private var detailsTimestamp = -Double.infinity
    private var wifiDetails: (name: String?, rate: Double?, rssi: Int?) = (nil, nil, nil)
    private var cachedPrimary = ""
    private var primaryTimestamp = -Double.infinity

    init(
        defaults: UserDefaults = .standard,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.defaults = defaults
        self.nowProvider = now
        self.selection = defaults.string(forKey: "networkInterface") ?? "auto"
        var context = SCDynamicStoreContext(
            version: 0,
            info: Unmanaged.passUnretained(storeObserver).toOpaque(),
            retain: { raw in
                UnsafeRawPointer(Unmanaged<StoreObserverToken>.fromOpaque(raw).retain().toOpaque())
            },
            release: { raw in
                Unmanaged<StoreObserverToken>.fromOpaque(raw).release()
            },
            copyDescription: nil
        )
        let store = SCDynamicStoreCreate(
            nil,
            "com.aethernative.aetherswitch.network" as CFString,
            { _, _, info in
                guard let info else { return }
                Unmanaged<StoreObserverToken>.fromOpaque(info).takeUnretainedValue().markChanged()
            },
            &context
        )
        self.dynamicStore = store
        if let store {
            let keys: [CFString] = [
                "State:/Network/Global/IPv4" as CFString,
                "State:/Network/Global/IPv6" as CFString
            ]
            let patterns: [CFString] = [
                "State:/Network/Interface/[^/]+/AirPort" as CFString
            ]
            if SCDynamicStoreSetNotificationKeys(store, keys as CFArray, patterns as CFArray) {
                SCDynamicStoreSetDispatchQueue(store, Self.notificationQueue)
            }
        }
    }

    deinit {
        if let dynamicStore {
            SCDynamicStoreSetDispatchQueue(dynamicStore, nil)
        }
    }

    func select(_ interface: String, persist: Bool = true) {
        guard selection != interface else { return }
        selection = interface
        if persist {
            defaults.set(interface, forKey: "networkInterface")
        }
        active = ""; previous = nil; timestamp = 0
        downloaded = 0; uploaded = 0
        cachedPrimary = ""; primaryTimestamp = -Double.infinity
    }
    func pause() { previous = nil; timestamp = 0 }

    static func delta(_ current: NetworkCounter, previous: NetworkCounter) -> NetworkCounter? {
        let max32 = UInt64(UInt32.max)
        let wrapThreshold = max32 - 1_073_741_824

        func calculateDelta(current: UInt64, previous: UInt64) -> UInt64? {
            if current >= previous {
                return current - previous
            }
            if previous <= max32 && previous >= wrapThreshold && current <= 1_073_741_824 {
                return (max32 - previous) + current + 1
            }
            return nil
        }

        guard let deltaReceived = calculateDelta(current: current.received, previous: previous.received),
              let deltaSent = calculateDelta(current: current.sent, previous: previous.sent) else {
            return nil
        }
        // 允许 100 GB 单周期上限，适配 10GbE / 雷雳网桥在 10~20s 后台间隔下的真实吞吐，同时拦截异常跳变。
        guard deltaReceived < 100_000_000_000, deltaSent < 100_000_000_000 else { return nil }
        return NetworkCounter(received: deltaReceived, sent: deltaSent)
    }

    static func isSelectableInterface(_ name: String) -> Bool {
        allowedInterfacePrefixes.contains { name.hasPrefix($0) }
    }

    /// 地址优先级（从高到低）：有效 IPv4 > 全局 IPv6 > 链路本地 IPv4 (169.254.x.x) > 链路本地 IPv6 (fe80::)。
    /// 同等级时保留先枚举到的地址，避免后出现的链路本地或别名地址覆写有效主地址。
    static func mergedAddress(existing: String?, candidate: String) -> String {
        guard let existing else { return candidate }
        return addressRank(candidate) > addressRank(existing) ? candidate : existing
    }

    private static func addressRank(_ address: String) -> Int {
        let lower = address.lowercased()
        if lower.contains(":") {
            return lower.hasPrefix("fe80:") ? 1 : 3
        }
        return lower.hasPrefix("169.254.") ? 2 : 4
    }

    /// 使用 `sysctl(NET_RT_IFLIST2)` 读取 64 位原生 `if_data64` 字节计数，彻底避免 32 位 `if_data` 4 GiB 回绕丢数据。
    static func readInterfaceCounters64() -> [String: NetworkCounter] {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length: size_t = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &length, nil, 0) == 0, length > 0 else { return [:] }
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &length, nil, 0) == 0, length > 0 else { return [:] }

        var counters: [String: NetworkCounter] = [:]
        buffer.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            let headerMinSize = MemoryLayout<if_msghdr>.size
            let header2Size = MemoryLayout<if_msghdr2>.size
            while offset + headerMinSize <= length {
                let msg = base.advanced(by: offset).loadUnaligned(as: if_msghdr.self)
                let msgLen = Int(msg.ifm_msglen)
                guard msgLen >= headerMinSize, offset + msgLen <= length else { break }
                if Int32(msg.ifm_type) == RTM_IFINFO2, offset + header2Size <= length {
                    let msg2 = base.advanced(by: offset).loadUnaligned(as: if_msghdr2.self)
                    let flags = UInt32(bitPattern: msg2.ifm_flags)
                    if (flags & UInt32(IFF_UP)) != 0, (flags & UInt32(IFF_LOOPBACK)) == 0 {
                        var nameBuf = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                        if if_indextoname(UInt32(msg2.ifm_index), &nameBuf) != nil {
                            let name = String(decoding: nameBuf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                            if !name.isEmpty {
                                counters[name] = NetworkCounter(
                                    received: msg2.ifm_data.ifi_ibytes,
                                    sent: msg2.ifm_data.ifi_obytes
                                )
                            }
                        }
                    }
                }
                offset += msgLen
            }
        }
        return counters
    }

    func sample(detailed: Bool = false) -> NetworkSnapshot {
        var result = NetworkSnapshot(); result.selection = selection
        let storeGen = storeObserver.changeGeneration.withLock { $0 }
        if storeGen != observedStoreGeneration {
            observedStoreGeneration = storeGen
            primaryTimestamp = -Double.infinity
            detailsTimestamp = -Double.infinity
        }

        var addresses: [String: String] = [:]
        var counters = Self.readInterfaceCounters64()
        let needFallbackCounters = counters.isEmpty
        if detailed || needFallbackCounters {
            var first: UnsafeMutablePointer<ifaddrs>?
            if getifaddrs(&first) == 0, let first {
                defer { freeifaddrs(first) }
                for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
                    let item = pointer.pointee
                    let name = String(cString: item.ifa_name)
                    guard item.ifa_flags & UInt32(IFF_UP) != 0, item.ifa_flags & UInt32(IFF_LOOPBACK) == 0,
                          let address = item.ifa_addr else { continue }
                    if needFallbackCounters && address.pointee.sa_family == UInt8(AF_LINK), let data = item.ifa_data {
                        let info = data.assumingMemoryBound(to: if_data.self).pointee
                        counters[name] = NetworkCounter(received: UInt64(info.ifi_ibytes), sent: UInt64(info.ifi_obytes))
                    } else if detailed && address.pointee.sa_family == UInt8(AF_INET) {
                        let ip = UnsafeRawPointer(address).assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr
                        var ipCopy = ip
                        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                        if inet_ntop(AF_INET, &ipCopy, &buffer, socklen_t(buffer.count)) != nil {
                            let candidate = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                            addresses[name] = Self.mergedAddress(existing: addresses[name], candidate: candidate)
                        }
                    } else if detailed && address.pointee.sa_family == UInt8(AF_INET6) {
                        let ip6 = UnsafeRawPointer(address).assumingMemoryBound(to: sockaddr_in6.self).pointee.sin6_addr
                        var ip6Copy = ip6
                        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                        if inet_ntop(AF_INET6, &ip6Copy, &buffer, socklen_t(buffer.count)) != nil {
                            let candidate = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                            addresses[name] = Self.mergedAddress(existing: addresses[name], candidate: candidate)
                        }
                    }
                }
            } else if needFallbackCounters {
                pause(); return result
            }
        }
        guard !counters.isEmpty else { pause(); return result }

        let now = nowProvider()
        let primaryTTL = (detailed || counters[cachedPrimary] == nil) ? 3.0 : 30.0
        let primary: String
        if selection != "auto" {
            primary = ""
        } else if now - primaryTimestamp < primaryTTL, !cachedPrimary.isEmpty {
            primary = cachedPrimary
        } else {
            let globalV4 = SCDynamicStoreCopyValue(dynamicStore, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
            let p4 = globalV4?["PrimaryInterface"] as? String
            if let p4, !p4.isEmpty {
                primary = p4
            } else {
                let globalV6 = SCDynamicStoreCopyValue(dynamicStore, "State:/Network/Global/IPv6" as CFString) as? [String: Any]
                primary = globalV6?["PrimaryInterface"] as? String ?? ""
            }
            cachedPrimary = primary
            primaryTimestamp = now
        }
        if detailed || (selection == "auto" && primary.isEmpty) {
            result.interfaces = counters.keys.filter(Self.isSelectableInterface).sorted()
        }
        let selected = selection == "auto" ? (!primary.isEmpty ? primary : result.interfaces.first(where: { $0.hasPrefix("en") }) ?? result.interfaces.first ?? "") : selection
        result.interface = selected.isEmpty ? "不可用" : selected
        result.address = addresses[selected] ?? "不可用"
        guard let counter = counters[selected] else { pause(); return result }
        result.available = true
        if selected != active {
            active = selected; previous = nil; downloaded = 0; uploaded = 0
            detailsTimestamp = -Double.infinity; wifiDetails = (nil, nil, nil)
        }
        if detailed {
            if now - detailsTimestamp >= 15 {
                detailsTimestamp = now
                if let wifi = CWWiFiClient.shared().interface(withName: selected), wifi.powerOn() {
                    let rate = wifi.transmitRate(), rssi = wifi.rssiValue()
                    wifiDetails = (wifi.ssid(), rate > 0 ? rate : nil, rssi != 0 ? rssi : nil)
                } else { wifiDetails = (nil, nil, nil) }
            }
            result.wifiName = wifiDetails.name
            result.wifiTransmitMbps = wifiDetails.rate
            result.wifiRSSI = wifiDetails.rssi
        }
        if let previous, timestamp > 0, now > timestamp,
           let delta = Self.delta(counter, previous: previous) {
            result.pending = false
            result.downloadRate = Double(delta.received) / (now - timestamp)
            result.uploadRate = Double(delta.sent) / (now - timestamp)
            downloaded += delta.received; uploaded += delta.sent
        }
        previous = counter; timestamp = now
        result.downloaded = downloaded; result.uploaded = uploaded
        return result
    }
}
