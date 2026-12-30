import Foundation
import Darwin

/// 直接读取 libproc；仅在进程面板展开时维护差分，不启动 ps/top 子进程。
final class ProcessSampler {
    enum Mode: Equatable { case cpu, memory, disk, overview }
    struct Counter {
        let pid: Int32
        let started: UInt64
        let cpuTicks: UInt64
        let footprint: UInt64
        let readBytes: UInt64
        let writeBytes: UInt64
    }
    struct Ranked {
        let pid: Int32
        let value: Double
        let secondary: Double
    }
    struct Result {
        var items: [ProcessUsageItem] = []
        var available = false
        var pending = false
    }
    private struct ProcessIdentity: Hashable {
        let pid: Int32
        let started: UInt64
    }

    private var previous: [Int32: Counter] = [:]
    private var nameCache: [ProcessIdentity: String] = [:]
    private var timestamp: TimeInterval = 0
    private var mode: Mode?
    private var cached = Result()
    private var cachedOverview: (cpu: Result, memory: Result) = (Result(), Result())
    private let counterCollector: () -> [Counter]
    private let nameResolver: (Int32) -> String
    private let nanosecondsPerTick: Double = {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        return timebase.denom > 0 ? Double(timebase.numer) / Double(timebase.denom) : 1
    }()

    init(
        counterCollector: @escaping () -> [Counter] = ProcessSampler.collectSystemCounters,
        nameResolver: @escaping (Int32) -> String = ProcessSampler.resolveName
    ) {
        self.counterCollector = counterCollector
        self.nameResolver = nameResolver
    }

    /// 枚举全部进程号。注意 proc_listallpids 返回的是进程**个数**而不是字节数（与 proc_listpids 不同），
    /// 缓冲区按个数估算；若返回数恰好填满缓冲区则可能被截断，翻倍后重试。
    static func listPIDs() -> [Int32] {
        var capacity = max(1024, Int(proc_listallpids(nil, 0)) + 256)
        var pids: [Int32] = []
        for _ in 0..<5 {
            pids = [Int32](repeating: 0, count: capacity)
            let count = Int(pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) })
            guard count > 0 else { return [] }
            if count < capacity { return Array(pids.prefix(count)).filter { $0 > 0 } }
            capacity *= 2
        }
        return pids.filter { $0 > 0 }
    }

    func reset() {
        previous.removeAll(keepingCapacity: true)
        nameCache.removeAll(keepingCapacity: true)
        timestamp = 0; mode = nil; cached = Result(); cachedOverview = (Result(), Result())
    }

    static func collectSystemCounters() -> [Counter] {
        let pids = listPIDs()
        guard !pids.isEmpty else { return [] }
        var counters: [Counter] = []
        counters.reserveCapacity(pids.count)
        for pid in pids {
            var usage = rusage_info_v2()
            let result = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
            }
            guard result == 0 else { continue }
            counters.append(Counter(
                pid: pid,
                started: usage.ri_proc_start_abstime,
                cpuTicks: usage.ri_user_time &+ usage.ri_system_time,
                footprint: usage.ri_phys_footprint,
                readBytes: usage.ri_diskio_bytesread,
                writeBytes: usage.ri_diskio_byteswritten
            ))
        }
        return counters
    }

    private func cachedProcessName(pid: Int32, startedByPID: [Int32: UInt64]) -> String {
        guard let started = startedByPID[pid] else {
            return nameResolver(pid)
        }
        let identity = ProcessIdentity(pid: pid, started: started)
        if let cachedName = nameCache[identity] {
            return cachedName
        }
        let resolved = nameResolver(pid)
        nameCache[identity] = resolved
        return resolved
    }

    private func pruneNameCache(keeping counters: [Counter]) {
        guard !nameCache.isEmpty else { return }
        let liveIdentities = Set(counters.map { ProcessIdentity(pid: $0.pid, started: $0.started) })
        nameCache = nameCache.filter { liveIdentities.contains($0.key) }
    }

    static func resolveName(pid: Int32) -> String {
        var pathBuffer = [CChar](repeating: 0, count: 4096)
        let pathLen = pathBuffer.withUnsafeMutableBytes { proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }
        if pathLen > 0 {
            let fullPath = String(decoding: pathBuffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            let last = (fullPath as NSString).lastPathComponent
            if !last.isEmpty { return last }
        }
        var buffer = [CChar](repeating: 0, count: 1024)
        let length = buffer.withUnsafeMutableBytes { proc_name(pid, $0.baseAddress, UInt32($0.count)) }
        return length > 0 ? String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self) : "PID \(pid)"
    }

    static func rank(_ counters: [Counter], previous: [Int32: Counter], elapsed: Double, mode: Mode, nanosecondsPerTick: Double = 1) -> [Ranked] {
        counters.compactMap { counter -> Ranked? in
            if mode == .memory {
                return Ranked(pid: counter.pid, value: Double(counter.footprint), secondary: 0)
            }
            guard elapsed > 0, elapsed.isFinite, let old = previous[counter.pid], old.started == counter.started else { return nil }
            if mode == .cpu {
                guard counter.cpuTicks >= old.cpuTicks else { return nil }
                // 与活动监视器 / Stats 一样，一个核心为 100%，多线程进程可超过 100%。
                // ri_user_time / ri_system_time 是 Mach ticks，Apple Silicon 上通常不是纳秒。
                return Ranked(pid: counter.pid, value: Double(counter.cpuTicks - old.cpuTicks) * nanosecondsPerTick / elapsed / 10_000_000, secondary: 0)
            }
            guard counter.readBytes >= old.readBytes, counter.writeBytes >= old.writeBytes else { return nil }
            return Ranked(pid: counter.pid, value: Double(counter.readBytes - old.readBytes) / elapsed,
                          secondary: Double(counter.writeBytes - old.writeBytes) / elapsed)
        }.filter { $0.value > 0 || $0.secondary > 0 }.sorted {
            let a = mode == .disk ? $0.value + $0.secondary : $0.value
            let b = mode == .disk ? $1.value + $1.secondary : $1.value
            return a == b ? $0.pid < $1.pid : a > b
        }
    }

    func sample(_ requested: Mode, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Result {
        let previousMode = mode
        let sameMode = requested == previousMode
        mode = requested
        if sameMode, timestamp > 0, now - timestamp < 2 { return cached }
        // 刚从概览切到 CPU 详情（间隔 < 50ms）时复用概览已算好的 CPU Top 进程，不覆写基线避免闪白 2 秒。
        if requested == .cpu, previousMode == .overview, timestamp > 0, now - timestamp < 0.05, cachedOverview.cpu.available {
            cached = cachedOverview.cpu
            return cached
        }
        let counters = counterCollector()
        guard !counters.isEmpty else { reset(); return Result() }
        pruneNameCache(keeping: counters)
        let startedByPID = Dictionary(counters.map { ($0.pid, $0.started) }, uniquingKeysWith: { _, new in new })
        let tooClose = requested != .memory && timestamp > 0 && now - timestamp < 0.05
        if tooClose {
            // 间隔过短时保留旧 `previous`/`timestamp` 基线，下一次采样即可直接出有效差分，而不必重头等 2 秒。
            if sameMode {
                return cached
            }
            return Result(items: [], available: false, pending: true)
        }
        let pending = requested != .memory && (timestamp == 0 || now - timestamp > 15)
        let elapsed = max(0.001, now - timestamp)
        let ranked = (pending ? [] : Self.rank(counters, previous: previous, elapsed: elapsed, mode: requested, nanosecondsPerTick: nanosecondsPerTick)).prefix(5)
        let items = ranked.map { item in
            let name = cachedProcessName(pid: item.pid, startedByPID: startedByPID)
            let value: String
            switch requested {
            case .cpu, .overview: value = String(format: "%.1f%%", item.value)
            case .memory: value = Self.memoryString(item.value)
            case .disk: value = Self.rateString(item.value)
            }
            return ProcessUsageItem(name: name, valueString: value,
                secondaryValueString: requested == .disk ? Self.rateString(item.secondary) : nil, pid: item.pid)
        }
        previous = Dictionary(counters.map { ($0.pid, $0) }, uniquingKeysWith: { _, new in new })
        timestamp = now
        cached = Result(items: items, available: !pending, pending: pending)
        return cached
    }

    /// 概览页单次遍历同时提取 CPU 与内存 Top 进程，不增加额外系统调用开销。
    func sampleOverview(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> (cpu: Result, memory: Result) {
        let sameMode = mode == .overview
        mode = .overview
        if sameMode, timestamp > 0, now - timestamp < 2 { return cachedOverview }
        let counters = counterCollector()
        guard !counters.isEmpty else { reset(); return (Result(), Result()) }
        pruneNameCache(keeping: counters)
        let startedByPID = Dictionary(counters.map { ($0.pid, $0.started) }, uniquingKeysWith: { _, new in new })
        let cpuPending = (timestamp == 0 || now - timestamp < 0.05 || now - timestamp > 15)
        let elapsed = max(0.001, now - timestamp)
        let cpuRanked = (cpuPending ? [] : Self.rank(counters, previous: previous, elapsed: elapsed, mode: .cpu, nanosecondsPerTick: nanosecondsPerTick)).prefix(5)
        let memRanked = Self.rank(counters, previous: previous, elapsed: elapsed, mode: .memory, nanosecondsPerTick: nanosecondsPerTick).prefix(5)
        let cpuItems = cpuRanked.map { ProcessUsageItem(name: cachedProcessName(pid: $0.pid, startedByPID: startedByPID), valueString: String(format: "%.1f%%", $0.value), pid: $0.pid) }
        let memItems = memRanked.map { ProcessUsageItem(name: cachedProcessName(pid: $0.pid, startedByPID: startedByPID), valueString: Self.memoryString($0.value), pid: $0.pid) }
        previous = Dictionary(counters.map { ($0.pid, $0) }, uniquingKeysWith: { _, new in new })
        timestamp = now
        let cpuResult = Result(items: cpuItems, available: !cpuPending, pending: cpuPending)
        let memResult = Result(items: memItems, available: true, pending: false)
        cachedOverview = (cpuResult, memResult)
        return cachedOverview
    }

    private static func memoryString(_ bytes: Double) -> String {
        bytes >= 1_073_741_824 ? String(format: "%.1f GB", bytes / 1_073_741_824) : String(format: "%.0f MB", bytes / 1_048_576)
    }
    private static func rateString(_ bytes: Double) -> String {
        if bytes >= 1_048_576 { return String(format: "%.1f M", bytes / 1_048_576) }
        if bytes >= 1024 { return String(format: "%.0f K", bytes / 1024) }
        return String(format: "%.0f B", bytes)
    }
}
