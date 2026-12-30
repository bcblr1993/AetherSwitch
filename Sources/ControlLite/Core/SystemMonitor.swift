import Foundation
import Darwin
import IOKit

/// 进程占用简要信息
public struct ProcessUsageItem: Identifiable, Sendable {
    public var id: String { pid.map(String.init) ?? name }
    public let name: String
    public let valueString: String
    public let secondaryValueString: String?
    public let pid: Int32?

    public init(name: String, valueString: String, secondaryValueString: String? = nil, pid: Int32? = nil) {
        self.name = name
        self.valueString = valueString
        self.secondaryValueString = secondaryValueString
        self.pid = pid
    }
}

/// 扩展系统深度指标
public struct SystemMetrics: Sendable {
    // 基础概览
    public var cpuUsage: Double = 0.0
    public var gpuUsage: Double = 0.0
    public var gpuAvailable: Bool = false
    public var ramPercent: Int = 0
    public var ramUsedGB: Double = 0.0
    public var ramTotalGB: Double = 0.0
    public var diskPercent: Int = 0
    public var diskUsedGB: Double = 0.0
    public var diskTotalGB: Double = 0.0
    public var diskFreeGB: Double = 0.0
    public var netDownloadBytesSec: Double = 0.0
    public var netUploadBytesSec: Double = 0.0
    var network = NetworkSnapshot()
    var battery = BatterySnapshot()
    public var accessoryBatteries: [AccessoryBattery] = []

    // CPU 深度指标 (图 1)
    public var cpuSystemUsage: Double = 0.0
    public var cpuUserUsage: Double = 0.0
    public var cpuIdleUsage: Double = 0.0
    public var cpuECoreUsage: Double = 0.0
    public var cpuPCoreUsage: Double = 0.0
    public var cpuCoreLoads: [Double] = []      // 各逻辑核心利用率
    public var cpuCoreKinds: [CPUCoreKind] = []
    public var cpuModelName = ""
    public var cpuLogicalCoreCount = 0
    public var cpuECoreCount = 0
    public var cpuPCoreCount = 0
    public var cpuTemperature: Double?
    public var cpuMaxTemperature: Double?
    public var fanRPMs: [Int] = []
    public var thermalStateLevel: String = "正常"
    public var thermalStateCode: Int = 0
    public var cpuFrequencyMHz: Double?
    public var cpuFrequencyMaximumMHz: Double?
    public var cpuEFrequencyMHz: Double?
    public var cpuPFrequencyMHz: Double?
    public var cpuHistory: [Double] = []        // 负载历史波形 (0~100)
    public var loadAvg1m: Double = 0.0
    public var loadAvg5m: Double = 0.0
    public var loadAvg15m: Double = 0.0
    public var uptimeString: String = "1天0小时"
    public var cpuTopProcesses: [ProcessUsageItem] = []

    // GPU 深度指标 (图 2)
    public var gpuModelName: String = "Apple Silicon"
    public var gpuCoreCount: Int = 0
    public var gpuRenderUsage: Double = 0.0
    public var gpuTilerUsage: Double = 0.0
    public var gpuRenderAvailable = false
    public var gpuTilerAvailable = false
    public var gpuTemperature: Double?
    public var gpuHistory: [Double] = []
    public var screenFPS: Double?
    public var aneWatts: Double?
    public var socPowerWatts: Double? = nil
    public var cpuPowerWatts: Double? = nil
    public var gpuPowerWatts: Double? = nil
    public var adapterWatts: Int? = nil
    public var batteryPowerWatts: Double? = nil

    // 内存 RAM 深度指标 (图 3)
    public var ramAppGB: Double = 0.0
    public var ramWiredGB: Double = 0.0
    public var ramCompressedGB: Double = 0.0
    public var ramFreeGB: Double = 0.0
    public var ramSwapUsedMB: Double = 0.0
    public var ramSwapTotalMB: Double = 0.0
    public var ramCacheGB: Double = 0.0
    public var ramPressureLevel: String = "不可用"
    public var ramPressureCode: Int32? = nil
    public var ramHistory: [Double] = []
    public var ramTopProcesses: [ProcessUsageItem] = []

    // 磁盘深度指标 (图 4)
    public var diskReadBytesSec: Double = 0.0
    public var diskWriteBytesSec: Double = 0.0
    public var diskIOAvailable = false
    public var diskIOPending = false
    public var diskVolumeName = "启动磁盘"
    public var diskVolumes: [DiskVolume] = []
    public var diskSelectedPath = "/"
    public var diskFileSystem = ""
    public var diskModel = ""
    public var diskHealth: DiskHealth?
    public var diskReadHistory: [Double] = []
    public var diskWriteHistory: [Double] = []
    public var diskTopProcesses: [ProcessUsageItem] = []
    public var topProcessesAvailable = false
    public var topProcessesPending = false

    public init() {}

    public var downloadSpeedFormatted: String {
        formatBytesRate(netDownloadBytesSec)
    }

    public var uploadSpeedFormatted: String {
        formatBytesRate(netUploadBytesSec)
    }

    public var menuBarDownloadFormatted: String {
        formatMenuBarRate(netDownloadBytesSec)
    }

    public var menuBarUploadFormatted: String {
        formatMenuBarRate(netUploadBytesSec)
    }

    public var diskReadSpeedFormatted: String {
        formatBytesRate(diskReadBytesSec) + "/s"
    }

    public var diskWriteSpeedFormatted: String {
        formatBytesRate(diskWriteBytesSec) + "/s"
    }

    private func formatBytesRate(_ rate: Double) -> String {
        if rate >= 1024 * 1024 * 100 {
            return String(format: "%.0fM", rate / (1024 * 1024))
        } else if rate >= 1024 * 1024 {
            return String(format: "%.1fM", rate / (1024 * 1024))
        } else if rate >= 1024 {
            return String(format: "%.0fK", rate / 1024)
        } else {
            return String(format: "%.0fB", rate)
        }
    }

    private func formatMenuBarRate(_ rate: Double) -> String {
        if rate >= 1024 * 1024 * 100 {
            return String(format: "%.0f MB/s", rate / (1024 * 1024))
        } else if rate >= 1024 * 1024 {
            return String(format: "%.1f MB/s", rate / (1024 * 1024))
        } else if rate >= 1024 {
            return String(format: "%.0f KB/s", rate / 1024)
        } else if rate > 0 {
            return String(format: "%.0f B/s", rate)
        } else {
            return "0 KB/s"
        }
    }
}

/// 高性能底层硬件监控器
public final class SystemMonitor: @unchecked Sendable {
    public static let shared = SystemMonitor()

    private let defaults: UserDefaults
    private let nowProvider: () -> TimeInterval
    private let hostPort = mach_host_self()
    private let kernelPageSize: Double
    private var previousAggregateTicks: [UInt32]?
    private var lastAggregateCPU = CPUDetail(idle: 100)
    private var prevCpuInfo: processor_info_array_t?
    private var numPrevCpuInfo: mach_msg_type_number_t = 0
    private var numCPUs: UInt32 = 0
    private var eCoreCount: Int = 0
    private var pCoreCount: Int = 0
    private var coreKinds: [CPUCoreKind] = []
    private var chipName: String = "Apple Silicon"
    private var gpuCores: Int = 0
    private let sampleLock = NSLock()
    private var gpuService: io_service_t = 0
    private var gpuModel: String?
    private let processes = ProcessSampler()
    private let hardware = HardwareDetails()
    private var capacityTimestamp = -Double.infinity
    private var cachedCapacity: (usedGB: Double, totalGB: Double, percent: Int, freeGB: Double, path: String, volumeName: String)?
    private var lastEffectiveDiskPath = "/"
    private let disks: DiskDetails
    private let networkMonitor: NetworkMonitor
    private let batteryMonitor = BatteryMonitor()
    private let accessoryBatteryMonitor: AccessoryBatteryMonitor
    static let selectedDiskPathKey = "selectedDiskPath"
    private var preferredDiskPath = "/"
    private let selectionLock = NSLock()
    private var pendingDiskPath: String?
    private var pendingNetworkInterface: String?
    private var pendingBaselineReset = false
    private var pendingFoldVisibleMetrics: Set<MenuBarMetric>?
    private static let maintenanceQueue = DispatchQueue(
        label: "com.aethernative.aetherswitch.monitor.maintenance",
        qos: .utility
    )

    var cpuTemperatureSampleCountForTesting: Int {
        sampleLock.lock()
        defer { sampleLock.unlock() }
        return hardware.cpuTemperatureSampleCountForTesting
    }

    var hasActiveGPUServiceForTesting: Bool {
        sampleLock.lock()
        defer { sampleLock.unlock() }
        return gpuService != 0
    }

    var hasActiveDetailedCPUBufferForTesting: Bool {
        sampleLock.lock()
        defer { sampleLock.unlock() }
        return prevCpuInfo != nil
    }

    var selectedDiskPathForTesting: String {
        sampleLock.lock()
        defer { sampleLock.unlock() }
        applyPendingSelections()
        return preferredDiskPath
    }

    public func selectDisk(path: String) {
        defaults.set(path, forKey: Self.selectedDiskPathKey)
        selectionLock.lock()
        pendingDiskPath = path
        selectionLock.unlock()
        if sampleLock.try() {
            defer { sampleLock.unlock() }
            applyPendingSelections()
        }
    }

    private func applyPendingSelections() {
        selectionLock.lock()
        let shouldResetBaselines = pendingBaselineReset
        pendingBaselineReset = false
        let foldVisible = pendingFoldVisibleMetrics
        pendingFoldVisibleMetrics = nil
        let diskPath = pendingDiskPath
        pendingDiskPath = nil
        let netInterface = pendingNetworkInterface
        pendingNetworkInterface = nil
        selectionLock.unlock()

        if shouldResetBaselines {
            resetSamplingBaselinesLocked()
        }
        if let foldVisible {
            releaseExpandedResourcesLocked(keepingVisible: foldVisible)
        }
        if let diskPath, preferredDiskPath != diskPath {
            preferredDiskPath = diskPath
            cachedCapacity = nil
            capacityTimestamp = -Double.infinity
            disks.reset()
            diskReadHistoryBuffer.removeAll()
            diskWriteHistoryBuffer.removeAll()
        }
        if let netInterface {
            networkMonitor.select(netInterface, persist: false)
        }
    }

    private func resetSamplingBaselinesLocked() {
        capacityTimestamp = -Double.infinity
        previousAggregateTicks = nil
        lastAggregateCPU = CPUDetail(idle: 100)
        resetCPUDetails()
        releaseGPUService()
        networkMonitor.pause()
        disks.reset()
        processes.reset()
        hardware.resetAll()
        batteryMonitor.reset()
        accessoryBatteryMonitor.reset()
    }

    private func releaseExpandedResourcesLocked(keepingVisible visibleMetrics: Set<MenuBarMetric>) {
        resetCPUDetails()
        disks.reset()
        processes.reset()
        hardware.reset()
        accessoryBatteryMonitor.reset()
        cpuHistoryBuffer.removeAll(keepingCapacity: false)
        gpuHistoryBuffer.removeAll(keepingCapacity: false)
        ramHistoryBuffer.removeAll(keepingCapacity: false)
        diskReadHistoryBuffer.removeAll(keepingCapacity: false)
        diskWriteHistoryBuffer.removeAll(keepingCapacity: false)
        if !visibleMetrics.contains(.temperature) {
            hardware.resetTemperature()
        }
        if !visibleMetrics.contains(.gpu) {
            releaseGPUService()
        }
        if !visibleMetrics.contains(.cpu) {
            previousAggregateTicks = nil
        }
        if !visibleMetrics.contains(.network) {
            networkMonitor.pause()
        }
    }

    func withSampleLockForTesting<T>(_ body: () -> T) -> T {
        sampleLock.lock()
        defer { sampleLock.unlock() }
        return body()
    }

    func injectCachedDiskVolumeForTesting(_ volume: DiskVolume) {
        sampleLock.lock()
        defer { sampleLock.unlock() }
        disks.injectCachedVolumeForTesting(volume)
        cachedCapacity = nil
        capacityTimestamp = -Double.infinity
    }

    func clearCachedDiskVolumesForTesting() {
        sampleLock.lock()
        defer { sampleLock.unlock() }
        disks.clearVolumeOverridesForTesting()
        cachedCapacity = nil
        capacityTimestamp = -Double.infinity
    }

    // 展开期间保留最近 60 个采样点，折叠时停止并清除基线。
    private var cpuHistoryBuffer: [Double] = []
    private var gpuHistoryBuffer: [Double] = []
    private var ramHistoryBuffer: [Double] = []
    private var diskWriteHistoryBuffer: [Double] = []
    private var diskReadHistoryBuffer: [Double] = []

    init(
        defaults: UserDefaults = .standard,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        accessoryBatteryMonitor: AccessoryBatteryMonitor? = nil
    ) {
        self.defaults = defaults
        self.nowProvider = now
        var rawPageSize: vm_size_t = 0
        if host_page_size(hostPort, &rawPageSize) == KERN_SUCCESS, rawPageSize > 0 {
            self.kernelPageSize = Double(rawPageSize)
        } else {
            self.kernelPageSize = Double(getpagesize())
        }
        self.disks = DiskDetails(now: now)
        self.networkMonitor = NetworkMonitor(defaults: defaults, now: now)
        self.accessoryBatteryMonitor = accessoryBatteryMonitor ?? AccessoryBatteryMonitor(now: now)
        if let persistedDisk = defaults.string(forKey: Self.selectedDiskPathKey), !persistedDisk.isEmpty {
            self.preferredDiskPath = persistedDisk
        }

        var numCPUsU: natural_t = 0
        var mib = [CTL_HW, HW_NCPU]
        var sizeOfNumCPUsU = MemoryLayout<natural_t>.size
        _ = mib.withUnsafeMutableBufferPointer { ptr in
            sysctl(ptr.baseAddress, 2, &numCPUsU, &sizeOfNumCPUsU, nil, 0)
        }
        self.numCPUs = UInt32(numCPUsU)

        // 读取芯片型号
        var nameBuf = [CChar](repeating: 0, count: 256)
        var nameSize = nameBuf.count
        if sysctlbyname("machdep.cpu.brand_string", &nameBuf, &nameSize, nil, 0) == 0 {
            self.chipName = String(decoding: nameBuf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
        coreKinds = readCoreKinds(count: Int(numCPUs))
        eCoreCount = coreKinds.filter { $0 == .efficiency }.count
        pCoreCount = coreKinds.filter { $0 == .performance }.count
    }

    deinit {
        mach_port_deallocate(mach_task_self_, hostPort)
        releaseGPUService()
        if let prevCpuInfo = prevCpuInfo {
            let prevSize = vm_size_t(numPrevCpuInfo) * vm_size_t(MemoryLayout<integer_t>.size)
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: prevCpuInfo)), prevSize)
        }
    }

    /// Sleep excludes time from systemUptime; wake must not divide sleep traffic by an awake interval.
    /// Non-blocking when `sampleLock` is contended by a background tick so `@MainActor` never stalls.
    func resetSamplingBaselines() {
        selectionLock.lock()
        pendingBaselineReset = true
        selectionLock.unlock()
        if sampleLock.try() {
            defer { sampleLock.unlock() }
            applyPendingSelections()
        } else {
            Self.maintenanceQueue.async { [weak self] in
                guard let self else { return }
                self.sampleLock.lock()
                defer { self.sampleLock.unlock() }
                self.applyPendingSelections()
            }
        }
    }

    /// 面板折叠或菜单栏指标清空时立即释放所有展开态高阶采样句柄与缓存，
    /// 避免 `.iconOnly` 模式（后台定时器停止）永久滞留 `AppleSMC` / `IOAccelerator` / `IOReport` / `prevCpuInfo`。
    public func releaseExpandedResources(keepingVisible visibleMetrics: Set<MenuBarMetric>) {
        selectionLock.lock()
        pendingFoldVisibleMetrics = visibleMetrics
        selectionLock.unlock()
        if sampleLock.try() {
            defer { sampleLock.unlock() }
            applyPendingSelections()
        } else {
            Self.maintenanceQueue.async { [weak self] in
                guard let self else { return }
                self.sampleLock.lock()
                defer { self.sampleLock.unlock() }
                self.applyPendingSelections()
            }
        }
    }

    /// 供单元测试同步验证折叠态资源回收。
    func releaseExpandedResourcesSync(keepingVisible visibleMetrics: Set<MenuBarMetric>) {
        sampleLock.lock()
        defer { sampleLock.unlock() }
        selectionLock.lock()
        pendingFoldVisibleMetrics = visibleMetrics
        selectionLock.unlock()
        applyPendingSelections()
    }

    // MARK: - 采样分流

    public func sample(fullMetrics: Bool = true, activeTab: String = "overview", includeProcesses: Bool = false, visibleMetrics: Set<MenuBarMetric> = Set(MenuBarMetric.allCases)) -> SystemMetrics {
        sampleLock.lock()
        defer { sampleLock.unlock() }
        applyPendingSelections()
        let activeTab = PanelTab.normalize(activeTab)
        let currentNow = nowProvider()
        var m = SystemMetrics()
        m.gpuModelName = chipName
        m.gpuCoreCount = gpuCores
        m.cpuModelName = chipName
        m.cpuLogicalCoreCount = Int(numCPUs)
        m.cpuECoreCount = eCoreCount
        m.cpuPCoreCount = pCoreCount
        m.cpuCoreKinds = coreKinds

        // 1. 基础轻量核心指标（RAM、网络、磁盘、CPU、GPU）- 均采用微秒级系统内核原生采样
        let requested = SamplingPlan.metrics(visible: visibleMetrics, full: fullMetrics, tab: activeTab)
        if requested.contains(.ram) {
            let ramData = fetchRAMDetailed(includeSwap: fullMetrics && (activeTab == "ram" || activeTab == "overview"))
            m.ramPercent = ramData.percent
            m.ramUsedGB = ramData.usedGB
            m.ramTotalGB = ramData.totalGB
            m.ramAppGB = ramData.appGB
            m.ramWiredGB = ramData.wiredGB
            m.ramCompressedGB = ramData.compressedGB
            m.ramFreeGB = ramData.freeGB
            m.ramSwapUsedMB = ramData.swapUsedMB
            m.ramSwapTotalMB = ramData.swapTotalMB
            m.ramCacheGB = ramData.cacheGB
            m.ramPressureLevel = ramData.pressure
            m.ramPressureCode = ramData.pressureCode
        }
        if requested.contains(.network) {
            let network = networkMonitor.sample(detailed: fullMetrics && activeTab == "network")
            m.network = network
            let (downRate, upRate) = (network.downloadRate, network.uploadRate)
            m.netDownloadBytesSec = downRate
            m.netUploadBytesSec = upRate
        } else { networkMonitor.pause() }
        if requested.contains(.disk) {
            let disk = fetchDisk()
            m.diskUsedGB = disk.usedGB
            m.diskTotalGB = disk.totalGB
            m.diskPercent = disk.percent
            m.diskFreeGB = disk.freeGB
            m.diskSelectedPath = disk.path
            m.diskVolumeName = disk.volumeName
        }
        if requested.contains(.cpu) {
            // CPU 原生 Mach 内核采样
            let aggregate = fetchCPULightweight()
            let cpuDetail: CPUDetail
            if fullMetrics && activeTab == "cpu" { cpuDetail = fetchCPUDetailed() }
            else { resetCPUDetails(); cpuDetail = aggregate }
            // 总体指标始终采用连续采样的计数器，避免重新打开面板后
            // 误用上一次展开以来的多核平均值，或首次多核基线的零值。
            m.cpuUsage = aggregate.total
            m.cpuUserUsage = aggregate.user
            m.cpuSystemUsage = aggregate.system
            m.cpuIdleUsage = aggregate.idle
            m.cpuECoreUsage = cpuDetail.eCore
            m.cpuPCoreUsage = cpuDetail.pCore
            m.cpuCoreLoads = cpuDetail.coreLoads
        } else { previousAggregateTicks = nil; resetCPUDetails() }
        if requested.contains(.gpu) {
            // GPU 原生 IOKit IOAccelerator 采样
            let gpuDetail = fetchAppleSiliconGPU()
            m.gpuAvailable = gpuDetail.available
            m.gpuUsage = gpuDetail.total
            m.gpuRenderUsage = gpuDetail.render
            m.gpuTilerUsage = gpuDetail.tiler
            m.gpuRenderAvailable = gpuDetail.renderAvailable
            m.gpuTilerAvailable = gpuDetail.tilerAvailable
            if let model = gpuDetail.model, !model.isEmpty {
                m.gpuModelName = model
            }
            m.gpuCoreCount = gpuDetail.cores
        } else {
            releaseGPUService()
        }
        if fullMetrics && activeTab == "disk" {
            let io = disks.sample(path: preferredDiskPath)
            m.diskVolumes = io.volumes
            if let volume = io.selected {
                lastEffectiveDiskPath = volume.path
                m.diskSelectedPath = volume.path
                m.diskVolumeName = volume.name
                m.diskFileSystem = volume.fileSystem
                m.diskModel = volume.model
                m.diskTotalGB = volume.totalGB
                m.diskFreeGB = volume.freeGB
                m.diskUsedGB = max(0, volume.totalGB - volume.freeGB)
                m.diskPercent = m.diskTotalGB > 0 ? min(100, max(0, Int((m.diskUsedGB / m.diskTotalGB) * 100))) : 0
                cachedCapacity = (m.diskUsedGB, m.diskTotalGB, m.diskPercent, m.diskFreeGB, volume.path, volume.name)
                capacityTimestamp = volume.path == preferredDiskPath ? currentNow : -Double.infinity
            }
            m.diskHealth = io.health
            m.diskIOAvailable = io.available
            m.diskIOPending = io.pending
            m.diskReadBytesSec = io.read
            m.diskWriteBytesSec = io.write
            if io.available {
                appendHistory(&diskReadHistoryBuffer, value: io.read)
                appendHistory(&diskWriteHistoryBuffer, value: io.write)
                m.diskReadHistory = diskReadHistoryBuffer
                m.diskWriteHistory = diskWriteHistoryBuffer
            }
        } else {
            disks.reset()
        }
        if requested.contains(.temperature) || (fullMetrics && ["overview", "cpu", "gpu"].contains(activeTab)) {
            let includeGPU = fullMetrics && ["overview", "gpu"].contains(activeTab)
            let temps = hardware.sampleTemperature(chip: chipName, includeGPU: includeGPU)
            m.cpuTemperature = temps.cpuAverage
            m.cpuMaxTemperature = temps.cpuMaximum
            m.gpuTemperature = temps.gpu
            if fullMetrics && ["overview", "cpu"].contains(activeTab) {
                m.fanRPMs = hardware.sampleFans(chip: chipName)
            }
            let thermal = HardwareMath.thermalStateDescription(ProcessInfo.processInfo.thermalState)
            m.thermalStateLevel = thermal.label
            m.thermalStateCode = thermal.code
        } else if !fullMetrics || activeTab != "battery" {
            hardware.resetTemperature()
        }
        if fullMetrics && ["cpu", "gpu"].contains(activeTab) {
            let details = hardware.sample(tab: activeTab, chip: chipName, efficiencyCount: eCoreCount, performanceCount: pCoreCount)
            m.cpuFrequencyMHz = details.frequency.total
            m.cpuFrequencyMaximumMHz = details.frequency.maximum
            m.cpuEFrequencyMHz = details.frequency.efficiency
            m.cpuPFrequencyMHz = details.frequency.performance
            m.screenFPS = details.fps
            m.aneWatts = details.power.aneWatts
            m.cpuPowerWatts = details.power.cpuPowerWatts
            m.gpuPowerWatts = details.power.gpuPowerWatts
            m.socPowerWatts = details.power.socPowerWatts
        } else { hardware.reset() }
        if fullMetrics && ["overview", "battery"].contains(activeTab) {
            let chip = chipName
            m.battery = batteryMonitor.sample(fallbackTemperature: { [hardware] in hardware.sampleBatteryTemperature(chip: chip) })
            m.adapterWatts = m.battery.adapterWatts
            m.batteryPowerWatts = m.battery.batteryPowerWatts
        }
        if fullMetrics && activeTab == "battery" {
            m.accessoryBatteries = accessoryBatteryMonitor.sample()
        } else {
            accessoryBatteryMonitor.reset()
        }
        guard fullMetrics else {
            processes.reset()
            cpuHistoryBuffer.removeAll(keepingCapacity: true)
            gpuHistoryBuffer.removeAll(keepingCapacity: true)
            ramHistoryBuffer.removeAll(keepingCapacity: true)
            diskReadHistoryBuffer.removeAll(keepingCapacity: true)
            diskWriteHistoryBuffer.removeAll(keepingCapacity: true)
            return m
        }

        // 2. 仅在 Popover 展开时执行的重度计算（Uptime, LoadAvg, 历史波形数组, TOP 进程）
        m.uptimeString = fetchUptime()
        let loads = fetchLoadAvg()
        m.loadAvg1m = loads.0
        m.loadAvg5m = loads.1
        m.loadAvg15m = loads.2

        // 维护历史波形
        appendHistory(&cpuHistoryBuffer, value: m.cpuUsage)
        if m.gpuAvailable { appendHistory(&gpuHistoryBuffer, value: m.gpuUsage) }
        else { gpuHistoryBuffer.removeAll(keepingCapacity: true) }
        appendHistory(&ramHistoryBuffer, value: Double(m.ramPercent))
        m.cpuHistory = cpuHistoryBuffer
        m.gpuHistory = gpuHistoryBuffer
        m.ramHistory = ramHistoryBuffer

        // 仅在对应 Tab 需要时才抓取 TOP 进程，确保极度省电
        if includeProcesses && activeTab == "overview" {
            let overviewProcesses = processes.sampleOverview(now: currentNow)
            m.cpuTopProcesses = overviewProcesses.cpu.items
            m.ramTopProcesses = overviewProcesses.memory.items
            m.topProcessesAvailable = overviewProcesses.cpu.available || overviewProcesses.memory.available
            m.topProcessesPending = overviewProcesses.cpu.pending
        } else if includeProcesses && ["cpu", "ram", "disk"].contains(activeTab) {
            let result = processes.sample(activeTab == "cpu" ? .cpu : activeTab == "ram" ? .memory : .disk, now: currentNow)
            m.topProcessesAvailable = result.available
            m.topProcessesPending = result.pending
            switch activeTab {
            case "cpu": m.cpuTopProcesses = result.items
            case "ram": m.ramTopProcesses = result.items
            default: m.diskTopProcesses = result.items
            }
        } else {
            processes.reset()
        }

        return m
    }

    private func appendHistory(_ buffer: inout [Double], value: Double) {
        if buffer.count >= 60 {
            buffer.removeFirst()
        }
        buffer.append(value)
    }

    // MARK: - CPU 深度分解采样

    private struct CPUDetail {
        var total: Double = 0.0
        var user: Double = 0.0
        var system: Double = 0.0
        var idle: Double = 0.0
        var eCore: Double = 0.0
        var pCore: Double = 0.0
        var coreLoads: [Double] = []
    }

    private func fetchCPULightweight() -> CPUDetail {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(hostPort, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return lastAggregateCPU }
        let ticks = [info.cpu_ticks.0, info.cpu_ticks.1, info.cpu_ticks.2, info.cpu_ticks.3]
        defer { previousAggregateTicks = ticks }
        guard let previous = previousAggregateTicks else { return lastAggregateCPU }
        let delta = zip(ticks, previous).map { UInt64($0.0 &- $0.1) }
        let total = delta.reduce(0, +)
        guard total > 0 else { return lastAggregateCPU }
        let scale = 100.0 / Double(total)
        let idle = Double(delta[Int(CPU_STATE_IDLE)]) * scale
        lastAggregateCPU = CPUDetail(total: 100 - idle, user: Double(delta[Int(CPU_STATE_USER)] + delta[Int(CPU_STATE_NICE)]) * scale, system: Double(delta[Int(CPU_STATE_SYSTEM)]) * scale, idle: idle)
        return lastAggregateCPU
    }

    private func fetchCPUDetailed() -> CPUDetail {
        var numCPUInfo: mach_msg_type_number_t = 0
        var cpuInfo: processor_info_array_t?
        let kerr = host_processor_info(hostPort, PROCESSOR_CPU_LOAD_INFO, &numCPUs, &cpuInfo, &numCPUInfo)
        guard kerr == KERN_SUCCESS, let cpuInfo = cpuInfo else { return CPUDetail() }

        var inUse: Int64 = 0
        var total: Int64 = 0
        var userTicks: Int64 = 0
        var sysTicks: Int64 = 0
        var idleTicks: Int64 = 0
        var perCoreLoads: [Double] = []

        if let prevCpuInfo = prevCpuInfo, numPrevCpuInfo == numCPUInfo {
            for i in 0..<Int(numCPUs) {
                let offset = Int(CPU_STATE_MAX) * i
                let u = Int64(UInt32(bitPattern: cpuInfo[offset + Int(CPU_STATE_USER)]) &- UInt32(bitPattern: prevCpuInfo[offset + Int(CPU_STATE_USER)]))
                let s = Int64(UInt32(bitPattern: cpuInfo[offset + Int(CPU_STATE_SYSTEM)]) &- UInt32(bitPattern: prevCpuInfo[offset + Int(CPU_STATE_SYSTEM)]))
                let n = Int64(UInt32(bitPattern: cpuInfo[offset + Int(CPU_STATE_NICE)]) &- UInt32(bitPattern: prevCpuInfo[offset + Int(CPU_STATE_NICE)]))
                let id = Int64(UInt32(bitPattern: cpuInfo[offset + Int(CPU_STATE_IDLE)]) &- UInt32(bitPattern: prevCpuInfo[offset + Int(CPU_STATE_IDLE)]))
                let coreInUse = u + s + n
                let coreTotal = coreInUse + id
                inUse += coreInUse
                total += coreTotal
                userTicks += u
                sysTicks += s
                idleTicks += id

                let corePct = coreTotal > 0 ? (Double(coreInUse) / Double(coreTotal)) * 100.0 : 0.0
                perCoreLoads.append(corePct)
            }
        }
        resetCPUDetails()
        self.prevCpuInfo = cpuInfo
        self.numPrevCpuInfo = numCPUInfo

        guard total > 0 else { return CPUDetail() }

        let totalUsage = (Double(inUse) / Double(total)) * 100.0
        let userUsage = (Double(userTicks) / Double(total)) * 100.0
        let sysUsage = (Double(sysTicks) / Double(total)) * 100.0
        let idleUsage = max(0.0, 100.0 - totalUsage)

        // 按实际 IOKit 核心 ID 分组，不假设能效核恰好排在最前。
        let eLoads = perCoreLoads.enumerated().filter { coreKinds.indices.contains($0.offset) && coreKinds[$0.offset] == .efficiency }.map(\.element)
        let pLoads = perCoreLoads.enumerated().filter { coreKinds.indices.contains($0.offset) && coreKinds[$0.offset] == .performance }.map(\.element)
        let ePct = eLoads.isEmpty ? 0 : eLoads.reduce(0, +) / Double(eLoads.count)
        let pPct = pLoads.isEmpty ? 0 : pLoads.reduce(0, +) / Double(pLoads.count)

        return CPUDetail(
            total: min(100.0, max(0.0, totalUsage)),
            user: min(100.0, max(0.0, userUsage)),
            system: min(100.0, max(0.0, sysUsage)),
            idle: min(100.0, max(0.0, idleUsage)),
            eCore: min(100.0, max(0.0, ePct)),
            pCore: min(100.0, max(0.0, pPct)),
            coreLoads: perCoreLoads
        )
    }

    private func resetCPUDetails() {
        if let previous = prevCpuInfo {
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: previous)),
                          vm_size_t(numPrevCpuInfo) * vm_size_t(MemoryLayout<integer_t>.size))
        }
        prevCpuInfo = nil; numPrevCpuInfo = 0
    }

    private func readCoreKinds(count: Int) -> [CPUCoreKind] {
        var kinds = [CPUCoreKind](repeating: .unknown, count: count)
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleARMPE"), &iterator) == KERN_SUCCESS else { return kinds }
        defer { IOObjectRelease(iterator) }
        var service = IOIteratorNext(iterator)
        while service != 0 {
            var children: io_iterator_t = 0
            if IORegistryEntryGetChildIterator(service, kIOServicePlane, &children) == KERN_SUCCESS {
                var child = IOIteratorNext(children)
                while child != 0 {
                    var name = [CChar](repeating: 0, count: 128)
                    if IORegistryEntryGetName(child, &name) == KERN_SUCCESS {
                        let string = String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                        if string.hasPrefix("cpu"), let id = Int(string.dropFirst(3)), kinds.indices.contains(id),
                           let data = IORegistryEntryCreateCFProperty(child, "cluster-type" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Data,
                           let type = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .controlCharacters) {
                            kinds[id] = type == "E" ? .efficiency : ["P", "M", "S"].contains(type) ? .performance : .unknown
                        }
                    }
                    IOObjectRelease(child)
                    child = IOIteratorNext(children)
                }
                IOObjectRelease(children)
            }
            IOObjectRelease(service)
            service = IOIteratorNext(iterator)
        }
        return kinds
    }

    // MARK: - GPU 采样：缓存设备句柄，折叠期间仅读取菜单栏所需的计数。

    private struct GPUDetail {
        var available = false
        var total = 0.0
        var render = 0.0
        var tiler = 0.0
        var renderAvailable = false
        var tilerAvailable = false
        var cores = 0
        var model: String?
    }

    private func fetchAppleSiliconGPU() -> GPUDetail {
        if gpuService == 0 {
            gpuService = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator"))
            guard gpuService != 0 else { return GPUDetail() }
            for key in ["gpu-core-count", "core-count"] {
                if let count = IORegistryEntryCreateCFProperty(gpuService, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber, count.intValue > 0 {
                    gpuCores = count.intValue; break
                }
            }
            let property = IORegistryEntryCreateCFProperty(gpuService, "model" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            if let name = property as? String { gpuModel = name }
            else if let data = property as? Data { gpuModel = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .controlCharacters) }
        }
        guard let statistics = IORegistryEntryCreateCFProperty(gpuService, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any] else {
            releaseGPUService()
            return GPUDetail()
        }
        let reading = GPUReading(statistics: statistics)
        return GPUDetail(available: reading.total != nil, total: reading.total ?? 0,
            render: reading.render ?? 0, tiler: reading.tiler ?? 0,
            renderAvailable: reading.render != nil, tilerAvailable: reading.tiler != nil,
            cores: gpuCores, model: gpuModel)
    }

    private func releaseGPUService() {
        if gpuService != 0 {
            IOObjectRelease(gpuService)
            gpuService = 0
        }
        gpuModel = nil
        gpuCores = 0
    }

    // MARK: - 内存详细采样 (App, Wired, Compressed, Free, Swap)

    private struct RAMDetailed {
        var usedGB: Double = 0.0
        var totalGB: Double = 0.0
        var percent: Int = 0
        var appGB: Double = 0.0
        var wiredGB: Double = 0.0
        var compressedGB: Double = 0.0
        var freeGB: Double = 0.0
        var swapUsedMB: Double = 0.0
        var swapTotalMB = 0.0
        var cacheGB = 0.0
        var pressure: String = "不可用"
        var pressureCode: Int32?
    }

    private func fetchRAMDetailed(includeSwap: Bool) -> RAMDetailed {
        var size = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        var vmStats = vm_statistics64()
        let totalBytes = Double(ProcessInfo.processInfo.physicalMemory)

        let kerr = withUnsafeMutablePointer(to: &vmStats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) {
                host_statistics64(hostPort, HOST_VM_INFO64, $0, &size)
            }
        }
        guard kerr == KERN_SUCCESS else { return RAMDetailed() }

        let pageSize = kernelPageSize
        let active = Double(vmStats.active_count) * pageSize
        let inactive = Double(vmStats.inactive_count) * pageSize
        let wired = Double(vmStats.wire_count) * pageSize
        let compressed = Double(vmStats.compressor_page_count) * pageSize
        let speculative = Double(vmStats.speculative_count) * pageSize
        let breakdown = MemoryBreakdown(total: totalBytes, active: active, inactive: inactive, speculative: speculative,
            wired: wired, compressed: compressed, purgeable: Double(vmStats.purgeable_count) * pageSize,
            external: Double(vmStats.external_page_count) * pageSize)
        let usedBytes = breakdown.used
        let percent = totalBytes > 0 ? Int((usedBytes / totalBytes) * 100) : 0

        // Swap 空间
        var swapUsage = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        var swapUsedMB = 0.0
        var swapTotalMB = 0.0
        if includeSwap && sysctlbyname("vm.swapusage", &swapUsage, &swapSize, nil, 0) == 0 {
            swapUsedMB = Double(swapUsage.xsu_used) / (1024.0 * 1024.0)
            swapTotalMB = Double(swapUsage.xsu_total) / (1024.0 * 1024.0)
        }

        // 内核只提供离散等级。失败 / 未知等级必须明确不可用，不能推算百分比。
        var rawPressure: Int32 = 0
        var pressureSize = MemoryLayout<Int32>.size
        let pressureOK = sysctlbyname("kern.memorystatus_vm_pressure_level", &rawPressure, &pressureSize, nil, 0) == 0
        let pressureCode: Int32? = pressureOK && [1, 2, 4].contains(rawPressure) ? rawPressure : nil
        let pressureString = pressureCode == 1 ? "正常" : pressureCode == 2 ? "警告" : pressureCode == 4 ? "严重" : "不可用"

        return RAMDetailed(
            usedGB: usedBytes / 1_073_741_824.0,
            totalGB: totalBytes / 1_073_741_824.0,
            percent: min(100, max(0, percent)),
            appGB: breakdown.app / 1_073_741_824.0,
            wiredGB: breakdown.wired / 1_073_741_824.0,
            compressedGB: breakdown.compressed / 1_073_741_824.0,
            freeGB: breakdown.available / 1_073_741_824.0,
            swapUsedMB: swapUsedMB,
            swapTotalMB: swapTotalMB,
            cacheGB: breakdown.cache / 1_073_741_824.0,
            pressure: pressureString,
            pressureCode: pressureCode
        )
    }

    // MARK: - 磁盘容量采样

    private func volumeDisplayName(at path: String, cached: DiskVolume?) -> String {
        if let cached, !cached.name.isEmpty {
            return cached.name
        }
        let url = URL(fileURLWithPath: path)
        if let name = try? url.resourceValues(forKeys: [.volumeLocalizedNameKey]).volumeLocalizedName,
           !name.isEmpty {
            return name
        }
        return path == "/" ? "启动磁盘" : FileManager.default.displayName(atPath: path)
    }

    private func fetchDisk() -> (usedGB: Double, totalGB: Double, percent: Int, freeGB: Double, path: String, volumeName: String) {
        let now = nowProvider()
        let preferredCached = disks.cachedVolume(for: preferredDiskPath)
        let targetAvailable = preferredCached != nil || FileManager.default.fileExists(atPath: preferredDiskPath)
        if let cachedCapacity,
           now - capacityTimestamp < 30,
           cachedCapacity.path == (targetAvailable ? preferredDiskPath : "/") {
            return cachedCapacity
        }
        if let volume = preferredCached, volume.totalGB > 0 {
            let usedGB = max(0, volume.totalGB - volume.freeGB)
            let percent = min(100, max(0, Int((usedGB / volume.totalGB) * 100)))
            let result = (usedGB, volume.totalGB, percent, volume.freeGB, volume.path, volume.name)
            lastEffectiveDiskPath = volume.path
            cachedCapacity = result; capacityTimestamp = now
            return result
        }
        var effectivePath = preferredDiskPath
        var stat = statfs()
        if effectivePath.withCString({ statfs($0, &stat) }) != 0 {
            effectivePath = "/"
            guard statfs("/", &stat) == 0 else { return (0, 0, 0, 0, "/", volumeDisplayName(at: "/", cached: nil)) }
        }
        let totalBytes = Double(stat.f_blocks) * Double(stat.f_bsize)
        let freeBytes = Double(stat.f_bavail) * Double(stat.f_bsize)
        let usedBytes = max(0, totalBytes - freeBytes)
        let percent = totalBytes > 0 ? Int((usedBytes / totalBytes) * 100) : 0
        let name = volumeDisplayName(at: effectivePath, cached: effectivePath == preferredDiskPath ? preferredCached : nil)

        let result = (
            usedBytes / 1_073_741_824.0,
            totalBytes / 1_073_741_824.0,
            min(100, max(0, percent)),
            freeBytes / 1_073_741_824.0,
            effectivePath,
            name
        )
        lastEffectiveDiskPath = effectivePath
        cachedCapacity = result
        // 如果外置分卷暂时未挂载而临时回退到 "/", 不长时间缓存以便下次挂载立即恢复。
        capacityTimestamp = (effectivePath == preferredDiskPath) ? now : -Double.infinity
        return result
    }

    private func readAggregateCPUTicks() -> [UInt32]? {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(hostPort, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return [info.cpu_ticks.0, info.cpu_ticks.1, info.cpu_ticks.2, info.cpu_ticks.3]
    }

    /// 专用于 AppIntents / Spotlight 的无副作用瞬时快照：
    /// - 完整采集 CPU、GPU、内存、磁盘、网络、温度与电池（折叠态或冷启动也可得真实读数）；
    /// - 不复用或改写主监控器差分基线；
    /// - 返回前立即关闭所有临时 IOKit 句柄（确保 `.iconOnly` 模式零常驻连接）。
    public func sampleIntentSnapshot() -> SystemMetrics {
        let intentNet = NetworkMonitor(defaults: defaults, now: nowProvider)
        _ = intentNet.sample(detailed: false)
        let ticksBefore = readAggregateCPUTicks()

        var m = SystemMetrics()
        sampleLock.lock()
        applyPendingSelections()
        m.cpuModelName = chipName
        m.gpuModelName = gpuModel ?? chipName
        m.cpuLogicalCoreCount = Int(numCPUs)
        m.cpuECoreCount = eCoreCount
        m.cpuPCoreCount = pCoreCount
        m.cpuCoreKinds = coreKinds

        let ramData = fetchRAMDetailed(includeSwap: true)
        m.ramPercent = ramData.percent
        m.ramUsedGB = ramData.usedGB
        m.ramTotalGB = ramData.totalGB
        m.ramAppGB = ramData.appGB
        m.ramWiredGB = ramData.wiredGB
        m.ramCompressedGB = ramData.compressedGB
        m.ramFreeGB = ramData.freeGB
        m.ramSwapUsedMB = ramData.swapUsedMB
        m.ramSwapTotalMB = ramData.swapTotalMB
        m.ramCacheGB = ramData.cacheGB
        m.ramPressureLevel = ramData.pressure
        m.ramPressureCode = ramData.pressureCode

        let disk = fetchDisk()
        m.diskUsedGB = disk.usedGB
        m.diskTotalGB = disk.totalGB
        m.diskPercent = disk.percent
        m.diskFreeGB = disk.freeGB
        m.diskSelectedPath = disk.path
        m.diskVolumeName = disk.volumeName
        let chip = chipName
        sampleLock.unlock()

        // 读取临时 GPU 利用率后立即释放句柄
        let tempGPU = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator"))
        if tempGPU != 0 {
            defer { IOObjectRelease(tempGPU) }
            if let statistics = IORegistryEntryCreateCFProperty(tempGPU, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any] {
                let reading = GPUReading(statistics: statistics)
                m.gpuAvailable = reading.total != nil
                m.gpuUsage = reading.total ?? 0
                m.gpuRenderUsage = reading.render ?? 0
                m.gpuTilerUsage = reading.tiler ?? 0
                m.gpuRenderAvailable = reading.render != nil
                m.gpuTilerAvailable = reading.tiler != nil
            }
        }

        // 临时传感器作用域内采集温度与电池后立即释放 AppleSMC 连接
        do {
            let tempSensor = TemperatureSensor(chip: chip)
            let cpuTemp = tempSensor.sampleCPU()
            let gpuTemp = tempSensor.sampleGPU()
            m.cpuTemperature = cpuTemp.average
            m.cpuMaxTemperature = cpuTemp.maximum
            m.gpuTemperature = gpuTemp
            let thermal = HardwareMath.thermalStateDescription(ProcessInfo.processInfo.thermalState)
            m.thermalStateLevel = thermal.label
            m.thermalStateCode = thermal.code
            let localBattery = BatteryMonitor()
            m.battery = localBattery.sample(fallbackTemperature: { tempSensor.sampleBattery() })
            m.adapterWatts = m.battery.adapterWatts
            m.batteryPowerWatts = m.battery.batteryPowerWatts
        }

        // 短采样窗口计算冷启动真实 CPU 与网速差分
        Thread.sleep(forTimeInterval: 0.12)
        if let ticksBefore, let ticksAfter = readAggregateCPUTicks() {
            let delta = zip(ticksAfter, ticksBefore).map { UInt64($0.0 &- $0.1) }
            let total = delta.reduce(0, +)
            if total > 0 {
                let scale = 100.0 / Double(total)
                let idle = Double(delta[Int(CPU_STATE_IDLE)]) * scale
                m.cpuUsage = max(0, min(100, 100.0 - idle))
                m.cpuUserUsage = max(0, min(100, Double(delta[Int(CPU_STATE_USER)] + delta[Int(CPU_STATE_NICE)]) * scale))
                m.cpuSystemUsage = max(0, min(100, Double(delta[Int(CPU_STATE_SYSTEM)]) * scale))
                m.cpuIdleUsage = max(0, min(100, idle))
            }
        }
        let network = intentNet.sample(detailed: false)
        m.network = network
        m.netDownloadBytesSec = network.downloadRate
        m.netUploadBytesSec = network.uploadRate

        return m
    }

    // MARK: - Uptime & Load Average

    static func formatUptime(seconds uptimeSec: TimeInterval) -> String {
        let clamped = max(0, Int(uptimeSec))
        let days = clamped / 86400
        let hours = (clamped % 86400) / 3600
        let minutes = (clamped % 3600) / 60
        if days > 0 {
            return L10n.format("uptime.days_hours_format", days, hours)
        } else {
            return L10n.format("uptime.hours_minutes_format", hours, minutes)
        }
    }

    private func fetchUptime() -> String {
        var boottime = timeval()
        var size = MemoryLayout<timeval>.size
        var mib = [CTL_KERN, KERN_BOOTTIME]
        let uptimeSec: TimeInterval
        if sysctl(&mib, 2, &boottime, &size, nil, 0) == 0 && boottime.tv_sec > 0 {
            var now = timeval()
            gettimeofday(&now, nil)
            uptimeSec = max(0, Double(now.tv_sec - boottime.tv_sec))
        } else {
            uptimeSec = ProcessInfo.processInfo.systemUptime
        }
        return Self.formatUptime(seconds: uptimeSec)
    }

    private func fetchLoadAvg() -> (Double, Double, Double) {
        var loads: [Double] = [0, 0, 0]
        getloadavg(&loads, 3)
        return (loads[0], loads[1], loads[2])
    }

    func selectNetwork(interface: String) {
        defaults.set(interface, forKey: "networkInterface")
        selectionLock.lock()
        pendingNetworkInterface = interface
        selectionLock.unlock()
        if sampleLock.try() {
            defer { sampleLock.unlock() }
            applyPendingSelections()
        }
    }
}
