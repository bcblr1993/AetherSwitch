import Foundation
import IOKit
import os
import ServiceManagement
import AetherSwitchPowerShared

/// 特权合盖防休眠助手注册状态。
public enum LidCloseHelperStatus: String, Equatable, Sendable {
    /// 非笔记本机型（无合盖传感器 `AppleClamshellState`）。
    case unsupported
    /// 未打包或非正式 Bundle 标识运行环境。
    case unavailable
    /// 尚未向系统注册 `SMAppService.daemon`。
    case notRegistered
    /// 已注册，等待用户在「系统设置 → 登录项与扩展」中允许。
    case requiresApproval
    /// 已授权就绪，可免密码切换并在退出/崩溃时自动恢复。
    case enabled

    init(systemStatus: SMAppService.Status) {
        switch systemStatus {
        case .notRegistered, .notFound: self = .notRegistered
        case .enabled: self = .enabled
        case .requiresApproval: self = .requiresApproval
        @unknown default: self = .unavailable
        }
    }
}

/// 合盖防休眠操作失败原因。
public enum LidCloseSleepError: Error, Equatable, Sendable {
    case unsupported
    case unavailable
    case requiresApproval
    case registrationFailed(String)
    case connectionFailed(String)
    case executionFailed(String)
}

/// 合盖防休眠控制器抽象；支持单测离线注入，避免单测触碰宿主机 `SMAppService` 或 `pmset`。
protocol LidCloseSleepControlling: Sendable {
    var supportsLidClose: Bool { get }
    var helperStatus: LidCloseHelperStatus { get }
    var onUnexpectedDisconnect: (@Sendable () -> Void)? { get set }
    func registerHelper() -> Result<LidCloseHelperStatus, LidCloseSleepError>
    func setSleepDisabled(_ disabled: Bool) -> Result<Void, LidCloseSleepError>
    func openApprovalSettings()
}

/// 基于 macOS 原生 `SMAppService.daemon` 与 `NSXPCConnection` 的合盖防休眠控制器。
/// - 仅在具备 `AppleClamshellState` 的 MacBook 上启用；
/// - 仅当合盖防休眠实际开启时持有 1 条特权 XPC 连接，关闭或退出后立即断开，助手自动回收至 0 MB；
/// - 双向校验同一 Developer ID Team 签名（动态提取自身 Team ID，仓库无硬编码凭据）。
final class SystemLidCloseSleepController: LidCloseSleepControlling, @unchecked Sendable {
    let supportsLidClose: Bool
    private let stateLock = NSLock()
    private let xpcLock = NSLock()
    private var activeConnection: NSXPCConnection?
    private var sleepDisabledActive = false
    private var _onUnexpectedDisconnect: (@Sendable () -> Void)?

    var onUnexpectedDisconnect: (@Sendable () -> Void)? {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            return _onUnexpectedDisconnect
        }
        set {
            stateLock.lock()
            defer { stateLock.unlock() }
            _onUnexpectedDisconnect = newValue
        }
    }

    init(supportsLidClose: Bool? = nil) {
        self.supportsLidClose = supportsLidClose ?? Self.detectClamshellHardware()
    }

    deinit {
        invalidateActiveConnection()
    }

    static func detectClamshellHardware() -> Bool {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != IO_OBJECT_NULL else { return false }
        defer { IOObjectRelease(service) }
        return IORegistryEntryCreateCFProperty(
            service,
            "AppleClamshellState" as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() != nil
    }

    private var isOfficialAppBundle: Bool {
        Bundle.main.bundleIdentifier == AetherSwitchPowerHelperConstants.mainAppBundleIdentifier
    }

    private func daemonService() -> SMAppService {
        SMAppService.daemon(plistName: AetherSwitchPowerHelperConstants.launchDaemonPlistName)
    }

    var helperStatus: LidCloseHelperStatus {
        guard supportsLidClose else { return .unsupported }
        guard isOfficialAppBundle else { return .unavailable }
        return LidCloseHelperStatus(systemStatus: daemonService().status)
    }

    func registerHelper() -> Result<LidCloseHelperStatus, LidCloseSleepError> {
        guard supportsLidClose else { return .failure(.unsupported) }
        guard isOfficialAppBundle else { return .failure(.unavailable) }
        let service = daemonService()
        let current = LidCloseHelperStatus(systemStatus: service.status)
        if current == .enabled || current == .requiresApproval {
            return .success(current)
        }
        do {
            try service.register()
            return .success(LidCloseHelperStatus(systemStatus: service.status))
        } catch {
            // macOS 13+ 首次注册 LaunchDaemon 时可能抛出待审批错误，同时状态已切换为 `.requiresApproval`。
            let updated = LidCloseHelperStatus(systemStatus: service.status)
            if updated == .requiresApproval || updated == .enabled {
                return .success(updated)
            }
            return .failure(.registrationFailed(error.localizedDescription))
        }
    }

    func setSleepDisabled(_ disabled: Bool) -> Result<Void, LidCloseSleepError> {
        guard supportsLidClose else {
            return disabled ? .failure(.unsupported) : .success(())
        }
        guard isOfficialAppBundle else {
            return disabled ? .failure(.unavailable) : .success(())
        }

        xpcLock.lock()
        defer { xpcLock.unlock() }

        if disabled {
            let status = helperStatus
            switch status {
            case .unsupported: return .failure(.unsupported)
            case .unavailable: return .failure(.unavailable)
            case .notRegistered, .requiresApproval: return .failure(.requiresApproval)
            case .enabled: break
            }

            guard let connection = ensureConnectionLocked() else {
                return .failure(.connectionFailed("Unable to verify helper code signing identity"))
            }
            let result = invokeSetSleepDisabled(true, on: connection, timeout: 6.0)
            switch result {
            case .success:
                stateLock.lock()
                sleepDisabledActive = true
                stateLock.unlock()
                return .success(())
            case .failure:
                invalidateConnectionLocked()
                return result
            }
        } else {
            stateLock.lock()
            let wasActive = sleepDisabledActive
            sleepDisabledActive = false
            stateLock.unlock()

            let existing = activeConnection
            guard existing != nil || wasActive else {
                return .success(())
            }

            let connection = existing ?? ensureConnectionLocked()
            defer { invalidateConnectionLocked() }

            guard let connection else {
                return wasActive
                    ? .failure(.connectionFailed("Unable to reconnect helper to restore sleep"))
                    : .success(())
            }
            return invokeSetSleepDisabled(false, on: connection, timeout: 3.0)
        }
    }

    func openApprovalSettings() {
        if Thread.isMainThread {
            SMAppService.openSystemSettingsLoginItems()
        } else {
            DispatchQueue.main.async {
                SMAppService.openSystemSettingsLoginItems()
            }
        }
    }

    private func ensureConnectionLocked() -> NSXPCConnection? {
        if let existing = activeConnection {
            return existing
        }
        guard let teamID = PowerHelperCodeSigning.currentProcessTeamIdentifier(),
              let requirement = PowerHelperCodeSigning.requirementString(
                bundleIdentifier: AetherSwitchPowerHelperConstants.helperBundleIdentifier,
                teamIdentifier: teamID
              ) else {
            return nil
        }

        let connection = NSXPCConnection(
            machServiceName: AetherSwitchPowerHelperConstants.machServiceName,
            options: .privileged
        )
        connection.remoteObjectInterface = NSXPCInterface(with: AetherSwitchPowerHelperProtocol.self)
        connection.setCodeSigningRequirement(requirement)
        connection.invalidationHandler = { [weak self] in
            self?.handleConnectionInvalidated()
        }
        connection.resume()
        activeConnection = connection
        return connection
    }

    private func invalidateConnectionLocked() {
        if let existing = activeConnection {
            activeConnection = nil
            existing.invalidationHandler = nil
            existing.invalidate()
        }
    }

    private func invalidateActiveConnection() {
        xpcLock.lock()
        invalidateConnectionLocked()
        xpcLock.unlock()
    }

    private func handleConnectionInvalidated() {
        let callback: (@Sendable () -> Void)?
        stateLock.lock()
        let wasActive = sleepDisabledActive
        sleepDisabledActive = false
        callback = wasActive ? _onUnexpectedDisconnect : nil
        stateLock.unlock()

        xpcLock.lock()
        activeConnection = nil
        xpcLock.unlock()

        callback?()
    }

    private func invokeSetSleepDisabled(
        _ disabled: Bool,
        on connection: NSXPCConnection,
        timeout: TimeInterval
    ) -> Result<Void, LidCloseSleepError> {
        let outcome = OSAllocatedUnfairLock<Result<Void, LidCloseSleepError>?>(initialState: nil)
        let semaphore = DispatchSemaphore(value: 0)

        let complete: @Sendable (Result<Void, LidCloseSleepError>) -> Void = { value in
            let shouldSignal = outcome.withLock { current -> Bool in
                guard current == nil else { return false }
                current = value
                return true
            }
            if shouldSignal {
                semaphore.signal()
            }
        }

        let proxy = connection.remoteObjectProxyWithErrorHandler { error in
            complete(.failure(.connectionFailed(error.localizedDescription)))
        } as? AetherSwitchPowerHelperProtocol

        guard let proxy else {
            return .failure(.connectionFailed("Invalid XPC proxy"))
        }

        proxy.setSleepDisabled(disabled) { success, errorMessage in
            if success {
                complete(.success(()))
            } else {
                complete(.failure(.executionFailed(errorMessage ?? "pmset execution failed")))
            }
        }

        if semaphore.wait(timeout: .now() + timeout) == .timedOut {
            return .failure(.connectionFailed("Helper request timed out"))
        }
        return outcome.withLock { $0 } ?? .failure(.connectionFailed("Missing helper reply"))
    }
}
