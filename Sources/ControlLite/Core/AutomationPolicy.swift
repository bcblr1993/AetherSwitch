import Foundation

/// 外部自动化入口与验收模式的开放范围。
///
/// 应用通过系统范围的分布式通知接受外部命令，而分布式通知任何本机进程都能发送，甚至包括沙盒应用。
/// - 会改变系统状态或触发界面/偏好/更新动作的命令默认全部关闭，仅在显式设置 `AETHERSWITCH_AUTOMATION=1` 启动时响应；
/// - 破坏性/写盘类验收参数（`--acceptance-*`）默认关闭，仅在显式设置 `AETHERSWITCH_ENABLE_ACCEPTANCE=1` 时启用；
/// - 只读状态回执 `reportStatus` 配合速率限制与 `O_NOFOLLOW`/`0600` 权限供耐力监控脚本使用。
enum AutomationPolicy {
    static let environmentKey = "AETHERSWITCH_AUTOMATION"
    static let acceptanceEnvironmentKey = "AETHERSWITCH_ENABLE_ACCEPTANCE"

    static func allowsSystemChanges(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        environment[environmentKey] == "1"
    }

    static func allowsUIAutomation(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        arguments: [String] = CommandLine.arguments
    ) -> Bool {
        allowsSystemChanges(environment: environment)
            || (allowsAcceptanceMode(environment: environment) && arguments.contains("--acceptance-cycle"))
    }

    static func allowsAcceptanceMode(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        environment[acceptanceEnvironmentKey] == "1"
    }

    static let togglePopover = "com.aethernative.aetherswitch.togglePopover"
    static let selectTab = "com.aethernative.aetherswitch.selectTab"
    static let showAbout = "com.aethernative.aetherswitch.showAbout"
    static let setMenuBarStyle = "com.aethernative.aetherswitch.setMenuBarStyle"
    static let checkForUpdates = "com.aethernative.aetherswitch.checkForUpdates"

    static let uiAutomationCommands = [togglePopover, selectTab, showAbout, setMenuBarStyle, checkForUpdates]

    static let toggleKeepAwake = "com.aethernative.aetherswitch.toggleKeepAwake"
    static let toggleHideDesktop = "com.aethernative.aetherswitch.toggleHideDesktop"
    static let toggleHiddenFiles = "com.aethernative.aetherswitch.toggleHiddenFiles"
    static let toggleDarkMode = "com.aethernative.aetherswitch.toggleDarkMode"

    /// 会改变系统状态的通知名；仅在 `allowsSystemChanges` 为真时才注册。Main.swift 遍历这张表，
    /// 新增命令只需在此登记，不会出现“表里有、注册漏了”或相反的不一致。
    static let systemChangingCommands = [toggleKeepAwake, toggleHideDesktop, toggleHiddenFiles, toggleDarkMode]
}
