import Foundation
import IOKit.pwr_mgt
import IOKit.ps
import AppKit

/// 常亮持续时长选项；非 `.indefinite` 时交由内核 `IOPMAssertion` 超时自动释放，应用内零轮询定时器。
public enum KeepAwakeDuration: Int, CaseIterable, Sendable {
    case indefinite = 0
    case minutes30 = 1800
    case hours1 = 3600
    case hours2 = 7200
}

/// 常亮最近一次释放原因
public enum KeepAwakeReleaseReason: String, Sendable {
    case manual
    case timeout
    case lowBattery
}

/// 常亮守护状态快照
public struct KeepAwakeStatus: Equatable, Sendable {
    public var isActive: Bool
    public var duration: KeepAwakeDuration
    public var expiresAt: Date?
    public var lowBatteryAutoRelease: Bool
    public var lowBatteryThreshold: Int
    public var lastReleaseReason: KeepAwakeReleaseReason?
    public var allowLidClose: Bool
    public var isLidCloseSleepDisabled: Bool
    public var supportsLidClose: Bool
    public var lidCloseHelperStatus: LidCloseHelperStatus
    public var lidCloseError: LidCloseSleepError?

    public init(
        isActive: Bool = false,
        duration: KeepAwakeDuration = .indefinite,
        expiresAt: Date? = nil,
        lowBatteryAutoRelease: Bool = true,
        lowBatteryThreshold: Int = 20,
        lastReleaseReason: KeepAwakeReleaseReason? = nil,
        allowLidClose: Bool = false,
        isLidCloseSleepDisabled: Bool = false,
        supportsLidClose: Bool = false,
        lidCloseHelperStatus: LidCloseHelperStatus = .unsupported,
        lidCloseError: LidCloseSleepError? = nil
    ) {
        self.isActive = isActive
        self.duration = duration
        self.expiresAt = expiresAt
        self.lowBatteryAutoRelease = lowBatteryAutoRelease
        self.lowBatteryThreshold = lowBatteryThreshold
        self.lastReleaseReason = lastReleaseReason
        self.allowLidClose = allowLidClose
        self.isLidCloseSleepDisabled = isLidCloseSleepDisabled
        self.supportsLidClose = supportsLidClose
        self.lidCloseHelperStatus = lidCloseHelperStatus
        self.lidCloseError = lidCloseError
    }
}

/// 快捷开关状态快照
public struct SwitchStates: Sendable {
    public var isKeepAwakeActive: Bool = false
    public var isDesktopHidden: Bool = false
    public var isHiddenFilesVisible: Bool = false
    public var isDarkModeActive: Bool = false

    public init() {}
}

/// 电源断言控制抽象；支持单测离线注入，不触碰宿主机电源断言。
protocol KeepAwakeAssertionControlling: Sendable {
    func createAssertion(type: String, name: String, timeout: TimeInterval?) -> IOPMAssertionID?
    func releaseAssertion(_ id: IOPMAssertionID)
}

struct SystemKeepAwakeAssertionControl: KeepAwakeAssertionControlling {
    func createAssertion(type: String, name: String, timeout: TimeInterval?) -> IOPMAssertionID? {
        var assertion: IOPMAssertionID = 0
        let timeoutSeconds: CFTimeInterval = timeout ?? 0
        let timeoutAction: CFString? = timeout != nil ? (kIOPMAssertionTimeoutActionRelease as CFString) : nil
        let result = IOPMAssertionCreateWithDescription(
            type as CFString,
            name as CFString,
            nil,
            nil,
            nil,
            timeoutSeconds,
            timeoutAction,
            &assertion
        )
        return result == kIOReturnSuccess ? assertion : nil
    }

    func releaseAssertion(_ id: IOPMAssertionID) {
        IOPMAssertionRelease(id)
    }
}

/// 系统电源状态快照（用于低电量自动释放常亮）。
struct PowerSourceState: Equatable, Sendable {
    let isOnBattery: Bool
    let batteryPercentage: Int?
}

/// 电源变更事件监听抽象；默认基于 `IOPSNotificationCreateRunLoopSource`（零轮询）。
protocol PowerSourceMonitoring: Sendable {
    func currentPowerState() -> PowerSourceState
    func startObserving(_ onChange: @escaping @Sendable (PowerSourceState) -> Void)
    func stopObserving()
}

final class SystemPowerSourceMonitor: PowerSourceMonitoring, @unchecked Sendable {
    private final class CallbackBox: @unchecked Sendable {
        let onNotify: @Sendable () -> Void
        init(onNotify: @escaping @Sendable () -> Void) {
            self.onNotify = onNotify
        }
    }

    private final class SourceBox: @unchecked Sendable {
        let source: CFRunLoopSource
        init(_ source: CFRunLoopSource) {
            self.source = source
        }
    }

    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var runLoopSource: SourceBox?
    private var callbackBox: CallbackBox?

    deinit {
        stopObserving()
    }

    private static func performOnMain(_ block: @escaping @Sendable () -> Void) {
        if Thread.isMainThread {
            block()
        } else {
            DispatchQueue.main.async(execute: block)
        }
    }

    static func readSystemPowerState() -> PowerSourceState {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else {
            return PowerSourceState(isOnBattery: false, batteryPercentage: nil)
        }
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
            let isOnBattery = (description[kIOPSPowerSourceStateKey] as? String) == kIOPSBatteryPowerValue
            let percentage: Int?
            if let current = description[kIOPSCurrentCapacityKey] as? Int,
               let maximum = description[kIOPSMaxCapacityKey] as? Int,
               maximum > 0 {
                percentage = min(100, max(0, Int(Double(current) / Double(maximum) * 100)))
            } else {
                percentage = nil
            }
            return PowerSourceState(isOnBattery: isOnBattery, batteryPercentage: percentage)
        }
        return PowerSourceState(isOnBattery: false, batteryPercentage: nil)
    }

    func currentPowerState() -> PowerSourceState {
        Self.readSystemPowerState()
    }

    func startObserving(_ onChange: @escaping @Sendable (PowerSourceState) -> Void) {
        lock.lock()
        generation &+= 1
        let targetGeneration = generation
        let oldSource = runLoopSource
        let oldBox = callbackBox
        runLoopSource = nil
        callbackBox = nil
        lock.unlock()

        let box = CallbackBox {
            onChange(Self.readSystemPowerState())
        }
        let context = Unmanaged.passUnretained(box).toOpaque()
        guard let cfSource = IOPSNotificationCreateRunLoopSource({ rawContext in
            guard let rawContext else { return }
            let callbackBox = Unmanaged<CallbackBox>.fromOpaque(rawContext).takeUnretainedValue()
            callbackBox.onNotify()
        }, context)?.takeRetainedValue() else {
            if oldSource != nil || oldBox != nil {
                Self.performOnMain {
                    if let oldSource {
                        CFRunLoopRemoveSource(CFRunLoopGetMain(), oldSource.source, .commonModes)
                        CFRunLoopSourceInvalidate(oldSource.source)
                    }
                    _ = oldBox
                }
            }
            return
        }
        let sourceBox = SourceBox(cfSource)

        Self.performOnMain { [weak self] in
            if let oldSource {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), oldSource.source, .commonModes)
                CFRunLoopSourceInvalidate(oldSource.source)
            }
            _ = oldBox

            guard let self else {
                CFRunLoopSourceInvalidate(sourceBox.source)
                _ = box
                return
            }

            self.lock.lock()
            let stillCurrent = (self.generation == targetGeneration)
            if stillCurrent {
                self.callbackBox = box
                self.runLoopSource = sourceBox
            }
            self.lock.unlock()

            if stillCurrent {
                CFRunLoopAddSource(CFRunLoopGetMain(), sourceBox.source, .commonModes)
            } else {
                CFRunLoopSourceInvalidate(sourceBox.source)
                _ = box
            }
        }
    }

    func stopObserving() {
        lock.lock()
        generation &+= 1
        let source = runLoopSource
        let box = callbackBox
        runLoopSource = nil
        callbackBox = nil
        lock.unlock()

        guard source != nil || box != nil else { return }
        Self.performOnMain {
            if let source {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source.source, .commonModes)
                CFRunLoopSourceInvalidate(source.source)
            }
            _ = box
        }
    }
}

/// 对 Finder 偏好与重启的访问；抽成接口，使“重启期间不得阻塞状态查询”可以被测试。
protocol FinderControlling: Sendable {
    func isDesktopHidden() -> Bool
    func isHiddenFilesVisible() -> Bool
    func currentStates() -> (desktopHidden: Bool, hiddenFilesVisible: Bool)
    func write(_ key: String, value: Bool) -> Bool
    func restart()
    func restartWithStatus() -> Bool
}

extension FinderControlling {
    func currentStates() -> (desktopHidden: Bool, hiddenFilesVisible: Bool) {
        (isDesktopHidden(), isHiddenFilesVisible())
    }
    func restartWithStatus() -> Bool {
        restart()
        return true
    }
}

struct SystemFinderControl: FinderControlling {
    private var domain: CFString { "com.apple.finder" as CFString }
    func isDesktopHidden() -> Bool {
        guard let value = CFPreferencesCopyAppValue("CreateDesktop" as CFString, domain) as? NSNumber else { return false }
        return !value.boolValue
    }
    func isHiddenFilesVisible() -> Bool {
        (CFPreferencesCopyAppValue("AppleShowAllFiles" as CFString, domain) as? NSNumber)?.boolValue ?? false
    }
    func currentStates() -> (desktopHidden: Bool, hiddenFilesVisible: Bool) {
        let desktopHidden = (CFPreferencesCopyAppValue("CreateDesktop" as CFString, domain) as? NSNumber).map { !$0.boolValue } ?? false
        let hiddenFiles = (CFPreferencesCopyAppValue("AppleShowAllFiles" as CFString, domain) as? NSNumber)?.boolValue ?? false
        return (desktopHidden, hiddenFiles)
    }
    func write(_ key: String, value: Bool) -> Bool {
        CFPreferencesSetAppValue(key as CFString, value as CFBoolean, domain)
        guard CFPreferencesAppSynchronize(domain) else { return false }
        return (CFPreferencesCopyAppValue(key as CFString, domain) as? NSNumber)?.boolValue == value
    }
    func restart() {
        _ = restartWithStatus()
    }
    func restartWithStatus() -> Bool {
        let killTask = Process()
        killTask.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        killTask.arguments = ["Finder"]
        killTask.standardInput = FileHandle.nullDevice
        killTask.standardOutput = FileHandle.nullDevice
        killTask.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        killTask.terminationHandler = { _ in
            done.signal()
        }
        do {
            try killTask.run()
            if done.wait(timeout: .now() + 3.0) == .timedOut {
                killTask.terminate()
                if done.wait(timeout: .now() + 0.1) == .timedOut, killTask.isRunning {
                    kill(killTask.processIdentifier, SIGKILL)
                    _ = done.wait(timeout: .now() + 0.5)
                }
                return false
            }
            return killTask.terminationStatus == 0
        } catch {
            return false
        }
    }
}

/// 系统深色模式查询与切换协议；默认使用短生命周期 `/usr/bin/osascript` 子进程，
/// 避免非线程安全的 `NSAppleScript` 污染主进程常驻物理内存。
protocol DarkModeControlling: Sendable {
    func isDarkModeActive() -> Bool
    func setDarkMode(_ enabled: Bool) -> Bool
}

struct SystemDarkModeControl: DarkModeControlling {
    let executablePath: String
    private let argumentsBuilder: @Sendable (Bool) -> [String]
    private let timeout: TimeInterval
    private let isDarkReader: @Sendable () -> Bool
    private let commandObserver: (@Sendable (String, [String]) -> Void)?

    init(
        executablePath: String = "/usr/bin/osascript",
        argumentsBuilder: @escaping @Sendable (Bool) -> [String] = { enabled in
            ["-e", "tell application \"System Events\" to tell appearance preferences to set dark mode to \(enabled ? "true" : "false")"]
        },
        timeout: TimeInterval = 5.0,
        isDarkReader: @escaping @Sendable () -> Bool = SystemDarkModeControl.readAppearanceFromPreferences,
        commandObserver: (@Sendable (String, [String]) -> Void)? = nil
    ) {
        self.executablePath = executablePath
        self.argumentsBuilder = argumentsBuilder
        self.timeout = max(0.05, timeout)
        self.isDarkReader = isDarkReader
        self.commandObserver = commandObserver
    }

    static func readAppearanceFromPreferences() -> Bool {
        (CFPreferencesCopyAppValue("AppleInterfaceStyle" as CFString, kCFPreferencesAnyApplication) as? String) == "Dark"
    }

    func isDarkModeActive() -> Bool {
        isDarkReader()
    }

    func setDarkMode(_ enabled: Bool) -> Bool {
        let arguments = argumentsBuilder(enabled)
        commandObserver?(executablePath, arguments)

        let task = Process()
        task.executableURL = URL(fileURLWithPath: executablePath)
        task.arguments = arguments
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice

        let done = DispatchSemaphore(value: 0)
        task.terminationHandler = { _ in
            done.signal()
        }

        do {
            try task.run()
            if done.wait(timeout: .now() + timeout) == .timedOut {
                task.terminate()
                if done.wait(timeout: .now() + 0.1) == .timedOut, task.isRunning {
                    kill(task.processIdentifier, SIGKILL)
                    _ = done.wait(timeout: .now() + 0.5)
                }
                return false
            }
            return task.terminationStatus == 0
        } catch {
            return false
        }
    }
}

/// 4 大核心快捷开关管理器
public final class SwitchManager: @unchecked Sendable {
    public static let shared = SwitchManager()

    private var keepAwakeAssertionID: IOPMAssertionID = 0
    private var keepAwakeDuration: KeepAwakeDuration = .indefinite
    private var keepAwakeExpiresAt: Date?
    private var keepAwakeDeadlineMonotonic: TimeInterval?
    private var lowBatteryAutoRelease: Bool = true
    private var lowBatteryThreshold: Int = 20
    private var allowLidClose: Bool = false
    private var isLidCloseSleepDisabled: Bool = false
    private var lastLidCloseError: LidCloseSleepError?
    private var keepAwakeSessionGeneration: UInt64 = 0
    private var lastKeepAwakeReleaseReason: KeepAwakeReleaseReason?
    private var expiryWorkItem: DispatchWorkItem?
    private var expiryTimerID: UUID?
    private var _onKeepAwakeStatusChange: (@Sendable (KeepAwakeStatus) -> Void)?
    /// 只保护常亮断言的状态，持有时间极短。
    private let lock = NSRecursiveLock()
    /// 串行化合盖防休眠 XPC 调用，绝不与 `lock` 嵌套持有。
    private let lidCloseLock = NSLock()
    /// 串行化 Finder 开关。重启 Finder 最多要等 3 秒，必须与 `lock` 分开：
    /// 否则主线程查询状态（任何开关的点击都会查询）会被这段等待阻塞。
    private let finderLock = NSLock()
    private let darkModeLock = NSLock()
    static let keepAwakePreferenceKey = "keepAwakeEnabled"
    static let keepAwakeAutoReleasePreferenceKey = "keepAwakeAutoReleaseLowBattery"
    static let keepAwakeAllowLidClosePreferenceKey = "keepAwakeAllowLidClose"
    private let defaults: UserDefaults
    private let finder: any FinderControlling
    private let darkMode: any DarkModeControlling
    private let assertionControl: any KeepAwakeAssertionControlling
    private let powerSourceMonitor: any PowerSourceMonitoring
    private var lidCloseController: any LidCloseSleepControlling
    private let nowProvider: @Sendable () -> Date
    private let monotonicNowProvider: @Sendable () -> TimeInterval
    private let scheduleExpiryCallback: Bool

    init(
        defaults: UserDefaults = .standard,
        finder: any FinderControlling = SystemFinderControl(),
        darkMode: any DarkModeControlling = SystemDarkModeControl(),
        assertionControl: any KeepAwakeAssertionControlling = SystemKeepAwakeAssertionControl(),
        powerSourceMonitor: any PowerSourceMonitoring = SystemPowerSourceMonitor(),
        lidCloseController: any LidCloseSleepControlling = SystemLidCloseSleepController(),
        now: (@Sendable () -> Date)? = nil,
        monotonicNow: (@Sendable () -> TimeInterval)? = nil,
        scheduleExpiryCallback: Bool = true
    ) {
        self.defaults = defaults
        self.finder = finder
        self.darkMode = darkMode
        self.assertionControl = assertionControl
        self.powerSourceMonitor = powerSourceMonitor
        self.lidCloseController = lidCloseController
        let resolvedNow = now ?? Date.init
        self.nowProvider = resolvedNow
        // 生产路径使用单调 `systemUptime` 对齐内核 `IOPMAssertion` 超时，免疫 NTP/墙钟跳变；
        // 测试若仅注入自定义 `now` 时钟，则跟随该注入时钟推进，保障离线时钟测试确定性。
        if let monotonicNow {
            self.monotonicNowProvider = monotonicNow
        } else if let now {
            self.monotonicNowProvider = { now().timeIntervalSinceReferenceDate }
        } else {
            self.monotonicNowProvider = { ProcessInfo.processInfo.systemUptime }
        }
        self.scheduleExpiryCallback = scheduleExpiryCallback
        self.lowBatteryAutoRelease = (defaults.object(forKey: Self.keepAwakeAutoReleasePreferenceKey) as? Bool) ?? true
        self.allowLidClose = (defaults.object(forKey: Self.keepAwakeAllowLidClosePreferenceKey) as? Bool) ?? false
        self.lidCloseController.onUnexpectedDisconnect = { [weak self] in
            self?.handleUnexpectedLidCloseDisconnect()
        }
    }

    deinit {
        releaseKeepAwake()
    }

    /// 常亮状态变更回调（包括手动切换、定时到期与低电量自动释放）。
    public var onKeepAwakeStatusChange: (@Sendable (KeepAwakeStatus) -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _onKeepAwakeStatusChange
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            _onKeepAwakeStatusChange = newValue
        }
    }

    /// 当前常亮守护状态快照；若定时已到期会自动清理本地句柄并通知变更。
    public var keepAwakeStatus: KeepAwakeStatus {
        getKeepAwakeStatus()
    }

    public func getKeepAwakeStatus() -> KeepAwakeStatus {
        let syncResult: (expired: Bool, needsRestoreLidClose: Bool, status: KeepAwakeStatus, callback: (@Sendable (KeepAwakeStatus) -> Void)?)
        lock.lock()
        syncResult = syncExpiryIfNeededLocked()
        lock.unlock()
        if syncResult.needsRestoreLidClose {
            restoreLidCloseSleep()
        }
        if syncResult.expired {
            let finalStatus = snapshotKeepAwakeStatus()
            syncResult.callback?(finalStatus)
            return finalStatus
        }
        return syncResult.status
    }

    // MARK: - 状态刷新查询

    public func isKeepAwakeActive() -> Bool {
        getKeepAwakeStatus().isActive
    }

    public func isDarkModeActive() -> Bool {
        darkMode.isDarkModeActive()
    }

    public func getCurrentStates() -> SwitchStates {
        var s = SwitchStates()
        s.isKeepAwakeActive = isKeepAwakeActive()
        let finderStates = finder.currentStates()
        s.isDesktopHidden = finderStates.desktopHidden
        s.isHiddenFilesVisible = finderStates.hiddenFilesVisible
        s.isDarkModeActive = isDarkModeActive()
        return s
    }

    // MARK: - 1. 保持屏幕常亮 (Keep Screen Awake)

    public func toggleKeepAwake() -> Bool {
        if isKeepAwakeActive() {
            return setKeepAwake(false)
        } else {
            lock.lock()
            let currentLowBattery = lowBatteryAutoRelease
            let currentThreshold = lowBatteryThreshold
            let currentAllowLidClose = allowLidClose
            lock.unlock()
            return setKeepAwake(
                true,
                duration: .indefinite,
                lowBatteryAutoRelease: currentLowBattery,
                lowBatteryThreshold: currentThreshold,
                allowLidClose: currentAllowLidClose
            )
        }
    }

    @discardableResult
    public func setKeepAwake(_ enabled: Bool) -> Bool {
        setKeepAwake(enabled, duration: .indefinite, lowBatteryAutoRelease: true, lowBatteryThreshold: 20, allowLidClose: nil)
    }

    @discardableResult
    public func setKeepAwake(
        _ enabled: Bool,
        duration: KeepAwakeDuration,
        lowBatteryAutoRelease: Bool = true,
        lowBatteryThreshold: Int = 20,
        allowLidClose: Bool? = nil
    ) -> Bool {
        setKeepAwakeInternal(
            enabled,
            duration: duration,
            timeoutOverride: nil,
            lowBatteryAutoRelease: lowBatteryAutoRelease,
            lowBatteryThreshold: lowBatteryThreshold,
            allowLidClose: allowLidClose,
            autoRegisterHelper: true
        )
    }

    @discardableResult
    func setTimedKeepAwakeForTesting(
        duration: KeepAwakeDuration,
        timeoutOverride: TimeInterval,
        lowBatteryAutoRelease: Bool = true,
        lowBatteryThreshold: Int = 20,
        allowLidClose: Bool? = nil
    ) -> Bool {
        setKeepAwakeInternal(
            true,
            duration: duration,
            timeoutOverride: timeoutOverride,
            lowBatteryAutoRelease: lowBatteryAutoRelease,
            lowBatteryThreshold: lowBatteryThreshold,
            allowLidClose: allowLidClose,
            autoRegisterHelper: true
        )
    }

    @discardableResult
    private func setKeepAwakeInternal(
        _ enabled: Bool,
        duration: KeepAwakeDuration,
        timeoutOverride: TimeInterval?,
        lowBatteryAutoRelease: Bool,
        lowBatteryThreshold: Int,
        allowLidClose: Bool?,
        autoRegisterHelper: Bool
    ) -> Bool {
        let clampedThreshold = min(100, max(1, lowBatteryThreshold))
        let notification: (status: KeepAwakeStatus, callback: (@Sendable (KeepAwakeStatus) -> Void)?)?
        let isActiveResult: Bool
        var needsRestoreLidClose = false
        var activateLidCloseGeneration: UInt64?

        lock.lock()
        let resolvedAllowLidClose = allowLidClose ?? self.allowLidClose
        self.allowLidClose = resolvedAllowLidClose
        defaults.set(resolvedAllowLidClose, forKey: Self.keepAwakeAllowLidClosePreferenceKey)

        if !enabled {
            needsRestoreLidClose = cleanupKeepAwakeResourcesLocked()
            keepAwakeDuration = duration
            self.lowBatteryAutoRelease = lowBatteryAutoRelease
            self.lowBatteryThreshold = clampedThreshold
            lastKeepAwakeReleaseReason = .manual
            lastLidCloseError = nil
            defaults.set(lowBatteryAutoRelease, forKey: Self.keepAwakeAutoReleasePreferenceKey)
            saveKeepAwake(false)
            notification = (snapshotKeepAwakeStatusLocked(), _onKeepAwakeStatusChange)
            isActiveResult = false
        } else {
            needsRestoreLidClose = cleanupKeepAwakeResourcesLocked()
            if lowBatteryAutoRelease,
               isLowBatteryTriggered(powerSourceMonitor.currentPowerState(), threshold: clampedThreshold) {
                keepAwakeDuration = duration
                self.lowBatteryAutoRelease = lowBatteryAutoRelease
                self.lowBatteryThreshold = clampedThreshold
                lastKeepAwakeReleaseReason = .lowBattery
                lastLidCloseError = nil
                defaults.set(lowBatteryAutoRelease, forKey: Self.keepAwakeAutoReleasePreferenceKey)
                saveKeepAwake(false)
                notification = (snapshotKeepAwakeStatusLocked(), _onKeepAwakeStatusChange)
                isActiveResult = false
            } else {
                let timeout: TimeInterval? = timeoutOverride ?? (duration == .indefinite ? nil : TimeInterval(duration.rawValue))
                if let assertionID = assertionControl.createAssertion(
                    type: kIOPMAssertionTypePreventUserIdleDisplaySleep,
                    name: "AetherSwitch Keep Awake",
                    timeout: timeout
                ) {
                    keepAwakeSessionGeneration &+= 1
                    let sessionGen = keepAwakeSessionGeneration
                    keepAwakeAssertionID = assertionID
                    keepAwakeDuration = duration
                    keepAwakeDeadlineMonotonic = timeout.map { monotonicNowProvider() + $0 }
                    keepAwakeExpiresAt = timeout.map { nowProvider().addingTimeInterval($0) }
                    self.lowBatteryAutoRelease = lowBatteryAutoRelease
                    self.lowBatteryThreshold = clampedThreshold
                    lastKeepAwakeReleaseReason = nil
                    lastLidCloseError = nil
                    defaults.set(lowBatteryAutoRelease, forKey: Self.keepAwakeAutoReleasePreferenceKey)
                    saveKeepAwake(duration == .indefinite && timeoutOverride == nil)

                    if lowBatteryAutoRelease {
                        powerSourceMonitor.startObserving { [weak self] powerState in
                            self?.handlePowerSourceChange(powerState)
                        }
                    }
                    if scheduleExpiryCallback, let timeout, timeout > 0 {
                        scheduleExpiryTimerLocked(after: timeout)
                    }
                    if resolvedAllowLidClose && lidCloseController.supportsLidClose {
                        activateLidCloseGeneration = sessionGen
                    }

                    notification = (snapshotKeepAwakeStatusLocked(), _onKeepAwakeStatusChange)
                    isActiveResult = true
                } else {
                    keepAwakeDuration = duration
                    self.lowBatteryAutoRelease = lowBatteryAutoRelease
                    self.lowBatteryThreshold = clampedThreshold
                    defaults.set(lowBatteryAutoRelease, forKey: Self.keepAwakeAutoReleasePreferenceKey)
                    saveKeepAwake(false)
                    notification = (snapshotKeepAwakeStatusLocked(), _onKeepAwakeStatusChange)
                    isActiveResult = false
                }
            }
        }
        lock.unlock()

        if let sessionGen = activateLidCloseGeneration {
            // 若此前已是合盖防休眠状态且本次继续要求开启，先复用/重确认，避免多余闪烁；
            // 若本次激活失败且先前已处于禁用休眠态，立即兜底恢复，绝不遗留 SleepDisabled=1。
            applyLidCloseActivation(forGeneration: sessionGen, autoRegisterHelper: autoRegisterHelper)
            let updated = snapshotKeepAwakeStatus()
            if needsRestoreLidClose && !updated.isLidCloseSleepDisabled {
                restoreLidCloseSleep()
            }
            notification?.callback?(snapshotKeepAwakeStatus())
            return isActiveResult
        }

        if needsRestoreLidClose {
            restoreLidCloseSleep()
        }

        if let notification {
            notification.callback?(snapshotKeepAwakeStatus())
        }
        return isActiveResult
    }

    public func updateKeepAwakeLowBatteryGuard(_ enabled: Bool, threshold: Int? = nil) {
        let callback: (@Sendable (KeepAwakeStatus) -> Void)?
        var needsRestoreLidClose = false
        lock.lock()
        lowBatteryAutoRelease = enabled
        if let threshold {
            lowBatteryThreshold = min(100, max(1, threshold))
        }
        defaults.set(enabled, forKey: Self.keepAwakeAutoReleasePreferenceKey)
        defaults.synchronize()
        if keepAwakeAssertionID != 0 {
            if enabled {
                if isLowBatteryTriggered(powerSourceMonitor.currentPowerState(), threshold: lowBatteryThreshold) {
                    needsRestoreLidClose = cleanupKeepAwakeResourcesLocked()
                    lastKeepAwakeReleaseReason = .lowBattery
                    saveKeepAwake(false)
                } else {
                    powerSourceMonitor.startObserving { [weak self] powerState in
                        self?.handlePowerSourceChange(powerState)
                    }
                }
            } else {
                powerSourceMonitor.stopObserving()
            }
        }
        callback = _onKeepAwakeStatusChange
        lock.unlock()

        if needsRestoreLidClose {
            restoreLidCloseSleep()
        }
        callback?(snapshotKeepAwakeStatus())
    }

    /// 切换「合盖时保持唤醒」选项；若常亮当前已开启则立即生效或恢复，并在首次开启时自动注册特权助手。
    @discardableResult
    public func updateKeepAwakeAllowLidClose(_ enabled: Bool) -> KeepAwakeStatus {
        let callback: (@Sendable (KeepAwakeStatus) -> Void)?
        var sessionGenToActivate: UInt64?
        var shouldRegisterOnly = false
        var needsRestoreLidClose = false

        lock.lock()
        allowLidClose = enabled
        lastLidCloseError = nil
        defaults.set(enabled, forKey: Self.keepAwakeAllowLidClosePreferenceKey)
        defaults.synchronize()

        if enabled {
            if !lidCloseController.supportsLidClose {
                lastLidCloseError = .unsupported
            } else if keepAwakeAssertionID != 0 {
                sessionGenToActivate = keepAwakeSessionGeneration
            } else {
                shouldRegisterOnly = true
            }
        } else if isLidCloseSleepDisabled {
            isLidCloseSleepDisabled = false
            needsRestoreLidClose = true
        }
        callback = _onKeepAwakeStatusChange
        lock.unlock()

        if let sessionGenToActivate {
            applyLidCloseActivation(forGeneration: sessionGenToActivate, autoRegisterHelper: true)
        } else if shouldRegisterOnly {
            let status = lidCloseController.helperStatus
            if status == .notRegistered {
                switch lidCloseController.registerHelper() {
                case .success(let registeredStatus):
                    lock.lock()
                    lastLidCloseError = (registeredStatus == .requiresApproval) ? .requiresApproval : nil
                    lock.unlock()
                case .failure(let error):
                    lock.lock()
                    lastLidCloseError = error
                    lock.unlock()
                }
            } else if status == .requiresApproval {
                lock.lock()
                lastLidCloseError = .requiresApproval
                lock.unlock()
            }
        } else if needsRestoreLidClose {
            restoreLidCloseSleep()
        }

        let snapshot = snapshotKeepAwakeStatus()
        callback?(snapshot)
        return snapshot
    }

    /// 应用回到前台或弹窗打开时刷新特权助手授权状态；若用户刚在系统设置批准且常亮+合盖已开启，则自动激活。
    @discardableResult
    public func refreshLidCloseHelperStatus() -> KeepAwakeStatus {
        let callback: (@Sendable (KeepAwakeStatus) -> Void)?
        var sessionGenToActivate: UInt64?

        lock.lock()
        let currentHelperStatus = lidCloseController.helperStatus
        if currentHelperStatus == .enabled {
            if lastLidCloseError == .requiresApproval {
                lastLidCloseError = nil
            }
            if keepAwakeAssertionID != 0 && allowLidClose && !isLidCloseSleepDisabled {
                sessionGenToActivate = keepAwakeSessionGeneration
            }
        }
        callback = _onKeepAwakeStatusChange
        lock.unlock()

        if let sessionGenToActivate {
            applyLidCloseActivation(forGeneration: sessionGenToActivate, autoRegisterHelper: false)
        }

        let snapshot = snapshotKeepAwakeStatus()
        callback?(snapshot)
        return snapshot
    }

    public func openLidCloseHelperApprovalSettings() {
        lidCloseController.openApprovalSettings()
    }

    /// Recreate the process-owned assertion at launch. Releasing it on exit must
    /// preserve the user's preference, while an explicit switch-off saves false.
    @discardableResult
    func restoreKeepAwakePreference() -> Bool {
        lock.lock()
        guard defaults.bool(forKey: Self.keepAwakePreferenceKey) else {
            lock.unlock()
            return true
        }
        if keepAwakeAssertionID != 0 {
            lock.unlock()
            return true
        }
        let persistedLowBattery = (defaults.object(forKey: Self.keepAwakeAutoReleasePreferenceKey) as? Bool) ?? true
        let persistedThreshold = lowBatteryThreshold
        let persistedAllowLidClose = (defaults.object(forKey: Self.keepAwakeAllowLidClosePreferenceKey) as? Bool) ?? false
        lock.unlock()
        // 启动恢复不主动触发首次注册提示，仅在助手已批准时无缝恢复合盖防休眠。
        return setKeepAwakeInternal(
            true,
            duration: .indefinite,
            timeoutOverride: nil,
            lowBatteryAutoRelease: persistedLowBattery,
            lowBatteryThreshold: persistedThreshold,
            allowLidClose: persistedAllowLidClose,
            autoRegisterHelper: false
        )
    }

    private func applyLidCloseActivation(forGeneration generation: UInt64, autoRegisterHelper: Bool) {
        lidCloseLock.lock()
        defer { lidCloseLock.unlock() }

        var helperStatus = lidCloseController.helperStatus
        if helperStatus == .notRegistered && autoRegisterHelper {
            switch lidCloseController.registerHelper() {
            case .success(let updated):
                helperStatus = updated
            case .failure(let error):
                lock.lock()
                if keepAwakeSessionGeneration == generation {
                    isLidCloseSleepDisabled = false
                    lastLidCloseError = error
                }
                lock.unlock()
                return
            }
        }

        guard helperStatus == .enabled else {
            let error: LidCloseSleepError
            switch helperStatus {
            case .unsupported: error = .unsupported
            case .unavailable: error = .unavailable
            case .notRegistered, .requiresApproval: error = .requiresApproval
            case .enabled: error = .requiresApproval
            }
            lock.lock()
            if keepAwakeSessionGeneration == generation {
                isLidCloseSleepDisabled = false
                lastLidCloseError = error
            }
            lock.unlock()
            return
        }

        let result = lidCloseController.setSleepDisabled(true)
        switch result {
        case .success:
            var staleSession = false
            lock.lock()
            if keepAwakeSessionGeneration == generation && keepAwakeAssertionID != 0 && allowLidClose {
                isLidCloseSleepDisabled = true
                lastLidCloseError = nil
            } else {
                staleSession = true
            }
            lock.unlock()
            if staleSession {
                _ = lidCloseController.setSleepDisabled(false)
            }
        case .failure(let error):
            lock.lock()
            if keepAwakeSessionGeneration == generation {
                isLidCloseSleepDisabled = false
                lastLidCloseError = error
            }
            lock.unlock()
        }
    }

    private func restoreLidCloseSleep() {
        lidCloseLock.lock()
        defer { lidCloseLock.unlock() }
        _ = lidCloseController.setSleepDisabled(false)
    }

    private func handleUnexpectedLidCloseDisconnect() {
        let callback: (@Sendable (KeepAwakeStatus) -> Void)?
        let shouldNotify: Bool
        lock.lock()
        shouldNotify = isLidCloseSleepDisabled
        isLidCloseSleepDisabled = false
        if shouldNotify {
            lastLidCloseError = .connectionFailed("Helper disconnected")
        }
        callback = _onKeepAwakeStatusChange
        lock.unlock()
        if shouldNotify {
            callback?(snapshotKeepAwakeStatus())
        }
    }

    private func isLowBatteryTriggered(_ powerState: PowerSourceState, threshold: Int) -> Bool {
        powerState.isOnBattery && (powerState.batteryPercentage.map { $0 <= threshold } ?? false)
    }

    private func handlePowerSourceChange(_ powerState: PowerSourceState) {
        let callback: (@Sendable (KeepAwakeStatus) -> Void)?
        var triggered = false
        var needsRestoreLidClose = false
        lock.lock()
        if keepAwakeAssertionID != 0,
           lowBatteryAutoRelease,
           isLowBatteryTriggered(powerState, threshold: lowBatteryThreshold) {
            needsRestoreLidClose = cleanupKeepAwakeResourcesLocked()
            lastKeepAwakeReleaseReason = .lowBattery
            saveKeepAwake(false)
            triggered = true
            callback = _onKeepAwakeStatusChange
        } else {
            callback = nil
        }
        lock.unlock()

        if needsRestoreLidClose {
            restoreLidCloseSleep()
        }
        if triggered {
            callback?(snapshotKeepAwakeStatus())
        }
    }

    private func scheduleExpiryTimerLocked(after delay: TimeInterval) {
        expiryWorkItem?.cancel()
        let timerID = UUID()
        expiryTimerID = timerID
        let clampedDelay = max(0.02, delay)
        let workItem = DispatchWorkItem { [weak self] in
            self?.handleExpiryTimerFired(timerID: timerID)
        }
        expiryWorkItem = workItem
        // 使用单调截止时间对齐内核 IOPMAssertion 超时，避免 NTP 校时或系统时钟调整引起漂移。
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + clampedDelay, execute: workItem)
    }

    private func handleExpiryTimerFired(timerID: UUID) {
        let syncResult: (expired: Bool, needsRestoreLidClose: Bool, status: KeepAwakeStatus, callback: (@Sendable (KeepAwakeStatus) -> Void)?)
        lock.lock()
        guard expiryTimerID == timerID else {
            lock.unlock()
            return
        }
        expiryTimerID = nil
        expiryWorkItem = nil
        syncResult = syncExpiryIfNeededLocked(rescheduleIfEarly: true)
        lock.unlock()
        if syncResult.needsRestoreLidClose {
            restoreLidCloseSleep()
        }
        if syncResult.expired {
            syncResult.callback?(snapshotKeepAwakeStatus())
        }
    }

    private func syncExpiryIfNeededLocked(rescheduleIfEarly: Bool = false) -> (expired: Bool, needsRestoreLidClose: Bool, status: KeepAwakeStatus, callback: (@Sendable (KeepAwakeStatus) -> Void)?) {
        if keepAwakeAssertionID != 0,
           let deadline = keepAwakeDeadlineMonotonic {
            let remaining = deadline - monotonicNowProvider()
            if remaining <= 0 {
                let needsRestore = cleanupKeepAwakeResourcesLocked()
                lastKeepAwakeReleaseReason = .timeout
                saveKeepAwake(false)
                return (true, needsRestore, snapshotKeepAwakeStatusLocked(), _onKeepAwakeStatusChange)
            } else {
                keepAwakeExpiresAt = nowProvider().addingTimeInterval(remaining)
                if rescheduleIfEarly && scheduleExpiryCallback && expiryWorkItem == nil {
                    scheduleExpiryTimerLocked(after: remaining)
                }
            }
        }
        return (false, false, snapshotKeepAwakeStatusLocked(), nil)
    }

    private func snapshotKeepAwakeStatus() -> KeepAwakeStatus {
        lock.lock()
        defer { lock.unlock() }
        return snapshotKeepAwakeStatusLocked()
    }

    private func snapshotKeepAwakeStatusLocked() -> KeepAwakeStatus {
        KeepAwakeStatus(
            isActive: keepAwakeAssertionID != 0,
            duration: keepAwakeDuration,
            expiresAt: keepAwakeExpiresAt,
            lowBatteryAutoRelease: lowBatteryAutoRelease,
            lowBatteryThreshold: lowBatteryThreshold,
            lastReleaseReason: lastKeepAwakeReleaseReason,
            allowLidClose: allowLidClose,
            isLidCloseSleepDisabled: isLidCloseSleepDisabled,
            supportsLidClose: lidCloseController.supportsLidClose,
            lidCloseHelperStatus: lidCloseController.helperStatus,
            lidCloseError: lastLidCloseError
        )
    }

    @discardableResult
    private func cleanupKeepAwakeResourcesLocked() -> Bool {
        keepAwakeSessionGeneration &+= 1
        expiryWorkItem?.cancel()
        expiryWorkItem = nil
        expiryTimerID = nil
        powerSourceMonitor.stopObserving()
        if keepAwakeAssertionID != 0 {
            assertionControl.releaseAssertion(keepAwakeAssertionID)
            keepAwakeAssertionID = 0
        }
        let hadLidClose = isLidCloseSleepDisabled
        isLidCloseSleepDisabled = false
        keepAwakeExpiresAt = nil
        keepAwakeDeadlineMonotonic = nil
        return hadLidClose
    }

    private func saveKeepAwake(_ enabled: Bool) {
        defaults.set(enabled, forKey: Self.keepAwakePreferenceKey)
        // Flush immediately so a fresh login process reads the last completed action.
        defaults.synchronize()
    }

    public func releaseKeepAwake() {
        lock.lock()
        let needsRestore = cleanupKeepAwakeResourcesLocked()
        lock.unlock()
        if needsRestore {
            restoreLidCloseSleep()
        }
    }

    // MARK: - 2. 隐藏桌面 (Hide Desktop Icons)

    @discardableResult
    public func setDesktopHidden(_ hidden: Bool) -> Bool {
        finderLock.lock()
        defer { finderLock.unlock() }
        let currentHidden = finder.isDesktopHidden()
        if currentHidden == hidden {
            return currentHidden
        }
        // 隐藏桌面即 CreateDesktop = false；若重启 Finder 失败则回滚偏好，防止静默假成功。
        guard finder.write("CreateDesktop", value: !hidden) else { return currentHidden }
        guard finder.restartWithStatus() else {
            _ = finder.write("CreateDesktop", value: !currentHidden)
            return finder.isDesktopHidden()
        }
        return finder.isDesktopHidden()
    }

    public func toggleHideDesktop() -> Bool {
        finderLock.lock()
        defer { finderLock.unlock() }
        let currentHidden = finder.isDesktopHidden()

        // 隐藏桌面即 CreateDesktop = false；写入值等于当前“已隐藏”状态取反后的目标反面。
        guard finder.write("CreateDesktop", value: currentHidden) else { return currentHidden }
        guard finder.restartWithStatus() else {
            _ = finder.write("CreateDesktop", value: !currentHidden)
            return finder.isDesktopHidden()
        }
        return finder.isDesktopHidden()
    }

    // MARK: - 3. 显示隐藏文件 (Show Hidden Files)

    public func toggleHiddenFiles() -> Bool {
        finderLock.lock()
        defer { finderLock.unlock() }
        let currentVisible = finder.isHiddenFilesVisible()

        guard finder.write("AppleShowAllFiles", value: !currentVisible) else { return currentVisible }
        guard finder.restartWithStatus() else {
            _ = finder.write("AppleShowAllFiles", value: currentVisible)
            return finder.isHiddenFilesVisible()
        }
        return finder.isHiddenFilesVisible()
    }

    // MARK: - 4. 黑暗模式 (Dark Mode)

    public func toggleDarkMode() -> Bool {
        darkModeLock.lock()
        defer { darkModeLock.unlock() }
        let current = darkMode.isDarkModeActive()
        let target = !current
        guard darkMode.setDarkMode(target) else {
            return darkMode.isDarkModeActive()
        }
        return target
    }
}
