import AppIntents
import Foundation
import os

/// AppIntents 运行环境依赖抽象；默认接通 `SwitchManager.shared` 与 `SystemMonitor.shared`，
/// 单测可通过 `withOverride(_:operation:)` 或 `execute(using:)` 注入离线桩，避免真实 Finder 重启或电源断言。
public struct AetherSwitchIntentEnvironment: Sendable {
    public var setKeepAwake: @Sendable (_ enabled: Bool, _ duration: KeepAwakeDuration, _ lowBatteryAutoRelease: Bool) -> KeepAwakeStatus
    public var setKeepAwakeWithLidClose: (@Sendable (_ enabled: Bool, _ duration: KeepAwakeDuration, _ lowBatteryAutoRelease: Bool, _ allowLidClose: Bool) -> KeepAwakeStatus)?
    public var isKeepAwakeActive: @Sendable () -> Bool
    public var isDesktopHidden: @Sendable () -> Bool
    public var setDesktopHidden: @Sendable (_ hidden: Bool) -> Bool
    public var sampleSystemMetrics: @Sendable () -> SystemMetrics
    public var onStateChanged: (@Sendable @MainActor () -> Void)?

    public init(
        setKeepAwake: @escaping @Sendable (_ enabled: Bool, _ duration: KeepAwakeDuration, _ lowBatteryAutoRelease: Bool) -> KeepAwakeStatus,
        setKeepAwakeWithLidClose: (@Sendable (_ enabled: Bool, _ duration: KeepAwakeDuration, _ lowBatteryAutoRelease: Bool, _ allowLidClose: Bool) -> KeepAwakeStatus)? = nil,
        isKeepAwakeActive: @escaping @Sendable () -> Bool,
        isDesktopHidden: @escaping @Sendable () -> Bool,
        setDesktopHidden: @escaping @Sendable (_ hidden: Bool) -> Bool,
        sampleSystemMetrics: @escaping @Sendable () -> SystemMetrics,
        onStateChanged: (@Sendable @MainActor () -> Void)? = nil
    ) {
        self.setKeepAwake = setKeepAwake
        self.setKeepAwakeWithLidClose = setKeepAwakeWithLidClose
        self.isKeepAwakeActive = isKeepAwakeActive
        self.isDesktopHidden = isDesktopHidden
        self.setDesktopHidden = setDesktopHidden
        self.sampleSystemMetrics = sampleSystemMetrics
        self.onStateChanged = onStateChanged
    }

    public static func from(
        switchManager: SwitchManager,
        metricsProvider: @escaping @Sendable () -> SystemMetrics,
        onStateChanged: (@Sendable @MainActor () -> Void)? = nil
    ) -> AetherSwitchIntentEnvironment {
        AetherSwitchIntentEnvironment(
            setKeepAwake: { enabled, duration, lowBatteryAutoRelease in
                _ = switchManager.setKeepAwake(
                    enabled,
                    duration: duration,
                    lowBatteryAutoRelease: lowBatteryAutoRelease
                )
                return switchManager.getKeepAwakeStatus()
            },
            setKeepAwakeWithLidClose: { enabled, duration, lowBatteryAutoRelease, allowLidClose in
                _ = switchManager.setKeepAwake(
                    enabled,
                    duration: duration,
                    lowBatteryAutoRelease: lowBatteryAutoRelease,
                    allowLidClose: allowLidClose
                )
                return switchManager.getKeepAwakeStatus()
            },
            isKeepAwakeActive: { switchManager.isKeepAwakeActive() },
            isDesktopHidden: { switchManager.getCurrentStates().isDesktopHidden },
            setDesktopHidden: { hidden in switchManager.setDesktopHidden(hidden) },
            sampleSystemMetrics: metricsProvider,
            onStateChanged: onStateChanged
        )
    }

    public static var live: AetherSwitchIntentEnvironment {
        from(
            switchManager: .shared,
            metricsProvider: {
                SystemMonitor.shared.sampleIntentSnapshot()
            },
            onStateChanged: { @MainActor in
                AppState.shared.syncFromSwitchManagerForIntent()
            }
        )
    }

    private static let overrideLock = OSAllocatedUnfairLock<AetherSwitchIntentEnvironment?>(initialState: nil)

    public static var current: AetherSwitchIntentEnvironment {
        overrideLock.withLock { $0 } ?? .live
    }

    public static func withOverride<T: Sendable>(
        _ environment: AetherSwitchIntentEnvironment,
        operation: () async throws -> T
    ) async rethrows -> T {
        let previous = overrideLock.withLock { state -> AetherSwitchIntentEnvironment? in
            let existing = state
            state = environment
            return existing
        }
        defer {
            overrideLock.withLock { $0 = previous }
        }
        return try await operation()
    }
}

// MARK: - Keep Awake Duration AppEnum

/// 限时常亮持续时长（与 `KeepAwakeDuration` 1:1 映射）。
public enum KeepAwakeDurationAppEnum: String, AppEnum, CaseIterable, Sendable {
    case indefinite
    case minutes30
    case hours1
    case hours2

    public static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Keep Awake Duration")

    public static let caseDisplayRepresentations: [KeepAwakeDurationAppEnum: DisplayRepresentation] = [
        .indefinite: DisplayRepresentation(title: "Indefinitely"),
        .minutes30: DisplayRepresentation(title: "30 Minutes"),
        .hours1: DisplayRepresentation(title: "1 Hour"),
        .hours2: DisplayRepresentation(title: "2 Hours")
    ]

    public var coreDuration: KeepAwakeDuration {
        switch self {
        case .indefinite: return .indefinite
        case .minutes30: return .minutes30
        case .hours1: return .hours1
        case .hours2: return .hours2
        }
    }

    public init(coreDuration: KeepAwakeDuration) {
        switch coreDuration {
        case .indefinite: self = .indefinite
        case .minutes30: self = .minutes30
        case .hours1: self = .hours1
        case .hours2: self = .hours2
        }
    }

    var summaryLabel: String {
        switch self {
        case .indefinite: return L10n.string("keep_awake.duration.indefinite")
        case .minutes30: return L10n.string("keep_awake.duration.30m")
        case .hours1: return L10n.string("keep_awake.duration.1h")
        case .hours2: return L10n.string("keep_awake.duration.2h")
        }
    }
}

// MARK: - 1. EnableKeepAwakeIntent

/// 开启限时防休眠常亮（交由内核 `IOPMAssertion` 超时与电源事件守护，零应用内轮询）。
public struct EnableKeepAwakeIntent: AppIntent, Sendable {
    public static let title: LocalizedStringResource = "Keep Screen Awake"
    public static let description = IntentDescription("Prevent display sleep with optional duration and low-battery auto-release.")
    public static let openAppWhenRun: Bool = false

    @Parameter(title: "Duration", default: .indefinite)
    public var duration: KeepAwakeDurationAppEnum

    @Parameter(title: "Low-Battery Auto-Release", default: true)
    public var lowBatteryAutoRelease: Bool

    @Parameter(title: "Keep Awake When Lid Closed", default: false)
    public var allowLidClose: Bool

    public init() {}

    public init(
        duration: KeepAwakeDurationAppEnum = .indefinite,
        lowBatteryAutoRelease: Bool = true,
        allowLidClose: Bool = false
    ) {
        self.duration = duration
        self.lowBatteryAutoRelease = lowBatteryAutoRelease
        self.allowLidClose = allowLidClose
    }

    public func execute(using environment: AetherSwitchIntentEnvironment) -> String {
        let status: KeepAwakeStatus
        if let withLidClose = environment.setKeepAwakeWithLidClose {
            status = withLidClose(true, duration.coreDuration, lowBatteryAutoRelease, allowLidClose)
        } else {
            status = environment.setKeepAwake(true, duration.coreDuration, lowBatteryAutoRelease)
        }
        if status.isActive {
            let guardText = L10n.string(status.lowBatteryAutoRelease ? "intent.keep_awake.guard_on" : "intent.keep_awake.guard_off")
            if status.isLidCloseSleepDisabled {
                return L10n.format("intent.keep_awake.success_lid_format", duration.summaryLabel, guardText)
            }
            return L10n.format("intent.keep_awake.success_format", duration.summaryLabel, guardText)
        }
        return L10n.string("intent.keep_awake.failed")
    }

    public func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let env = AetherSwitchIntentEnvironment.current
        let message = execute(using: env)
        await env.onStateChanged?()
        return .result(value: message, dialog: IntentDialog(stringLiteral: message))
    }
}

// MARK: - 2. TogglePresentationModeIntent

/// 切换演示模式：原子联动「隐藏桌面图标 + 防休眠常亮」。
public struct TogglePresentationModeIntent: AppIntent, Sendable {
    public static let title: LocalizedStringResource = "Toggle Presentation Mode"
    public static let description = IntentDescription("Hide desktop icons and enable Keep Awake together; leave empty to toggle.")
    public static let openAppWhenRun: Bool = false

    @Parameter(title: "Enable Presentation Mode")
    public var enabled: Bool?

    public init() {}

    public init(enabled: Bool? = nil) {
        self.enabled = enabled
    }

    public func execute(using environment: AetherSwitchIntentEnvironment) -> String {
        let currentlyActive = environment.isDesktopHidden() && environment.isKeepAwakeActive()
        let targetEnabled = enabled ?? !currentlyActive

        let desktopHidden: Bool
        let keepAwakeActive: Bool
        if targetEnabled {
            let keepStatus = environment.setKeepAwake(true, .indefinite, true)
            keepAwakeActive = keepStatus.isActive
            desktopHidden = environment.setDesktopHidden(true)
        } else {
            desktopHidden = environment.setDesktopHidden(false)
            let keepStatus = environment.setKeepAwake(false, .indefinite, true)
            keepAwakeActive = keepStatus.isActive
        }

        let stateOn = L10n.string("intent.state.on")
        let stateOff = L10n.string("intent.state.off")
        let stateRestored = L10n.string("intent.state.restored")
        let stateReleased = L10n.string("intent.state.released")

        if targetEnabled {
            if desktopHidden && keepAwakeActive {
                return L10n.string("intent.presentation.enabled")
            }
            return L10n.format(
                "intent.presentation.partial_format",
                desktopHidden ? stateOn : stateOff,
                keepAwakeActive ? stateOn : stateOff
            )
        } else {
            if !desktopHidden && !keepAwakeActive {
                return L10n.string("intent.presentation.disabled")
            }
            return L10n.format(
                "intent.presentation.disable_partial_format",
                desktopHidden ? stateOn : stateRestored,
                keepAwakeActive ? stateOn : stateReleased
            )
        }
    }

    public func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let env = AetherSwitchIntentEnvironment.current
        let message = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = self.execute(using: env)
                continuation.resume(returning: result)
            }
        }
        await env.onStateChanged?()
        return .result(value: message, dialog: IntentDialog(stringLiteral: message))
    }
}

// MARK: - 3. GetSystemSnapshotIntent

/// 读取当前系统状态快照并返回结构化摘要文本，供快捷指令与 Spotlight 流转。
public struct GetSystemSnapshotIntent: AppIntent, Sendable {
    public static let title: LocalizedStringResource = "Get System Snapshot"
    public static let description = IntentDescription("Sample CPU, GPU, memory, disk, network, and thermal status as a summary.")
    public static let openAppWhenRun: Bool = false

    public init() {}

    public static func formatSummary(_ metrics: SystemMetrics) -> String {
        var segments: [String] = []
        segments.append(String(format: "CPU: %.1f%%", metrics.cpuUsage))
        if metrics.gpuAvailable {
            segments.append(String(format: "GPU: %.1f%%", metrics.gpuUsage))
        }
        segments.append(String(format: "RAM: %d%% (%.1f/%.1f GB)", metrics.ramPercent, metrics.ramUsedGB, metrics.ramTotalGB))
        segments.append(String(format: "Disk: %d%% (%.0f/%.0f GB)", metrics.diskPercent, metrics.diskUsedGB, metrics.diskTotalGB))
        segments.append("Net: ↓\(metrics.downloadSpeedFormatted)/s ↑\(metrics.uploadSpeedFormatted)/s")
        if let temp = metrics.cpuTemperature, temp.isFinite {
            let localizedThermal = L10n.localizeCoreStatus(metrics.thermalStateLevel)
            segments.append(String(format: "Temp: %.0f°C (%@)", temp.rounded(), localizedThermal))
        }
        if metrics.battery.available, let pct = metrics.battery.percentage {
            let powerSuffix = metrics.battery.charging ? L10n.string("intent.snapshot.charging") : ""
            segments.append("Battery: \(pct)%\(powerSuffix)")
        }
        return segments.joined(separator: " | ")
    }

    public func execute(using environment: AetherSwitchIntentEnvironment) -> String {
        let metrics = environment.sampleSystemMetrics()
        return Self.formatSummary(metrics)
    }

    public func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let env = AetherSwitchIntentEnvironment.current
        let summary = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: self.execute(using: env))
            }
        }
        return .result(value: summary, dialog: IntentDialog(stringLiteral: summary))
    }
}

// MARK: - AppShortcutsProvider

/// 向 macOS 快捷指令与 Spotlight 注册 AetherSwitch 原生快捷操作。
public struct AetherSwitchShortcuts: AppShortcutsProvider {
    public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: EnableKeepAwakeIntent(),
            phrases: [
                "Keep screen awake with \(.applicationName)",
                "Enable Keep Awake in \(.applicationName)"
            ],
            shortTitle: "Keep Screen Awake",
            systemImageName: "cup.and.saucer.fill"
        )
        AppShortcut(
            intent: TogglePresentationModeIntent(),
            phrases: [
                "Toggle presentation mode in \(.applicationName)",
                "Presentation mode in \(.applicationName)"
            ],
            shortTitle: "Toggle Presentation Mode",
            systemImageName: "rectangle.on.rectangle.angled"
        )
        AppShortcut(
            intent: GetSystemSnapshotIntent(),
            phrases: [
                "Get system snapshot from \(.applicationName)",
                "System snapshot in \(.applicationName)"
            ],
            shortTitle: "System Snapshot",
            systemImageName: "gauge.with.dots.needle.67percent"
        )
    }
}
