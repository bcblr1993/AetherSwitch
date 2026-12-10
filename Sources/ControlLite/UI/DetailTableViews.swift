import AppKit

/// 为 Core 层 `AccessoryBatteryCategory` 提供 UI 图标与中英双语标签（单一事实来源，零重复类型）。
public extension AccessoryBatteryCategory {
    var symbolName: String {
        switch self {
        case .mouse: return "computermouse.fill"
        case .trackpad: return "rectangle.and.hand.point.up.left.filled"
        case .keyboard: return "keyboard.fill"
        case .headphones: return "headphones"
        case .other: return "battery.75percent"
        }
    }

    var localizedLabel: String {
        switch self {
        case .mouse: return L10n.string("accessory.category.mouse")
        case .trackpad: return L10n.string("accessory.category.trackpad")
        case .keyboard: return L10n.string("accessory.category.keyboard")
        case .headphones: return L10n.string("accessory.category.headphones")
        case .other: return L10n.string("accessory.category.other")
        }
    }
}

/// 详情页键值表，内置展示快照差分防重绘（例如 30 秒才更新的电池页不会每秒重建位图）。
final class DetailRowsView: DashboardCardView {
    override var cardCornerRadius: CGFloat { Palette.Radius.md }
    private static let padX: CGFloat = 11
    private static let rowPitch: CGFloat = 22
    private var cachedEntries: [(String, String)] = []
    private var cachedAccessories: [AccessoryBattery] = []
    private var cachedLanguage: String = L10n.currentLanguage
    var kind: String { didSet { refreshEntriesIfNeeded() } }
    var metrics: SystemMetrics { didSet { refreshEntriesIfNeeded() } }
    var entriesForTesting: [(String, String)] { cachedEntries }

    init(kind: String, metrics: SystemMetrics) {
        self.kind = kind
        self.metrics = metrics
        super.init(frame: .zero)
        refreshEntriesIfNeeded(isInitial: true)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var activeAccessories: [AccessoryBattery] {
        kind == "battery" ? cachedAccessories : []
    }

    var rowCount: Int { cachedEntries.count }
    var idealHeight: CGFloat {
        let base = 34 + CGFloat(rowCount) * Self.rowPitch
        let accessories = activeAccessories
        guard !accessories.isEmpty else { return base }
        return base + 30 + CGFloat(accessories.count) * Self.rowPitch
    }

    static func formatAccessoryBatteryValue(percent: Int, isCharging: Bool) -> String {
        let clamped = max(0, min(100, percent))
        if isCharging {
            return L10n.format("accessory.battery.charging_format", clamped)
        }
        return "\(clamped)%"
    }

    private func refreshEntriesIfNeeded(isInitial: Bool = false) {
        let next = computeEntries()
        let nextAccessories = kind == "battery" ? metrics.accessoryBatteries : []
        let lang = L10n.currentLanguage
        guard isInitial
            || lang != cachedLanguage
            || nextAccessories != cachedAccessories
            || !next.elementsEqual(cachedEntries, by: { $0.0 == $1.0 && $0.1 == $1.1 })
        else { return }
        cachedLanguage = lang
        cachedEntries = next
        cachedAccessories = nextAccessories
        setAccessibilityElement(true)
        var summary = next.map { "\($0.0) \($0.1)" }.joined(separator: ", ")
        if !nextAccessories.isEmpty {
            let accessorySummary = nextAccessories.map { item in
                let displayName = item.name.isEmpty ? item.category.localizedLabel : item.name
                let value = Self.formatAccessoryBatteryValue(percent: item.percent, isCharging: item.isCharging)
                return "\(displayName) (\(item.category.localizedLabel)) \(value)"
            }.joined(separator: ", ")
            summary += ", \(L10n.string("detail.accessory_batteries")): \(accessorySummary)"
        }
        setAccessibilityLabel(summary)
        if !isInitial {
            needsDisplay = true
        }
    }

    private func computeEntries() -> [(String, String)] {
        switch kind {
        case "cpu":
            var entries = cpuEntries()
            if !metrics.fanRPMs.isEmpty {
                let rpmValue = metrics.fanRPMs.map(String.init).joined(separator: "/") + " RPM"
                let thermalTitle = L10n.string("detail.thermal_state")
                let insertIndex = entries.firstIndex { $0.0 == thermalTitle }.map { $0 + 1 } ?? entries.endIndex
                entries.insert((L10n.string("detail.fan_speed"), rpmValue), at: insertIndex)
            }
            var powerRows: [(String, String)] = []
            if let cpuWatts = metrics.cpuPowerWatts {
                powerRows.append((L10n.string("detail.cpu_power"), String(format: "%.1f W", cpuWatts)))
            }
            if let socWatts = metrics.socPowerWatts {
                powerRows.append((L10n.string("detail.soc_power"), String(format: "%.1f W", socWatts)))
            }
            if !powerRows.isEmpty {
                let uptimeTitle = L10n.string("detail.uptime")
                let insertIndex = entries.firstIndex { $0.0 == uptimeTitle } ?? entries.endIndex
                entries.insert(contentsOf: powerRows, at: insertIndex)
            }
            return entries
        default:
            return nonCPUEntries()
        }
    }

    private func cpuEntries() -> [(String, String)] {
        let unavailable = L10n.string("card.unavailable")
        let samplingOrUnavailable = L10n.string("detail.sampling_or_unavailable")
        let sampling = L10n.string("detail.sampling_ellipsis")
        return [
            (L10n.string("detail.model"), metrics.cpuModelName),
            (L10n.string("detail.logical_cores"), "\(metrics.cpuLogicalCoreCount)"),
            (L10n.string("detail.system"), String(format: "%.1f%%", metrics.cpuSystemUsage)),
            (L10n.string("detail.user"), String(format: "%.1f%%", metrics.cpuUserUsage)),
            (L10n.string("detail.idle"), String(format: "%.1f%%", metrics.cpuIdleUsage)),
            (
                L10n.string("detail.e_cores"),
                metrics.cpuCoreKinds.contains(.efficiency)
                    ? (metrics.cpuCoreLoads.isEmpty ? sampling : L10n.format("detail.cores_usage_format", metrics.cpuECoreCount, metrics.cpuECoreUsage))
                    : unavailable
            ),
            (
                L10n.string("detail.p_cores"),
                metrics.cpuCoreKinds.contains(.performance)
                    ? (metrics.cpuCoreLoads.isEmpty ? sampling : L10n.format("detail.cores_usage_format", metrics.cpuPCoreCount, metrics.cpuPCoreUsage))
                    : unavailable
            ),
            (L10n.string("detail.load_avg"), String(format: "%.2f / %.2f / %.2f", metrics.loadAvg1m, metrics.loadAvg5m, metrics.loadAvg15m)),
            (
                L10n.string("detail.temperature"),
                metrics.cpuTemperature.map { avg in
                    if let maxTemp = metrics.cpuMaxTemperature, abs(maxTemp - avg) >= 0.5 {
                        return L10n.format("detail.temp_peak_format", avg, maxTemp)
                    }
                    return String(format: "%.1f °C", avg)
                } ?? unavailable
            ),
            (L10n.string("detail.thermal_state"), L10n.localizeCoreStatus(metrics.thermalStateLevel)),
            (L10n.string("detail.e_freq"), metrics.cpuEFrequencyMHz.map { String(format: "%.2f GHz", $0 / 1000) } ?? samplingOrUnavailable),
            (L10n.string("detail.p_freq"), metrics.cpuPFrequencyMHz.map { String(format: "%.2f GHz", $0 / 1000) } ?? samplingOrUnavailable),
            (L10n.string("detail.uptime"), metrics.uptimeString.isEmpty ? samplingOrUnavailable : L10n.localizeUptime(metrics.uptimeString))
        ]
    }

    private func nonCPUEntries() -> [(String, String)] {
        let unavailable = L10n.string("card.unavailable")
        let samplingOrUnavailable = L10n.string("detail.sampling_or_unavailable")
        let sampling = L10n.string("detail.sampling_ellipsis")
        switch kind {
        case "gpu":
            var entries: [(String, String)] = [
                (L10n.string("detail.model"), metrics.gpuModelName),
                (L10n.string("detail.core_count"), metrics.gpuCoreCount > 0 ? "\(metrics.gpuCoreCount)" : unavailable),
                (L10n.string("detail.gpu_device"), metrics.gpuAvailable ? String(format: "%.0f%%", metrics.gpuUsage) : unavailable),
                (L10n.string("detail.gpu_render"), metrics.gpuRenderAvailable ? String(format: "%.0f%%", metrics.gpuRenderUsage) : unavailable),
                (L10n.string("detail.gpu_tiler"), metrics.gpuTilerAvailable ? String(format: "%.0f%%", metrics.gpuTilerUsage) : unavailable),
                (L10n.string("detail.gpu_temp"), metrics.gpuTemperature.map { String(format: "%.1f °C", $0) } ?? unavailable),
                (L10n.string("detail.screen_fps"), metrics.screenFPS.map { String(format: "%.0f FPS", $0) } ?? samplingOrUnavailable),
                (L10n.string("detail.ane_power"), metrics.aneWatts.map { String(format: "%.3f W", $0) } ?? samplingOrUnavailable)
            ]
            if let gpuWatts = metrics.gpuPowerWatts {
                entries.append((L10n.string("detail.gpu_power"), String(format: "%.1f W", gpuWatts)))
            }
            if let socWatts = metrics.socPowerWatts {
                entries.append((L10n.string("detail.soc_power"), String(format: "%.1f W", socWatts)))
            }
            return entries
        case "ram":
            return [
                (L10n.string("detail.ram_used_total"), String(format: "%.2f / %.0f GB", metrics.ramUsedGB, metrics.ramTotalGB)),
                (L10n.string("detail.ram_app"), String(format: "%.2f GB", metrics.ramAppGB)),
                (L10n.string("detail.ram_wired"), String(format: "%.2f GB", metrics.ramWiredGB)),
                (L10n.string("detail.ram_compressed"), String(format: "%.2f GB", metrics.ramCompressedGB)),
                (L10n.string("detail.ram_cache"), String(format: "%.2f GB", metrics.ramCacheGB)),
                (L10n.string("detail.ram_free"), String(format: "%.2f GB", metrics.ramFreeGB)),
                (L10n.string("detail.ram_swap"), String(format: "%.1f / %.1f GB", metrics.ramSwapUsedMB / 1024, metrics.ramSwapTotalMB / 1024))
            ]
        case "disk":
            let localizedFS = metrics.diskFileSystem.trimmingCharacters(in: .whitespacesAndNewlines)
            return [
                (L10n.string("detail.disk_volume"), L10n.localizeCoreStatus(metrics.diskVolumeName)),
                (L10n.string("detail.model"), metrics.diskModel.isEmpty ? unavailable : metrics.diskModel),
                (L10n.string("detail.disk_fs"), localizedFS.isEmpty ? unavailable : L10n.localizeCoreStatus(localizedFS)),
                (L10n.string("detail.disk_used"), String(format: "%.1f GB · %d%%", metrics.diskUsedGB, metrics.diskPercent)),
                (L10n.string("detail.disk_total"), String(format: "%.1f GB", metrics.diskTotalGB)),
                (L10n.string("detail.disk_free"), String(format: "%.1f GB", metrics.diskFreeGB)),
                (L10n.string("detail.disk_read"), metrics.diskIOAvailable ? formatPanelRate(metrics.diskReadBytesSec) : (metrics.diskIOPending ? sampling : unavailable)),
                (L10n.string("detail.disk_write"), metrics.diskIOAvailable ? formatPanelRate(metrics.diskWriteBytesSec) : (metrics.diskIOPending ? sampling : unavailable)),
                (
                    L10n.string("detail.disk_smart"),
                    metrics.diskHealth.map {
                        $0.warning == 0 ? L10n.string("detail.disk_smart_ok") : L10n.format("detail.disk_smart_warn_format", String($0.warning, radix: 16))
                    } ?? unavailable
                ),
                (L10n.string("detail.disk_temp"), metrics.diskHealth?.temperature.map { String(format: "%.1f °C", $0) } ?? unavailable),
                (L10n.string("detail.disk_life_spare"), metrics.diskHealth.map { "\($0.remainingLife)% / \($0.spare)%" } ?? unavailable),
                (L10n.string("detail.disk_power_on"), metrics.diskHealth.map { L10n.format("detail.hours_format", $0.powerOnHours) } ?? unavailable)
            ]
        case "battery":
            var entries: [(String, String)] = [
                (L10n.string("detail.battery_status"), L10n.localizeCoreStatus(metrics.battery.summary)),
                (L10n.string("detail.battery_temp"), metrics.battery.temperature.map { String(format: "%.1f °C", $0) } ?? unavailable),
                (L10n.string("detail.battery_remaining"), metrics.battery.remainingMinutes.map { L10n.format("detail.minutes_format", $0) } ?? unavailable),
                (L10n.string("detail.battery_health"), metrics.battery.healthPercentage.map { "\($0)%" } ?? unavailable),
                (L10n.string("detail.battery_cycles"), metrics.battery.cycleCount.map(String.init) ?? unavailable)
            ]
            if let adapterWatts = metrics.adapterWatts {
                entries.append((L10n.string("detail.charging_power"), "\(adapterWatts) W"))
            }
            if let batteryWatts = metrics.batteryPowerWatts {
                let formatted: String
                if batteryWatts > 0.05 {
                    formatted = String(format: "+%.1f W", batteryWatts)
                } else if batteryWatts < -0.05 {
                    formatted = String(format: "-%.1f W", abs(batteryWatts))
                } else {
                    formatted = "0.0 W"
                }
                entries.append((L10n.string("detail.battery_power"), formatted))
            }
            return entries
        default:
            return [
                (L10n.string("detail.net_interface"), L10n.localizeCoreStatus(metrics.network.interface)),
                (L10n.string("detail.net_ip"), L10n.localizeCoreStatus(metrics.network.address)),
                (L10n.string("detail.net_wifi"), metrics.network.wifiName ?? unavailable),
                (L10n.string("detail.net_tx_rate"), metrics.network.wifiTransmitMbps.map { String(format: "%.0f Mbps", $0) } ?? unavailable),
                (L10n.string("detail.net_rssi"), metrics.network.wifiRSSI.map { "\($0) dBm" } ?? unavailable),
                (L10n.string("detail.net_down"), metrics.network.available ? (metrics.network.pending ? sampling : metrics.menuBarDownloadFormatted) : unavailable),
                (L10n.string("detail.net_up"), metrics.network.available ? (metrics.network.pending ? sampling : metrics.menuBarUploadFormatted) : unavailable),
                (L10n.string("detail.net_down_total"), ByteCountFormatter.string(fromByteCount: Int64(clamping: metrics.network.downloaded), countStyle: .binary)),
                (L10n.string("detail.net_up_total"), ByteCountFormatter.string(fromByteCount: Int64(clamping: metrics.network.uploaded), countStyle: .binary))
            ]
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        autoreleasepool {
            super.draw(dirtyRect)
            let padX = Self.padX
            let contentWidth = max(40, bounds.width - padX * 2)
            tableHeader(L10n.string("detail.section_title"), dividerY: 26.5, originY: 8, inset: padX)
            for (index, entry) in cachedEntries.enumerated() {
                let y = 32 + CGFloat(index) * Self.rowPitch
                if index > 0 {
                    hairlineDivider(atY: y - 3.5, inset: padX)
                }
                let rawValueWidth = ceil((entry.1 as NSString).size(withAttributes: [.font: Palette.valueSmall]).width)
                let minKeyWidth: CGFloat = min(110, contentWidth * 0.44)
                let maxValueWidth = max(60, contentWidth - minKeyWidth - 8)
                let valueWidth = min(maxValueWidth, max(72, rawValueWidth + 2))
                let keyWidth = max(48, contentWidth - valueWidth - 8)
                text(entry.0, in: NSRect(x: padX, y: y, width: keyWidth, height: 17), font: Palette.body, color: .secondaryLabelColor, minimumFontSize: 9.5)
                text(entry.1, in: NSRect(x: bounds.width - padX - valueWidth, y: y, width: valueWidth, height: 17), font: Palette.valueSmall, alignment: .right, minimumFontSize: 9.5)
            }
            let accessories = activeAccessories
            guard !accessories.isEmpty else { return }
            drawAccessoryBatteries(accessories, startY: 32 + CGFloat(cachedEntries.count) * Self.rowPitch + 6)
        }
    }

    private func drawAccessoryBatteries(_ accessories: [AccessoryBattery], startY: CGFloat) {
        let padX = Self.padX
        let contentWidth = max(40, bounds.width - padX * 2)
        text(
            L10n.string("detail.accessory_batteries"),
            in: NSRect(x: padX, y: startY, width: contentWidth, height: 15),
            font: Palette.captionStrong,
            color: .secondaryLabelColor
        )
        hairlineDivider(atY: startY + 19.5, inset: padX)

        for (index, item) in accessories.enumerated() {
            let y = startY + 25 + CGFloat(index) * Self.rowPitch
            if index > 0 {
                hairlineDivider(atY: y - 3.5, inset: padX)
            }
            let iconTint: NSColor = item.isCharging
                ? Palette.levelLow
                : item.percent <= 20
                    ? Palette.levelCritical
                    : item.percent <= 40
                        ? Palette.levelModerate
                        : .secondaryLabelColor
            symbol(item.category.symbolName, in: NSRect(x: padX, y: y + 1, width: 14, height: 14), size: 10.5, weight: .medium, tint: iconTint)
            let displayName = item.name.isEmpty ? item.category.localizedLabel : item.name
            let valueText = Self.formatAccessoryBatteryValue(percent: item.percent, isCharging: item.isCharging)
            let valueWidth = min(max(44, ceil((valueText as NSString).size(withAttributes: [.font: Palette.valueSmall]).width) + 2), contentWidth * 0.52)
            let nameWidth = max(48, contentWidth - 20 - valueWidth - 6)
            text(displayName, in: NSRect(x: padX + 18, y: y, width: nameWidth, height: 17), font: Palette.body, color: .secondaryLabelColor, minimumFontSize: 9.5)
            let valueColor: NSColor = item.isCharging
                ? Palette.levelLow
                : item.percent <= 20
                    ? Palette.levelCritical
                    : .labelColor
            text(valueText, in: NSRect(x: bounds.width - padX - valueWidth, y: y, width: valueWidth, height: 17), font: Palette.valueSmall, color: valueColor, alignment: .right, minimumFontSize: 9.5)
        }
    }
}

/// 详情页主要进程列表，带展示快照差分防重绘。
final class ProcessRowsView: DashboardCardView {
    override var cardCornerRadius: CGFloat { Palette.Radius.md }
    private static let padX: CGFloat = 11
    private static let rowPitch: CGFloat = 20

    private struct RowKey: Equatable {
        let name: String
        let primary: String
        let secondary: String?
    }

    private struct RenderKey: Equatable {
        let kind: String
        let language: String
        let rows: [RowKey]
        let pending: Bool
        let available: Bool
    }

    private var lastRenderKey: RenderKey?
    var kind: String { didSet { refresh() } }
    var metrics: SystemMetrics { didSet { refresh() } }
    var idealHeight: CGFloat { kind == "disk" ? 154 : 136 }

    private var items: [ProcessUsageItem] {
        kind == "cpu" ? metrics.cpuTopProcesses : kind == "ram" ? metrics.ramTopProcesses : metrics.diskTopProcesses
    }

    init(kind: String, metrics: SystemMetrics) {
        self.kind = kind
        self.metrics = metrics
        super.init(frame: .zero)
        refresh(isInitial: true)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func refresh(isInitial: Bool = false) {
        let currentItems = items
        let key = RenderKey(
            kind: kind,
            language: L10n.currentLanguage,
            rows: currentItems.map { RowKey(name: $0.name, primary: $0.valueString, secondary: $0.secondaryValueString) },
            pending: metrics.topProcessesPending,
            available: metrics.topProcessesAvailable
        )
        guard isInitial || key != lastRenderKey else { return }
        lastRenderKey = key
        setAccessibilityElement(true)
        let prefix = L10n.string("processes.section_title")
        setAccessibilityLabel(prefix + " " + currentItems.map { "\($0.name) \($0.valueString) \($0.secondaryValueString ?? "")" }.joined(separator: ", "))
        if !isInitial {
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        autoreleasepool {
            super.draw(dirtyRect)
            let padX = Self.padX
            let columnTitle = kind == "ram"
                ? L10n.string("processes.col_ram")
                : kind == "cpu" ? L10n.string("processes.col_cpu") : L10n.string("processes.col_disk")
            tableHeader(L10n.string("processes.section_title"), trailing: columnTitle, dividerY: 26.5, originY: 8, inset: padX)
            let start: CGFloat = kind == "disk" ? 50 : 32
            let rightColW: CGFloat = 68
            let midColW: CGFloat = 64
            let writeX = bounds.width - padX - rightColW
            let readX = writeX - midColW - 6
            if kind == "disk" {
                text(L10n.string("processes.col_read_s"), in: NSRect(x: readX, y: 31, width: midColW, height: 15), font: Palette.caption, color: Palette.accent, alignment: .right)
                text(L10n.string("processes.col_write_s"), in: NSRect(x: writeX, y: 31, width: rightColW, height: 15), font: Palette.caption, color: Palette.secondarySeries, alignment: .right)
            }
            if items.isEmpty {
                let message = metrics.topProcessesPending
                    ? L10n.string("processes.sampling")
                    : metrics.topProcessesAvailable ? L10n.string("processes.none_active") : L10n.string("processes.unavailable")
                text(message, in: NSRect(x: padX, y: start, width: max(40, bounds.width - padX * 2), height: 17), font: Palette.caption, color: .tertiaryLabelColor)
            }
            for (index, item) in items.prefix(5).enumerated() {
                let y = start + CGFloat(index) * Self.rowPitch
                if index > 0 {
                    hairlineDivider(atY: y - 2.5, inset: padX)
                }
                text("\(index + 1).", in: NSRect(x: padX, y: y + 1, width: 15, height: 16), font: Palette.caption, color: .secondaryLabelColor)
                let nameW = kind == "disk"
                    ? max(40, readX - (padX + 16) - 6)
                    : max(40, bounds.width - padX * 2 - 16 - 78)
                text(item.name, in: NSRect(x: padX + 16, y: y, width: nameW, height: 17), font: Palette.body)
                if kind == "disk" {
                    text(item.valueString, in: NSRect(x: readX, y: y, width: midColW, height: 17), font: Palette.valueSmall, color: Palette.accent, alignment: .right)
                    text(item.secondaryValueString ?? "—", in: NSRect(x: writeX, y: y, width: rightColW, height: 17), font: Palette.valueSmall, color: Palette.secondarySeries, alignment: .right)
                } else {
                    text(item.valueString, in: NSRect(x: bounds.width - padX - 76, y: y, width: 76, height: 17), font: Palette.valueSmall, alignment: .right)
                }
            }
        }
    }
}
