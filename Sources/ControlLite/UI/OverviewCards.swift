import AppKit

/// 总览页 2x2 核心硬件指标卡（CPU / GPU / 内存 / 磁盘）。
final class DashboardMetricView: DashboardCardView {
    private static let titleKeys = ["card.cpu", "card.gpu", "card.ram", "card.disk"]
    private static let symbols = ["cpu", "square.3.layers.3d", "memorychip", "internaldrive"]

    private struct RenderKey: Equatable {
        let quantizedPercent: Int
        let unavailable: Bool
        let detail: String
        let language: String
    }

    override var hoverable: Bool { onSelect != nil }
    override var cardCornerRadius: CGFloat { Palette.Radius.md }

    let kind: Int
    private var lastRenderKey: RenderKey?
    var metrics: SystemMetrics {
        didSet {
            let key = makeRenderKey()
            guard key != lastRenderKey else { return }
            lastRenderKey = key
            needsDisplay = true
        }
    }
    var onSelect: (() -> Void)?

    init(kind: Int, metrics: SystemMetrics, onSelect: (() -> Void)? = nil) {
        self.kind = kind
        self.metrics = metrics
        self.onSelect = onSelect
        super.init(frame: .zero)
        self.lastRenderKey = makeRenderKey()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func makeRenderKey() -> RenderKey {
        let r = reading
        let quantized = r.percent.isFinite ? Int((min(100, max(0, r.percent)) * 10).rounded()) : -1
        return RenderKey(quantizedPercent: quantized, unavailable: r.unavailable, detail: r.detail, language: L10n.currentLanguage)
    }

    override var acceptsFirstResponder: Bool { onSelect != nil }

    override func resetCursorRects() {
        super.resetCursorRects()
        if onSelect != nil { addCursorRect(bounds, cursor: .pointingHand) }
    }

    override func mouseDown(with event: NSEvent) {
        if let onSelect { onSelect() } else { super.mouseDown(with: event) }
    }

    override func keyDown(with event: NSEvent) {
        if isActivationKey(event), let onSelect {
            onSelect()
        } else {
            super.keyDown(with: event)
        }
    }

    /// 绘制用紧凑明细（确保 253pt 经典滚动条网格不截断）；VoiceOver 完整描述见 `accessibilityDetail`。
    private var reading: (percent: Double, unavailable: Bool, detail: String, accessibilityDetail: String) {
        let unavailable = kind == 1 && !metrics.gpuAvailable
        let percent = [metrics.cpuUsage, metrics.gpuUsage, Double(metrics.ramPercent), Double(metrics.diskPercent)][kind]
        let detail: String
        let a11yDetail: String
        switch kind {
        case 0:
            if let temp = metrics.cpuTemperature {
                detail = L10n.format("card.cpu_detail_temp_format", temp, metrics.cpuUserUsage, metrics.cpuSystemUsage)
                a11yDetail = L10n.format("card.cpu_detail_a11y_temp_format", temp, metrics.cpuUserUsage, metrics.cpuSystemUsage)
            } else {
                detail = L10n.format("card.cpu_detail_format", metrics.cpuUserUsage, metrics.cpuSystemUsage)
                a11yDetail = L10n.format("card.cpu_detail_a11y_format", metrics.cpuUserUsage, metrics.cpuSystemUsage)
            }
        case 1:
            let base = unavailable
                ? L10n.string("card.no_reading")
                : (metrics.gpuCoreCount > 0 ? L10n.format("card.gpu_cores_format", metrics.gpuCoreCount) : metrics.gpuModelName)
            if !unavailable, let temp = metrics.gpuTemperature {
                detail = String(format: "%@ · %.0f°C", base, temp)
            } else {
                detail = base
            }
            a11yDetail = detail
        case 2:
            detail = String(format: "%.1f / %.0f GB", metrics.ramUsedGB, metrics.ramTotalGB)
            a11yDetail = detail
        default:
            detail = String(format: "%.0f / %.0f GB", metrics.diskUsedGB, metrics.diskTotalGB)
            a11yDetail = detail
        }
        return (percent, unavailable, detail, a11yDetail)
    }

    func fitsDetailWithoutTruncation(tileWidth: CGFloat, minimumFontSize: CGFloat = 9.0) -> Bool {
        let available = max(0, tileWidth - 20)
        let font = NSFont.systemFont(ofSize: minimumFontSize)
        return ceil((reading.detail as NSString).size(withAttributes: [.font: font]).width) <= available
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { onSelect != nil ? .button : .staticText }
    override func accessibilityLabel() -> String? { L10n.string(Self.titleKeys[kind]) }
    override func accessibilityValue() -> Any? {
        let r = reading
        return r.unavailable
            ? L10n.format("card.unavailable_value_format", r.accessibilityDetail)
            : L10n.format("card.percent_value_format", Int(r.percent.rounded()), r.accessibilityDetail)
    }
    override func accessibilityPerformPress() -> Bool {
        guard let onSelect else { return false }
        onSelect()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        autoreleasepool {
            super.draw(dirtyRect)
            let (percent, unavailable, detail, _) = reading
            let tint = unavailable ? Palette.unavailable : Palette.tint(for: percent)
            let width = bounds.width
            let badge = NSRect(x: 10, y: 9, width: 22, height: 22)
            tint.withAlphaComponent(0.14).setFill()
            NSBezierPath(roundedRect: badge, xRadius: 6, yRadius: 6).fill()
            tint.withAlphaComponent(0.24).setStroke()
            let badgeRing = NSBezierPath(roundedRect: badge.insetBy(dx: 0.25, dy: 0.25), xRadius: 6, yRadius: 6)
            badgeRing.lineWidth = 0.5
            badgeRing.stroke()
            symbol(Self.symbols[kind], in: badge, size: 11, tint: tint)
            text(L10n.string(Self.titleKeys[kind]), in: NSRect(x: 37, y: 12, width: max(20, width - 92), height: 15), font: Palette.captionStrong, color: .secondaryLabelColor)
            text(unavailable ? "—" : "\(Int(percent.rounded()))%", in: NSRect(x: width - 64, y: 9, width: 54, height: 20), font: Palette.value, color: unavailable ? .secondaryLabelColor : tint, alignment: .right)
            capsuleBar(percent: unavailable ? 0 : percent, in: NSRect(x: 10, y: 37, width: width - 20, height: 5), tint: tint)
            text(detail, in: NSRect(x: 10, y: 47, width: width - 20, height: 15), font: Palette.caption, color: .secondaryLabelColor, minimumFontSize: 9.0)
        }
    }
}

/// 紧凑系统状态条摘要（温控 + 可选节能降频提示 + 可选风扇转速 + 交换空间 + 运行时间）。
struct SystemStatusStripSummary: Equatable {
    let thermalDotLevel: LoadLevel
    let thermalText: String
    let powerSavingText: String?
    let fanText: String?
    let swapText: String
    let uptimeText: String

    var items: [String] {
        var result = [thermalText]
        if let powerSavingText, !powerSavingText.isEmpty {
            result.append(powerSavingText)
        }
        if let fanText, !fanText.isEmpty {
            result.append(fanText)
        }
        result.append(swapText)
        result.append(uptimeText)
        return result
    }

    var displayLine: String {
        items.joined(separator: " · ")
    }

    static func formatFanRPMs(_ fanRPMs: [Int]) -> String? {
        guard !fanRPMs.isEmpty else { return nil }
        let joined = fanRPMs.map(String.init).joined(separator: "/")
        return L10n.format("strip.fan_format", joined)
    }

    /// 默认读取 `metrics.fanRPMs`；无风扇机型为空数组时自动隐藏风扇段。`fanRPMs` 仅供测试覆盖。
    static func make(
        from metrics: SystemMetrics,
        fanRPMs: [Int]? = nil,
        isPowerSavingSamplingActive: Bool = false
    ) -> SystemStatusStripSummary {
        let thermalLevel: LoadLevel
        switch metrics.thermalStateCode {
        case 1: thermalLevel = .moderate
        case 2: thermalLevel = .elevated
        case 3...: thermalLevel = .critical
        default:
            if let temp = metrics.cpuTemperature, temp.isFinite, temp > 0 {
                thermalLevel = LoadLevel(temperatureCelsius: temp)
            } else {
                thermalLevel = .low
            }
        }
        let thermalLabel = metrics.thermalStateLevel.isEmpty
            ? L10n.string("strip.thermal_normal")
            : L10n.localizeCoreStatus(metrics.thermalStateLevel)
        let thermalText: String
        if let temp = metrics.cpuTemperature, temp.isFinite, temp > 0 {
            thermalText = L10n.format("strip.thermal_temp_format", thermalLabel, temp)
        } else {
            thermalText = L10n.format("strip.thermal_format", thermalLabel)
        }
        let swapUsedGB = max(0, metrics.ramSwapUsedMB) / 1024.0
        let swapText = swapUsedGB >= 0.05 ? L10n.format("strip.swap_format", swapUsedGB) : L10n.string("strip.swap_zero")
        let uptime = metrics.uptimeString.isEmpty ? "—" : L10n.localizeUptime(metrics.uptimeString)
        return SystemStatusStripSummary(
            thermalDotLevel: thermalLevel,
            thermalText: thermalText,
            powerSavingText: isPowerSavingSamplingActive ? L10n.string("strip.power_saving") : nil,
            fanText: formatFanRPMs(fanRPMs ?? metrics.fanRPMs),
            swapText: swapText,
            uptimeText: L10n.format("strip.uptime_format", uptime)
        )
    }
}

final class DashboardSystemStripView: DashboardCardView {
    override var hoverable: Bool { onSelect != nil }
    override var cardCornerRadius: CGFloat { Palette.Radius.sm }
    private static let stripFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
    private var summary: SystemStatusStripSummary
    private var heightConstraint: NSLayoutConstraint?
    var onPreferredHeightChange: (() -> Void)?

    static func wrappedLines(for summary: SystemStatusStripSummary, availableWidth: CGFloat) -> [String] {
        let items = summary.items
        guard !items.isEmpty else { return [] }
        guard availableWidth > 20 else { return [summary.displayLine] }
        func measure(_ s: String) -> CGFloat {
            ceil((s as NSString).size(withAttributes: [.font: stripFont]).width)
        }
        if measure(summary.displayLine) <= availableWidth {
            return [summary.displayLine]
        }
        var lines: [String] = []
        var currentLine = items[0]
        for item in items.dropFirst() {
            let candidate = "\(currentLine) · \(item)"
            if measure(candidate) <= availableWidth {
                currentLine = candidate
            } else {
                lines.append(currentLine)
                currentLine = item
            }
        }
        lines.append(currentLine)
        return lines
    }

    var isPowerSavingSamplingActive: Bool {
        didSet {
            guard oldValue != isPowerSavingSamplingActive else { return }
            let next = SystemStatusStripSummary.make(
                from: metrics,
                isPowerSavingSamplingActive: isPowerSavingSamplingActive
            )
            guard next != summary else { return }
            summary = next
            updatePreferredHeightIfNeeded()
            needsDisplay = true
        }
    }
    var metrics: SystemMetrics {
        didSet {
            let next = SystemStatusStripSummary.make(
                from: metrics,
                isPowerSavingSamplingActive: isPowerSavingSamplingActive
            )
            guard next != summary else { return }
            summary = next
            updatePreferredHeightIfNeeded()
            needsDisplay = true
        }
    }
    var onSelect: (() -> Void)?

    init(
        metrics: SystemMetrics,
        isPowerSavingSamplingActive: Bool = false,
        onSelect: (() -> Void)? = nil
    ) {
        self.metrics = metrics
        self.isPowerSavingSamplingActive = isPowerSavingSamplingActive
        self.summary = SystemStatusStripSummary.make(
            from: metrics,
            isPowerSavingSamplingActive: isPowerSavingSamplingActive
        )
        self.onSelect = onSelect
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func attachHeightConstraint(_ constraint: NSLayoutConstraint) {
        heightConstraint = constraint
        updatePreferredHeightIfNeeded(notify: false)
    }

    override func layout() {
        super.layout()
        updatePreferredHeightIfNeeded(notify: false)
    }

    private func updatePreferredHeightIfNeeded(notify: Bool = true) {
        guard let heightConstraint else { return }
        let widthForMeasure = bounds.width > 40 ? bounds.width - 30 : 223
        let lineCount = Self.wrappedLines(for: summary, availableWidth: widthForMeasure).count
        let targetHeight = CGFloat(max(1, min(3, lineCount)) > 1 ? (lineCount >= 3 ? 48 : 38) : 28)
        if abs(heightConstraint.constant - targetHeight) > 0.5 {
            heightConstraint.constant = targetHeight
            if notify {
                onPreferredHeightChange?()
            }
        }
    }

    override var acceptsFirstResponder: Bool { onSelect != nil }

    override func resetCursorRects() {
        super.resetCursorRects()
        if onSelect != nil { addCursorRect(bounds, cursor: .pointingHand) }
    }

    override func mouseDown(with event: NSEvent) {
        if let onSelect { onSelect() } else { super.mouseDown(with: event) }
    }

    override func keyDown(with event: NSEvent) {
        if isActivationKey(event), let onSelect {
            onSelect()
        } else {
            super.keyDown(with: event)
        }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { onSelect != nil ? .button : .staticText }
    override func accessibilityLabel() -> String? { L10n.string("strip.a11y_label") }
    override func accessibilityValue() -> Any? { summary.displayLine }
    override func accessibilityPerformPress() -> Bool {
        guard let onSelect else { return false }
        onSelect()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        autoreleasepool {
            super.draw(dirtyRect)
            let available = max(1, bounds.width - 30)
            let lines = Self.wrappedLines(for: summary, availableWidth: available)
            let dotColor = Palette.color(for: summary.thermalDotLevel)
            func drawThermalDot(x: CGFloat, y: CGFloat) {
                dotColor.withAlphaComponent(0.22).setFill()
                NSBezierPath(ovalIn: NSRect(x: x - 2, y: y - 2, width: 10, height: 10)).fill()
                dotColor.setFill()
                NSBezierPath(ovalIn: NSRect(x: x, y: y, width: 6, height: 6)).fill()
            }
            if lines.count <= 1 {
                drawThermalDot(x: 11, y: (bounds.height - 6) / 2)
                text(
                    summary.displayLine,
                    in: NSRect(x: 23, y: (bounds.height - 14) / 2, width: available, height: 14),
                    font: Self.stripFont,
                    color: .secondaryLabelColor
                )
            } else {
                let lineHeight: CGFloat = 13
                let totalTextHeight = CGFloat(lines.count) * lineHeight
                let topY = max(4, (bounds.height - totalTextHeight) / 2)
                drawThermalDot(x: 11, y: topY + 3.5)
                for (index, line) in lines.enumerated() {
                    text(
                        line,
                        in: NSRect(x: 23, y: topY + CGFloat(index) * lineHeight, width: available, height: lineHeight),
                        font: Self.stripFont,
                        color: .secondaryLabelColor,
                        minimumFontSize: 8.5
                    )
                }
            }
        }
    }
}

final class DashboardNetworkView: DashboardCardView {
    override var hoverable: Bool { onSelect != nil }
    override var cardCornerRadius: CGFloat { Palette.Radius.md }

    private struct RenderKey: Equatable {
        let download: String
        let upload: String
        let language: String
    }

    private var lastRenderKey: RenderKey
    var metrics: SystemMetrics {
        didSet {
            let key = RenderKey(
                download: metrics.menuBarDownloadFormatted,
                upload: metrics.menuBarUploadFormatted,
                language: L10n.currentLanguage
            )
            guard key != lastRenderKey else { return }
            lastRenderKey = key
            needsDisplay = true
        }
    }
    var onSelect: (() -> Void)?

    init(metrics: SystemMetrics, onSelect: (() -> Void)? = nil) {
        self.metrics = metrics
        self.lastRenderKey = RenderKey(
            download: metrics.menuBarDownloadFormatted,
            upload: metrics.menuBarUploadFormatted,
            language: L10n.currentLanguage
        )
        self.onSelect = onSelect
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var acceptsFirstResponder: Bool { onSelect != nil }

    override func resetCursorRects() {
        super.resetCursorRects()
        if onSelect != nil { addCursorRect(bounds, cursor: .pointingHand) }
    }

    override func mouseDown(with event: NSEvent) {
        if let onSelect { onSelect() } else { super.mouseDown(with: event) }
    }

    override func keyDown(with event: NSEvent) {
        if isActivationKey(event), let onSelect {
            onSelect()
        } else {
            super.keyDown(with: event)
        }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { onSelect != nil ? .button : .staticText }
    override func accessibilityLabel() -> String? { L10n.string("network.a11y_label") }
    override func accessibilityValue() -> Any? {
        L10n.format("network.a11y_value_format", metrics.menuBarDownloadFormatted, metrics.menuBarUploadFormatted)
    }
    override func accessibilityPerformPress() -> Bool {
        guard let onSelect else { return false }
        onSelect()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        autoreleasepool {
            super.draw(dirtyRect)
            let half = bounds.width / 2
            let channels: [(String, String, String, NSColor)] = [
                ("arrow.down", L10n.string("network.download"), metrics.menuBarDownloadFormatted, Palette.download),
                ("arrow.up", L10n.string("network.upload"), metrics.menuBarUploadFormatted, Palette.upload)
            ]
            for (index, channel) in channels.enumerated() {
                let x = CGFloat(index) * half
                let badge = NSRect(x: x + 10, y: (bounds.height - 26) / 2, width: 26, height: 26)
                channel.3.withAlphaComponent(0.14).setFill()
                NSBezierPath(ovalIn: badge).fill()
                channel.3.withAlphaComponent(0.24).setStroke()
                let badgeRing = NSBezierPath(ovalIn: badge.insetBy(dx: 0.25, dy: 0.25))
                badgeRing.lineWidth = 0.5
                badgeRing.stroke()
                symbol(channel.0, in: badge, size: 11, weight: .bold, tint: channel.3)
                text(channel.1, in: NSRect(x: x + 42, y: 9, width: max(20, half - 48), height: 14), font: Palette.caption, color: .secondaryLabelColor)
                text(channel.2, in: NSRect(x: x + 42, y: 24, width: max(20, half - 48), height: 18), font: Palette.valueSmall)
            }
            Palette.hairlineDivider.setStroke()
            let divider = NSBezierPath()
            divider.lineWidth = 0.5
            divider.move(to: NSPoint(x: half, y: 11))
            divider.line(to: NSPoint(x: half, y: bounds.height - 11))
            divider.stroke()
        }
    }
}

final class DashboardProcessesView: DashboardCardView {
    override var hoverable: Bool { onSelectTab != nil }
    override var cardCornerRadius: CGFloat { Palette.Radius.md }

    private struct ItemKey: Equatable {
        let name: String
        let value: String
    }

    private struct RenderKey: Equatable {
        let cpu: [ItemKey]
        let ram: [ItemKey]
        let pending: Bool
        let available: Bool
        let language: String
    }

    private var lastRenderKey: RenderKey?
    var metrics: SystemMetrics {
        didSet {
            let key = makeRenderKey()
            guard key != lastRenderKey else { return }
            lastRenderKey = key
            needsDisplay = true
        }
    }
    var onSelectTab: ((String) -> Void)?

    init(metrics: SystemMetrics, onSelectTab: ((String) -> Void)? = nil) {
        self.metrics = metrics
        self.onSelectTab = onSelectTab
        super.init(frame: .zero)
        self.lastRenderKey = makeRenderKey()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func makeRenderKey() -> RenderKey {
        RenderKey(
            cpu: metrics.cpuTopProcesses.prefix(3).map { ItemKey(name: $0.name, value: $0.valueString) },
            ram: metrics.ramTopProcesses.prefix(3).map { ItemKey(name: $0.name, value: $0.valueString) },
            pending: metrics.topProcessesPending,
            available: metrics.topProcessesAvailable,
            language: L10n.currentLanguage
        )
    }

    override var acceptsFirstResponder: Bool { onSelectTab != nil }

    override func resetCursorRects() {
        super.resetCursorRects()
        if onSelectTab != nil { addCursorRect(bounds, cursor: .pointingHand) }
    }

    override func mouseDown(with event: NSEvent) {
        guard let onSelectTab else { super.mouseDown(with: event); return }
        let point = convert(event.locationInWindow, from: nil)
        onSelectTab(point.x < bounds.width / 2 ? "cpu" : "ram")
    }

    override func keyDown(with event: NSEvent) {
        if isActivationKey(event), let onSelectTab {
            onSelectTab("cpu")
        } else {
            super.keyDown(with: event)
        }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { onSelectTab != nil ? .button : .staticText }
    override func accessibilityLabel() -> String? { L10n.string("processes.a11y_label") }
    override func accessibilityValue() -> Any? {
        let itemSep = L10n.currentLanguage == "en" ? ", " : "、"
        let cpuText = metrics.cpuTopProcesses.prefix(3).map { "\($0.name) \($0.valueString)" }.joined(separator: itemSep)
        let ramText = metrics.ramTopProcesses.prefix(3).map { "\($0.name) \($0.valueString)" }.joined(separator: itemSep)
        let cpuSummary = cpuText.isEmpty ? (metrics.topProcessesPending ? L10n.string("processes.sampling_short") : L10n.string("processes.none_short")) : cpuText
        let ramPending = metrics.topProcessesPending && !metrics.topProcessesAvailable
        let ramSummary = ramText.isEmpty ? (ramPending ? L10n.string("processes.sampling_short") : L10n.string("processes.none_short")) : ramText
        return L10n.format("processes.a11y_value_format", cpuSummary, ramSummary)
    }
    override func accessibilityPerformPress() -> Bool {
        guard let onSelectTab else { return false }
        onSelectTab("cpu")
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        autoreleasepool {
            super.draw(dirtyRect)
            let half = bounds.width / 2
            let columns: [(title: String, items: [ProcessUsageItem], tint: NSColor)] = [
                (L10n.string("processes.cpu_title"), Array(metrics.cpuTopProcesses.prefix(3)), Palette.accent),
                (L10n.string("processes.ram_title"), Array(metrics.ramTopProcesses.prefix(3)), Palette.secondarySeries)
            ]
            for (col, column) in columns.enumerated() {
                let x = CGFloat(col) * half
                column.tint.setFill()
                NSBezierPath(ovalIn: NSRect(x: x + 10, y: 11, width: 6, height: 6)).fill()
                text(column.title, in: NSRect(x: x + 20, y: 7, width: max(20, half - 28), height: 15), font: Palette.captionStrong, color: .secondaryLabelColor)
                if column.items.isEmpty {
                    let isPending = col == 0 ? metrics.topProcessesPending : (metrics.topProcessesPending && !metrics.topProcessesAvailable)
                    let placeholder = isPending
                        ? L10n.string("processes.sampling")
                        : (metrics.topProcessesAvailable ? L10n.string("processes.none_active") : L10n.string("card.unavailable"))
                    text(placeholder, in: NSRect(x: x + 10, y: 31, width: max(20, half - 18), height: 16), font: Palette.caption, color: .tertiaryLabelColor)
                } else {
                    for (row, item) in column.items.enumerated() {
                        let y = 30 + CGFloat(row) * 20
                        text(item.name, in: NSRect(x: x + 10, y: y, width: max(20, half - 62), height: 16), font: Palette.caption)
                        text(item.valueString, in: NSRect(x: x + half - 52, y: y, width: 42, height: 16), font: Palette.valueSmall, color: .secondaryLabelColor, alignment: .right)
                    }
                }
            }
            hairlineDivider(atY: 25.5, inset: 10)
            Palette.hairlineDivider.setStroke()
            let divider = NSBezierPath()
            divider.lineWidth = 0.5
            divider.move(to: NSPoint(x: half, y: 9))
            divider.line(to: NSPoint(x: half, y: bounds.height - 9))
            divider.stroke()
        }
    }
}

/// 快捷开关卡：支持整卡点击、重启访达无障碍提示，以及「保持常亮」的限时/低电量自动释放菜单。
final class DashboardSwitchView: DashboardCardView {
    override var hoverable: Bool { true }
    override var cardCornerRadius: CGFloat { Palette.Radius.md }
    override var cardAccentWash: NSColor? { active ? Palette.cardActiveTint : nil }

    private static let titleKeys = ["switch.keep_awake", "switch.hide_desktop", "switch.hidden_files", "switch.dark_mode"]
    private static let symbols = ["cup.and.saucer.fill", "menubar.dock.rectangle", "eye.fill", "moon.fill"]
    private static let descriptionKeys: [(on: String, off: String)] = [
        ("switch.keep_awake.on", "switch.keep_awake.off"),
        ("switch.hide_desktop.on", "switch.hide_desktop.off"),
        ("switch.hidden_files.on", "switch.hidden_files.off"),
        ("switch.dark_mode.on", "switch.dark_mode.off")
    ]

    let index: Int
    let control = NSSwitch()
    private var optionsButton: NSButton?
    var onToggleCard: (() -> Void)?
    var keepAwakeDuration: KeepAwakePreset = .indefinite { didSet { guard oldValue != keepAwakeDuration else { return }; needsDisplay = true } }
    var keepAwakeAutoReleaseLowBattery: Bool = false
    var keepAwakeAllowLidClose: Bool = false { didSet { guard oldValue != keepAwakeAllowLidClose else { return }; needsDisplay = true } }
    var keepAwakeStatus = KeepAwakeStatus() { didSet { guard oldValue != keepAwakeStatus else { return }; needsDisplay = true } }
    var keepAwakeNowProvider: () -> Date = Date.init
    var onSelectKeepAwakeDuration: ((KeepAwakePreset) -> Void)?
    var onToggleKeepAwakeAutoRelease: ((Bool) -> Void)?
    var onToggleKeepAwakeAllowLidClose: ((Bool) -> Void)?
    var onOpenLidCloseHelperSettings: (() -> Void)?

    var active = false {
        didSet {
            guard oldValue != active else { return }
            needsDisplay = true
        }
    }

    private var restartsFinder: Bool { index == 1 || index == 2 }

    init(index: Int) {
        self.index = index
        super.init(frame: .zero)
        addSubview(control)
        control.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            control.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            control.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        if restartsFinder {
            let hint = L10n.string("switch.restarts_finder_hint")
            control.setAccessibilityHelp(hint)
            control.toolTip = hint
            toolTip = hint
        }
        if index == 0 {
            let optionsLabel = L10n.string("keep_awake.options_button_label")
            let button: NSButton
            if let symbol = NSImage(systemSymbolName: "chevron.down.circle", accessibilityDescription: optionsLabel) {
                button = NSButton(image: symbol, target: self, action: #selector(showKeepAwakeOptions(_:)))
            } else {
                button = NSButton(title: "▾", target: self, action: #selector(showKeepAwakeOptions(_:)))
            }
            button.isBordered = false
            button.symbolConfiguration = .init(pointSize: 12, weight: .medium)
            button.contentTintColor = .secondaryLabelColor
            button.toolTip = L10n.string("keep_awake.options_button_label")
            button.setAccessibilityLabel(L10n.string("keep_awake.options_button_label"))
            button.translatesAutoresizingMaskIntoConstraints = false
            addSubview(button)
            NSLayoutConstraint.activate([
                button.trailingAnchor.constraint(equalTo: control.leadingAnchor, constant: -2),
                button.centerYAnchor.constraint(equalTo: centerYAnchor),
                button.widthAnchor.constraint(equalToConstant: 20),
                button.heightAnchor.constraint(equalToConstant: 20)
            ])
            optionsButton = button
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var acceptsFirstResponder: Bool { true }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if control.frame.contains(point) || (optionsButton?.frame.contains(point) == true) {
            super.mouseDown(with: event)
            return
        }
        if control.isEnabled {
            onToggleCard?()
        }
    }

    override func keyDown(with event: NSEvent) {
        if isActivationKey(event), control.isEnabled {
            onToggleCard?()
        } else {
            super.keyDown(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        index == 0 ? makeKeepAwakeOptionsMenu() : nil
    }

    func makeKeepAwakeOptionsMenu() -> NSMenu? {
        guard index == 0 else { return nil }
        let menu = NSMenu()
        for duration in KeepAwakePreset.allCases {
            let item = NSMenuItem(title: duration.title, action: #selector(selectDurationItem(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = duration
            item.state = keepAwakeDuration == duration ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(NSMenuItem.separator())
        let autoReleaseItem = NSMenuItem(
            title: L10n.string("keep_awake.auto_release_low_battery"),
            action: #selector(toggleAutoReleaseItem(_:)),
            keyEquivalent: ""
        )
        autoReleaseItem.target = self
        autoReleaseItem.state = keepAwakeAutoReleaseLowBattery ? .on : .off
        menu.addItem(autoReleaseItem)

        if keepAwakeStatus.supportsLidClose {
            let lidCloseItem = NSMenuItem(
                title: L10n.string("keep_awake.allow_lid_close"),
                action: #selector(toggleAllowLidCloseItem(_:)),
                keyEquivalent: ""
            )
            lidCloseItem.target = self
            lidCloseItem.state = keepAwakeAllowLidClose ? .on : .off
            lidCloseItem.isEnabled = keepAwakeStatus.lidCloseHelperStatus != .unavailable
            menu.addItem(lidCloseItem)

            if keepAwakeAllowLidClose && keepAwakeStatus.lidCloseHelperStatus == .requiresApproval {
                let approveItem = NSMenuItem(
                    title: L10n.string("keep_awake.open_helper_settings"),
                    action: #selector(openLidCloseSettingsItem(_:)),
                    keyEquivalent: ""
                )
                approveItem.target = self
                menu.addItem(approveItem)
            }
        }
        return menu
    }

    @objc private func showKeepAwakeOptions(_ sender: NSButton) {
        guard let menu = makeKeepAwakeOptionsMenu() else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 2), in: sender)
    }

    @objc private func selectDurationItem(_ sender: NSMenuItem) {
        guard let duration = sender.representedObject as? KeepAwakePreset else { return }
        keepAwakeDuration = duration
        onSelectKeepAwakeDuration?(duration)
    }

    @objc private func toggleAutoReleaseItem(_ sender: NSMenuItem) {
        keepAwakeAutoReleaseLowBattery.toggle()
        onToggleKeepAwakeAutoRelease?(keepAwakeAutoReleaseLowBattery)
    }

    @objc private func toggleAllowLidCloseItem(_ sender: NSMenuItem) {
        keepAwakeAllowLidClose.toggle()
        onToggleKeepAwakeAllowLidClose?(keepAwakeAllowLidClose)
    }

    @objc private func openLidCloseSettingsItem(_ sender: NSMenuItem) {
        onOpenLidCloseHelperSettings?()
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { L10n.string(Self.titleKeys[index]) }
    override func accessibilityHelp() -> String? {
        restartsFinder ? L10n.string("switch.restarts_finder_hint") : nil
    }
    override func accessibilityValue() -> Any? {
        currentDescription
    }
    override func accessibilityPerformPress() -> Bool {
        guard control.isEnabled else { return false }
        onToggleCard?()
        return true
    }
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard index == 0 else { return nil }
        var actions = KeepAwakePreset.allCases.map { preset in
            NSAccessibilityCustomAction(name: preset.title) { [weak self] in
                guard let self else { return false }
                self.keepAwakeDuration = preset
                self.onSelectKeepAwakeDuration?(preset)
                return true
            }
        }
        actions.append(
            NSAccessibilityCustomAction(name: L10n.string("keep_awake.auto_release_low_battery")) { [weak self] in
                guard let self else { return false }
                self.keepAwakeAutoReleaseLowBattery.toggle()
                self.onToggleKeepAwakeAutoRelease?(self.keepAwakeAutoReleaseLowBattery)
                return true
            }
        )
        if keepAwakeStatus.supportsLidClose {
            actions.append(
                NSAccessibilityCustomAction(name: L10n.string("keep_awake.allow_lid_close")) { [weak self] in
                    guard let self else { return false }
                    self.keepAwakeAllowLidClose.toggle()
                    self.onToggleKeepAwakeAllowLidClose?(self.keepAwakeAllowLidClose)
                    return true
                }
            )
        }
        return actions
    }

    var currentDescription: String {
        let keys = Self.descriptionKeys[index]
        guard index == 0 else {
            return active ? L10n.string(keys.on) : L10n.string(keys.off)
        }
        if active {
            if keepAwakeStatus.isLidCloseSleepDisabled {
                if let expiresAt = keepAwakeStatus.expiresAt {
                    let remaining = max(0, Int(ceil(expiresAt.timeIntervalSince(keepAwakeNowProvider()))))
                    return L10n.format("keep_awake.active_lid_remaining_format", Self.formatCountdown(remaining))
                }
                return L10n.string("keep_awake.active_lid")
            }
            if keepAwakeStatus.allowLidClose && keepAwakeStatus.lidCloseHelperStatus == .requiresApproval {
                return L10n.string("keep_awake.active_lid_pending_approval")
            }
            if let expiresAt = keepAwakeStatus.expiresAt {
                let remaining = max(0, Int(ceil(expiresAt.timeIntervalSince(keepAwakeNowProvider()))))
                return L10n.format("keep_awake.active_remaining_format", Self.formatCountdown(remaining))
            }
            if keepAwakeStatus.isActive {
                if keepAwakeStatus.duration != .indefinite {
                    return "\(L10n.string(keys.on)) · \(KeepAwakePreset(coreDuration: keepAwakeStatus.duration).title)"
                }
                return L10n.string(keys.on)
            }
            if keepAwakeDuration != .indefinite {
                return "\(L10n.string(keys.on)) · \(keepAwakeDuration.title)"
            }
            return L10n.string(keys.on)
        }
        if keepAwakeStatus.lastReleaseReason == .lowBattery {
            return L10n.format("keep_awake.released_low_battery_format", keepAwakeStatus.lowBatteryThreshold)
        }
        if keepAwakeStatus.lastReleaseReason == .timeout {
            return L10n.string("keep_awake.released_timeout")
        }
        return L10n.string(keys.off)
    }

    private var descriptionTextWidth: CGFloat {
        let trailingReserve: CGFloat = index == 0 ? 114 : 96
        return max(0, bounds.width - trailingReserve)
    }

    func fitsDescriptionWithoutTruncation(minimumFontSize: CGFloat = 9.0) -> Bool {
        let font = NSFont.systemFont(ofSize: minimumFontSize)
        return ceil((currentDescription as NSString).size(withAttributes: [.font: font]).width) <= descriptionTextWidth
    }

    static func formatCountdown(_ totalSeconds: Int) -> String {
        let clamped = max(0, totalSeconds)
        let hours = clamped / 3600
        let minutes = (clamped % 3600) / 60
        let seconds = clamped % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }

    override func draw(_ dirtyRect: NSRect) {
        autoreleasepool {
            super.draw(dirtyRect)
            let badge = NSRect(x: 9, y: (bounds.height - 26) / 2, width: 26, height: 26)
            (active ? Palette.accent.withAlphaComponent(0.18) : Palette.track).setFill()
            NSBezierPath(roundedRect: badge, xRadius: Palette.Radius.xs, yRadius: Palette.Radius.xs).fill()
            if active {
                Palette.accent.withAlphaComponent(0.32).setStroke()
                let ring = NSBezierPath(roundedRect: badge.insetBy(dx: 0.25, dy: 0.25), xRadius: Palette.Radius.xs, yRadius: Palette.Radius.xs)
                ring.lineWidth = 0.5
                ring.stroke()
            }
            symbol(Self.symbols[index], in: badge, size: 12, tint: active ? Palette.accent : .secondaryLabelColor)
            let textWidth = descriptionTextWidth
            let title = L10n.string(Self.titleKeys[index])
            text(title, in: NSRect(x: 42, y: 5, width: textWidth, height: 17), font: Palette.bodyStrong, minimumFontSize: 10.5)
            if restartsFinder {
                let titleWidth = ceil((title as NSString).size(withAttributes: [.font: Palette.bodyStrong]).width)
                let iconX = 42 + min(titleWidth + 4, max(0, textWidth - 13))
                if iconX + 11 <= 42 + textWidth {
                    symbol("arrow.clockwise", in: NSRect(x: iconX, y: 7.5, width: 11, height: 11), size: 8.5, weight: .medium, tint: .tertiaryLabelColor)
                }
            }
            text(currentDescription, in: NSRect(x: 42, y: 22, width: textWidth, height: 15), font: Palette.caption, color: .secondaryLabelColor, minimumFontSize: 9.0)
        }
    }
}

/// 同步屏幕亮度、按需展开的分屏幕独立亮度抽屉与外屏自动亮度跟随控制区。
@MainActor
final class BrightnessControlSectionView: NSStackView {
    private struct DrawerRowControls {
        let displayID: CGDirectDisplayID
        let name: String
        let isBuiltIn: Bool
        let supportsControl: Bool
        let rowView: NSStackView
        let slider: NSSlider
        let valueLabel: NSTextField
    }

    let slider = NSSlider(value: 0.5, minValue: 0, maxValue: 1, target: nil, action: nil)
    let backlightSwitch = NSButton(checkboxWithTitle: L10n.string("brightness.backlight_off"), target: nil, action: nil)
    let drawerToggleButton = NSButton(title: L10n.string("brightness.per_display_toggle"), target: nil, action: nil)
    private let drawerHeaderRow = NSStackView()
    private let valueLabel = NSTextField(labelWithString: "—")
    private let messageLabel = NSTextField(wrappingLabelWithString: L10n.string("brightness.loading"))

    private(set) var isDrawerExpanded = false
    private var displayRows: [DisplayBrightnessItem] = []
    private var followExternalDisplays: Bool
    private var drawerContainer: NSStackView?
    private var drawerScrollView: NSScrollView?
    private var drawerScrollHeightConstraint: NSLayoutConstraint?
    private var drawerRowControls: [DrawerRowControls] = []
    private var followExternalSwitch: NSButton?
    var maxDrawerListHeight: CGFloat? {
        didSet {
            guard oldValue != maxDrawerListHeight else { return }
            syncDrawerContainerModeAndHeight()
        }
    }

    var onAdjustDisplayBrightness: ((Double, CGDirectDisplayID) -> Void)?
    var onToggleFollowExternalDisplays: ((Bool) -> Void)?
    var onDrawerStateChange: (() -> Void)?

    var drawerSliderCountForTesting: Int { drawerRowControls.count }
    var drawerSlidersForTesting: [NSSlider] { drawerRowControls.map(\.slider) }
    var followExternalSwitchForTesting: NSButton? { followExternalSwitch }
    var drawerScrollViewForTesting: NSScrollView? { drawerScrollView }

    private var shouldShowDrawerToggle: Bool {
        displayRows.count > 1 || displayRows.contains(where: { !$0.isBuiltIn })
    }

    init(
        target: AnyObject?,
        sliderAction: Selector,
        backlightAction: Selector,
        initialBacklightOff: Bool,
        initialFollowExternal: Bool = true
    ) {
        self.followExternalDisplays = initialFollowExternal
        super.init(frame: .zero)
        let sunIcon = NSImageView()
        if let sun = Palette.symbol("sun.max.fill", size: 11, weight: .medium, tint: .secondaryLabelColor) {
            sunIcon.image = sun
        }
        sunIcon.setContentHuggingPriority(.required, for: .horizontal)

        let titleLabel = NSTextField(labelWithString: L10n.string("brightness.title"))
        titleLabel.font = Palette.captionStrong

        valueLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        valueLabel.alignment = .right
        valueLabel.widthAnchor.constraint(equalToConstant: 34).isActive = true

        slider.controlSize = .small
        slider.isContinuous = true
        slider.target = target
        slider.action = sliderAction
        slider.setAccessibilityLabel(L10n.string("brightness.slider_a11y"))

        let row = NSStackView(views: [sunIcon, titleLabel, slider, valueLabel])
        row.spacing = 6

        messageLabel.font = Palette.caption
        messageLabel.textColor = .secondaryLabelColor

        backlightSwitch.controlSize = .mini
        backlightSwitch.font = Palette.caption
        backlightSwitch.target = target
        backlightSwitch.action = backlightAction
        backlightSwitch.state = initialBacklightOff ? .on : .off
        backlightSwitch.setAccessibilityLabel(L10n.string("brightness.backlight_off"))
        backlightSwitch.toolTip = L10n.string("brightness.backlight_tooltip")

        drawerToggleButton.isBordered = false
        drawerToggleButton.controlSize = .mini
        drawerToggleButton.font = Palette.caption
        drawerToggleButton.imagePosition = .imageTrailing
        drawerToggleButton.imageHugsTitle = true
        drawerToggleButton.symbolConfiguration = .init(pointSize: 9.5, weight: .medium)
        drawerToggleButton.contentTintColor = .secondaryLabelColor
        drawerToggleButton.target = self
        drawerToggleButton.action = #selector(toggleDrawer)
        drawerToggleButton.toolTip = L10n.string("brightness.per_display_tooltip")
        drawerToggleButton.setAccessibilityLabel(L10n.string("brightness.per_display_toggle"))
        drawerToggleButton.isHidden = true
        updateDrawerToggleAppearance()

        let headerSpacer = NSView()
        headerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        drawerHeaderRow.orientation = .horizontal
        drawerHeaderRow.alignment = .centerY
        drawerHeaderRow.spacing = 4
        drawerHeaderRow.addArrangedSubview(drawerToggleButton)
        drawerHeaderRow.addArrangedSubview(headerSpacer)
        drawerHeaderRow.isHidden = true

        orientation = .vertical
        alignment = .leading
        spacing = 3
        edgeInsets = NSEdgeInsets(top: 7, left: 10, bottom: 7, right: 10)
        addArrangedSubview(row)
        addArrangedSubview(messageLabel)
        addArrangedSubview(backlightSwitch)
        addArrangedSubview(drawerHeaderRow)

        NSLayoutConstraint.activate([
            row.widthAnchor.constraint(equalTo: widthAnchor, constant: -20),
            messageLabel.widthAnchor.constraint(equalTo: widthAnchor, constant: -20),
            drawerHeaderRow.widthAnchor.constraint(equalTo: widthAnchor, constant: -20)
        ])
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        Palette.drawingAppearance(for: effectiveAppearance).performAsCurrentDrawingAppearance {
            drawGlassCardSurface(in: bounds, radius: Palette.Radius.md)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 更新快照，返回提示文案是否发生变化（仅换行高度变化时才需重新测算弹窗尺寸）。
    func apply(_ snapshot: BrightnessManager.Snapshot) -> Bool {
        slider.isEnabled = snapshot.canAdjust
        backlightSwitch.isEnabled = snapshot.displays.contains { $0.isControllable && $0.supportsBacklightOff }
        let isDragging = NSApp.currentEvent?.type == .leftMouseDragged
        if !isDragging || abs(slider.doubleValue - snapshot.value) > 0.05 {
            slider.doubleValue = snapshot.value
        }
        valueLabel.stringValue = snapshot.canAdjust ? "\(Int((snapshot.value * 100).rounded()))%" : "—"
        let message = snapshot.message
        let messageChanged = messageLabel.stringValue != message
        if messageChanged {
            messageLabel.stringValue = message
        }
        toolTip = snapshot.displays.map { display in
            let detail = display.issue.map(L10n.localizeCoreStatus)
                ?? (display.isBacklightOff
                    ? L10n.string("brightness.status_backlight_off")
                    : display.isSoftwareBlackout
                        ? L10n.string("brightness.status_software_blackout")
                        : display.value.map { "\(Int(($0 * 100).rounded()))%" } ?? L10n.string("card.unavailable"))
            return L10n.format("brightness.issue_format", display.name, detail, "")
        }.joined(separator: "\n")
        return messageChanged
    }

    /// 同步各显示器行快照；返回布局是否变化（仅显隐或抽屉拓扑变化时需重算弹窗尺寸）。
    @discardableResult
    func updateDisplayRows(_ rows: [DisplayBrightnessItem]) -> Bool {
        displayRows = rows
        let showToggle = shouldShowDrawerToggle
        let visibilityChanged = drawerHeaderRow.isHidden == showToggle
        drawerHeaderRow.isHidden = !showToggle
        drawerToggleButton.isHidden = !showToggle

        if !showToggle {
            let wasExpanded = isDrawerExpanded
            if wasExpanded {
                tearDownDrawer(notifyLayout: false)
            }
            return visibilityChanged || wasExpanded
        }

        guard isDrawerExpanded else { return visibilityChanged }

        let sameTopology = drawerRowControls.count == rows.count
            && zip(drawerRowControls, rows).allSatisfy {
                $0.displayID == $1.id
                    && $0.name == $1.name
                    && $0.isBuiltIn == $1.isBuiltIn
                    && $0.supportsControl == $1.supportsControl
            }

        if sameTopology {
            let isDragging = NSApp.currentEvent?.type == .leftMouseDragged
            for (controls, item) in zip(drawerRowControls, rows) {
                if !isDragging || abs(controls.slider.doubleValue - item.brightness) > 0.05 {
                    controls.slider.doubleValue = item.brightness
                }
                controls.valueLabel.stringValue = item.supportsControl
                    ? "\(Int((item.brightness * 100).rounded()))%"
                    : "—"
            }
            return visibilityChanged
        }

        let focusedDisplayID = focusedDrawerDisplayID()
        let focusedFollow = isFollowExternalFocused()
        tearDownDrawer(notifyLayout: false, restoreFocus: false)
        isDrawerExpanded = true
        buildDrawerViews()
        updateDrawerToggleAppearance()
        restoreDrawerFocus(displayID: focusedDisplayID, followSwitch: focusedFollow)
        return true
    }

    func updateFollowExternalDisplays(_ enabled: Bool) {
        followExternalDisplays = enabled
        followExternalSwitch?.state = enabled ? .on : .off
    }

    @objc private func toggleDrawer() {
        setDrawerExpanded(!isDrawerExpanded)
    }

    func setDrawerExpanded(_ expanded: Bool) {
        if expanded {
            guard shouldShowDrawerToggle, !isDrawerExpanded else { return }
            isDrawerExpanded = true
            buildDrawerViews()
            updateDrawerToggleAppearance()
            onDrawerStateChange?()
        } else {
            tearDownDrawer(notifyLayout: true, restoreFocus: true)
        }
    }

    private func focusedDrawerDisplayID() -> CGDirectDisplayID? {
        guard let responder = window?.firstResponder as? NSView else { return nil }
        return drawerRowControls.first { responder === $0.slider || responder.isDescendant(of: $0.rowView) }?.displayID
    }

    private func isFollowExternalFocused() -> Bool {
        guard let responder = window?.firstResponder as? NSView, let followExternalSwitch else { return false }
        return responder === followExternalSwitch || responder.isDescendant(of: followExternalSwitch)
    }

    private func restoreDrawerFocus(displayID: CGDirectDisplayID?, followSwitch: Bool) {
        guard let window else { return }
        if followSwitch, let followExternalSwitch {
            window.makeFirstResponder(followExternalSwitch)
        } else if let displayID, let targetSlider = drawerRowControls.first(where: { $0.displayID == displayID })?.slider {
            window.makeFirstResponder(targetSlider)
        } else if displayID != nil || followSwitch, !drawerToggleButton.isHidden {
            window.makeFirstResponder(drawerToggleButton)
        }
    }

    /// 收起抽屉或关闭弹窗时立即移除并彻底销毁所有独立滑条与开关子视图，释放内存。
    func tearDownDrawer(notifyLayout: Bool = false, restoreFocus: Bool = false) {
        let wasExpanded = isDrawerExpanded
        let hostWindow = window
        let shouldRestoreToToggle = restoreFocus && wasExpanded && {
            guard let responder = hostWindow?.firstResponder as? NSView, let container = drawerContainer else { return false }
            return responder.isDescendant(of: container)
        }()

        for controls in drawerRowControls {
            controls.slider.target = nil
            controls.slider.action = nil
            controls.rowView.arrangedSubviews.forEach {
                controls.rowView.removeArrangedSubview($0)
                $0.removeFromSuperview()
            }
        }
        drawerRowControls.removeAll(keepingCapacity: false)

        if let followSwitch = followExternalSwitch {
            followSwitch.target = nil
            followSwitch.action = nil
            followSwitch.removeFromSuperview()
            followExternalSwitch = nil
        }

        drawerScrollHeightConstraint?.isActive = false
        drawerScrollHeightConstraint = nil
        if let scroll = drawerScrollView {
            scroll.documentView = nil
            scroll.removeFromSuperview()
            drawerScrollView = nil
        }

        if let container = drawerContainer {
            let attached = constraints.filter {
                $0.firstItem as AnyObject? === container || $0.secondItem as AnyObject? === container
            }
            NSLayoutConstraint.deactivate(attached)
            container.arrangedSubviews.forEach {
                container.removeArrangedSubview($0)
                $0.removeFromSuperview()
            }
            removeArrangedSubview(container)
            container.removeFromSuperview()
            drawerContainer = nil
        }

        isDrawerExpanded = false
        updateDrawerToggleAppearance()

        if shouldRestoreToToggle, !drawerToggleButton.isHidden {
            hostWindow?.makeFirstResponder(drawerToggleButton)
        }

        if wasExpanded {
            if notifyLayout {
                onDrawerStateChange?()
            }
            malloc_zone_pressure_relief(nil, 0)
        }
    }

    private func updateDrawerToggleAppearance() {
        drawerToggleButton.title = L10n.string("brightness.per_display_toggle")
        let symbolName = isDrawerExpanded ? "chevron.up" : "chevron.down"
        drawerToggleButton.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
        drawerToggleButton.setAccessibilityLabel(L10n.string("brightness.per_display_toggle"))
        drawerToggleButton.setAccessibilityValue(
            L10n.string(isDrawerExpanded ? "brightness.drawer_expanded" : "brightness.drawer_collapsed")
        )
        drawerToggleButton.setAccessibilityExpanded(isDrawerExpanded)
    }

    private var needsDrawerScrollView: Bool {
        displayRows.count > 3 || maxDrawerListHeight != nil
    }

    private func naturalDrawerRowsHeight() -> CGFloat {
        guard !displayRows.isEmpty else { return 0 }
        return CGFloat(displayRows.count) * 18 + CGFloat(max(0, displayRows.count - 1)) * 4 + 4
    }

    func estimatedCollapsedHeaderPlusFollowHeight() -> CGFloat {
        // 供 NativePanelController 计算弹窗剩余预算（包含标题、滑条、提示、背光开关、抽屉开关与跟随开关）
        let baseHeader = rowHeightEstimate()
        return baseHeader + (shouldShowDrawerToggle ? 24 : 0)
    }

    private func rowHeightEstimate() -> CGFloat {
        arrangedSubviews.filter { $0 !== drawerContainer && !$0.isHidden }.reduce(0) { $0 + $1.fittingSize.height + spacing }
    }

    private func syncDrawerContainerModeAndHeight() {
        guard isDrawerExpanded else { return }
        if needsDrawerScrollView && drawerScrollView == nil {
            let focusedDisplayID = focusedDrawerDisplayID()
            let focusedFollow = isFollowExternalFocused()
            tearDownDrawer(notifyLayout: false, restoreFocus: false)
            isDrawerExpanded = true
            buildDrawerViews()
            restoreDrawerFocus(displayID: focusedDisplayID, followSwitch: focusedFollow)
            return
        }
        if let heightConstraint = drawerScrollHeightConstraint {
            let natural = naturalDrawerRowsHeight()
            let cap = maxDrawerListHeight ?? (displayRows.count > 3 ? 72 : natural)
            let resolved = min(natural, max(36, cap))
            if abs(heightConstraint.constant - resolved) > 0.5 {
                heightConstraint.constant = resolved
            }
        }
    }

    private func buildDrawerViews() {
        let container = NSStackView()
        container.orientation = .vertical
        container.alignment = .leading
        container.spacing = 4
        container.edgeInsets = NSEdgeInsets(top: 4, left: 2, bottom: 2, right: 0)

        let divider = HairlineDividerView(horizontalInset: 0)
        container.addArrangedSubview(divider)
        divider.widthAnchor.constraint(equalTo: container.widthAnchor, constant: -2).isActive = true

        let rowsContainer = NSStackView()
        rowsContainer.orientation = .vertical
        rowsContainer.alignment = .leading
        rowsContainer.spacing = 4

        var builtRows: [DrawerRowControls] = []
        builtRows.reserveCapacity(displayRows.count)

        for item in displayRows {
            let nameLabel = NSTextField(labelWithString: item.name)
            nameLabel.font = Palette.caption
            nameLabel.textColor = .secondaryLabelColor
            nameLabel.lineBreakMode = .byTruncatingTail
            let badge = L10n.string(item.isBuiltIn ? "brightness.display_builtin_badge" : "brightness.display_external_badge")
            nameLabel.toolTip = "\(item.name) (\(badge))"
            nameLabel.widthAnchor.constraint(equalToConstant: 86).isActive = true

            let itemSlider = NSSlider(
                value: item.brightness,
                minValue: 0,
                maxValue: 1,
                target: self,
                action: #selector(handleDisplaySliderChanged(_:))
            )
            itemSlider.controlSize = .mini
            itemSlider.isContinuous = true
            itemSlider.isEnabled = item.supportsControl
            itemSlider.setAccessibilityLabel(L10n.format("brightness.display_slider_a11y_format", item.name))

            let pctLabel = NSTextField(
                labelWithString: item.supportsControl ? "\(Int((item.brightness * 100).rounded()))%" : "—"
            )
            pctLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
            pctLabel.textColor = item.supportsControl ? .labelColor : .tertiaryLabelColor
            pctLabel.alignment = .right
            pctLabel.widthAnchor.constraint(equalToConstant: 32).isActive = true

            let rowStack = NSStackView(views: [nameLabel, itemSlider, pctLabel])
            rowStack.orientation = .horizontal
            rowStack.alignment = .centerY
            rowStack.spacing = 6
            rowsContainer.addArrangedSubview(rowStack)
            rowStack.widthAnchor.constraint(equalTo: rowsContainer.widthAnchor, constant: -4).isActive = true

            builtRows.append(
                DrawerRowControls(
                    displayID: item.id,
                    name: item.name,
                    isBuiltIn: item.isBuiltIn,
                    supportsControl: item.supportsControl,
                    rowView: rowStack,
                    slider: itemSlider,
                    valueLabel: pctLabel
                )
            )
        }

        if needsDrawerScrollView {
            let scroll = NSScrollView()
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.drawsBackground = false
            rowsContainer.translatesAutoresizingMaskIntoConstraints = false
            scroll.documentView = rowsContainer
            container.addArrangedSubview(scroll)
            scroll.widthAnchor.constraint(equalTo: container.widthAnchor, constant: -4).isActive = true
            rowsContainer.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true
            let natural = naturalDrawerRowsHeight()
            let cap = maxDrawerListHeight ?? (displayRows.count > 3 ? 72 : natural)
            let scrollHeight = scroll.heightAnchor.constraint(equalToConstant: min(natural, max(36, cap)))
            scrollHeight.isActive = true
            drawerScrollView = scroll
            drawerScrollHeightConstraint = scrollHeight
        } else {
            container.addArrangedSubview(rowsContainer)
            rowsContainer.widthAnchor.constraint(equalTo: container.widthAnchor, constant: -4).isActive = true
            drawerScrollView = nil
            drawerScrollHeightConstraint = nil
        }

        let followSwitch = NSButton(
            checkboxWithTitle: L10n.string("brightness.follow_external"),
            target: self,
            action: #selector(handleFollowExternalToggle(_:))
        )
        followSwitch.controlSize = .mini
        followSwitch.font = Palette.caption
        followSwitch.state = followExternalDisplays ? .on : .off
        followSwitch.setAccessibilityLabel(L10n.string("brightness.follow_external"))
        followSwitch.setAccessibilityHelp(L10n.string("brightness.follow_external_tooltip"))
        followSwitch.toolTip = L10n.string("brightness.follow_external_tooltip")
        container.addArrangedSubview(followSwitch)

        drawerRowControls = builtRows
        followExternalSwitch = followSwitch
        drawerContainer = container
        addArrangedSubview(container)
        container.widthAnchor.constraint(equalTo: widthAnchor, constant: -20).isActive = true
    }

    @objc private func handleDisplaySliderChanged(_ sender: NSSlider) {
        guard let row = drawerRowControls.first(where: { $0.slider === sender }) else { return }
        let clamped = min(1, max(0, sender.doubleValue))
        row.valueLabel.stringValue = "\(Int((clamped * 100).rounded()))%"
        onAdjustDisplayBrightness?(clamped, row.displayID)
    }

    @objc private func handleFollowExternalToggle(_ sender: NSButton) {
        let enabled = sender.state == .on
        followExternalDisplays = enabled
        onToggleFollowExternalDisplays?(enabled)
    }
}

private func isActivationKey(_ event: NSEvent) -> Bool {
    event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 76
        || event.charactersIgnoringModifiers == " "
        || event.charactersIgnoringModifiers == "\r"
}
