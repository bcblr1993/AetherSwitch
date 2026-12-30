import Foundation
import Security

/// 特权电源助手与主应用共享常量（严禁写入证书姓名或 Team ID）。
public enum AetherSwitchPowerHelperConstants {
    public static let mainAppBundleIdentifier = "com.aethernative.aetherswitch"
    public static let helperBundleIdentifier = "com.aethernative.aetherswitch.powerhelper"
    public static let machServiceName = "com.aethernative.aetherswitch.powerhelper"
    public static let launchDaemonPlistName = "com.aethernative.aetherswitch.powerhelper.plist"
    public static let helperRelativeProgramPath = "Contents/Library/HelperTools/AetherSwitchPowerHelper"
    public static let protocolVersion = "1"
}

/// 主应用与 `SMAppService.daemon` 特权助手之间的最小化 XPC 协议。
/// 仅暴露固定语义的开关与查询，绝不接受任意命令或路径参数。
@objc(AetherSwitchPowerHelperProtocol)
public protocol AetherSwitchPowerHelperProtocol {
    func setSleepDisabled(_ disabled: Bool, reply: @escaping (Bool, String?) -> Void)
    func readSleepDisabled(reply: @escaping (Bool, Bool) -> Void)
    func ping(reply: @escaping (String) -> Void)
}

/// 动态构建对端代码签名校验表达式：从当前已签名进程自身读取 Apple Team ID，
/// 确保主应用与特权助手之间双向强绑定同一 Developer ID 团队且仓库零硬编码凭据。
public enum PowerHelperCodeSigning {
    public static func isValidTeamIdentifier(_ teamID: String) -> Bool {
        guard teamID.count == 10 else { return false }
        return teamID.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 48 && scalar.value <= 57) || (scalar.value >= 65 && scalar.value <= 90)
        }
    }

    public static func isValidBundleIdentifier(_ identifier: String) -> Bool {
        guard !identifier.isEmpty, identifier.count <= 128 else { return false }
        return identifier.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 48 && scalar.value <= 57)
                || (scalar.value >= 65 && scalar.value <= 90)
                || (scalar.value >= 97 && scalar.value <= 122)
                || scalar.value == 46
                || scalar.value == 45
        }
    }

    /// 生成 `NSXPCConnection.setCodeSigningRequirement(_:)` 所需的严格签名要求。
    public static func requirementString(bundleIdentifier: String, teamIdentifier: String) -> String? {
        guard isValidBundleIdentifier(bundleIdentifier),
              isValidTeamIdentifier(teamIdentifier) else {
            return nil
        }
        return "anchor apple generic and identifier \"\(bundleIdentifier)\" and certificate leaf[subject.OU] = \"\(teamIdentifier)\""
    }

    /// 从当前进程自身签名提取 Team ID（未签名开发构建返回 `nil`）。
    public static func currentProcessTeamIdentifier() -> String? {
        var selfCode: SecCode?
        guard SecCodeCopySelf([], &selfCode) == errSecSuccess, let selfCode else {
            return nil
        }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(selfCode, [], &staticCode) == errSecSuccess, let staticCode else {
            return nil
        }
        var infoCF: CFDictionary?
        let status = SecCodeCopySigningInformation(
            staticCode,
            SecCSFlags(rawValue: kSecCSSigningInformation),
            &infoCF
        )
        guard status == errSecSuccess,
              let info = infoCF as? [String: Any],
              let teamID = info[kSecCodeInfoTeamIdentifier as String] as? String,
              isValidTeamIdentifier(teamID) else {
            return nil
        }
        return teamID
    }
}

/// 特权助手的客户端会话与崩溃自恢复状态机（纯逻辑、无 root 依赖，可供离线单测完整验证）。
/// 只有当存在至少一个活跃会话时才保持 `SleepDisabled = 1`；一旦最后一个客户端主动关闭、
/// 断开 XPC 连接或进程崩溃退出（含 `kill -9`），立即将系统恢复为 `SleepDisabled = 0`。
public final class PowerHelperSessionTracker: @unchecked Sendable {
    public typealias SleepApplier = @Sendable (Bool) -> Result<Void, PowerHelperExecutionError>

    public struct StateSnapshot: Equatable, Sendable {
        public let activeSessions: Set<UUID>
        public let sleepDisabledApplied: Bool
    }

    private let lock = NSLock()
    private let applierLock = NSLock()
    private let applySleepDisabled: SleepApplier
    private var activeSessions: Set<UUID> = []
    private var sleepDisabledApplied = false

    public init(applySleepDisabled: @escaping SleepApplier) {
        self.applySleepDisabled = applySleepDisabled
    }

    public var snapshot: StateSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return StateSnapshot(activeSessions: activeSessions, sleepDisabledApplied: sleepDisabledApplied)
    }

    /// 客户端请求开启或关闭 `SleepDisabled`；返回是否成功以及可选错误文案。
    public func setSleepDisabled(_ disabled: Bool, for sessionID: UUID) -> Result<Void, PowerHelperExecutionError> {
        applierLock.lock()
        defer { applierLock.unlock() }

        if disabled {
            lock.lock()
            let alreadyApplied = sleepDisabledApplied
            if alreadyApplied {
                activeSessions.insert(sessionID)
                lock.unlock()
                return .success(())
            }
            lock.unlock()

            switch applySleepDisabled(true) {
            case .success:
                lock.lock()
                activeSessions.insert(sessionID)
                sleepDisabledApplied = true
                lock.unlock()
                return .success(())
            case .failure(let error):
                return .failure(error)
            }
        } else {
            lock.lock()
            activeSessions.remove(sessionID)
            let shouldRestore = sleepDisabledApplied && activeSessions.isEmpty
            lock.unlock()

            guard shouldRestore else {
                return .success(())
            }
            switch applySleepDisabled(false) {
            case .success:
                lock.lock()
                if activeSessions.isEmpty {
                    sleepDisabledApplied = false
                }
                lock.unlock()
                return .success(())
            case .failure(let error):
                return .failure(error)
            }
        }
    }

    /// 客户端 XPC 连接断开或进程退出（崩溃 / `kill -9`）时调用；若无其余活跃会话则立即恢复休眠。
    @discardableResult
    public func sessionDisconnected(_ sessionID: UUID) -> Bool {
        applierLock.lock()
        defer { applierLock.unlock() }

        lock.lock()
        let wasActive = activeSessions.remove(sessionID) != nil
        let shouldRestore = (wasActive || sleepDisabledApplied) && sleepDisabledApplied && activeSessions.isEmpty
        lock.unlock()

        guard shouldRestore else { return false }
        if case .success = applySleepDisabled(false) {
            lock.lock()
            if activeSessions.isEmpty {
                sleepDisabledApplied = false
            }
            lock.unlock()
            return true
        }
        return false
    }

    /// 进程收到 SIGTERM 等终止信号时兜底恢复。
    @discardableResult
    public func restoreIfNeededForShutdown() -> Bool {
        applierLock.lock()
        defer { applierLock.unlock() }

        lock.lock()
        activeSessions.removeAll()
        let needsRestore = sleepDisabledApplied
        lock.unlock()

        guard needsRestore else { return false }
        if case .success = applySleepDisabled(false) {
            lock.lock()
            sleepDisabledApplied = false
            lock.unlock()
            return true
        }
        return false
    }
}

public struct PowerHelperExecutionError: Error, Equatable, Sendable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }
}
