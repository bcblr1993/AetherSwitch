import AppKit
import Darwin
import os

/// CLI 诊断入口、运行期回执安全写入与开机项验收逻辑（与 AppDelegate 界面职责解耦）。
enum RuntimeAcceptance {
    private static let reportStatusLimiter = OSAllocatedUnfairLock(initialState: -Double.infinity)
    static let reportStatusMinInterval: TimeInterval = 0.1

    /// 对分布式通知触发的状态回执做节流，防止本机任意进程高频刷盘造成 DoS。
    static func shouldHandleReportStatus(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        reportStatusLimiter.withLock { last in
            guard now - last >= reportStatusMinInterval else { return false }
            last = now
            return true
        }
    }

    @MainActor
    static func handleLaunchArguments(
        _ arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        if arguments.contains("--keep-awake-status") {
            let manager = SwitchManager.shared
            let restored = manager.restoreKeepAwakePreference()
            let result: [String: Any] = [
                "saved": UserDefaults.standard.bool(forKey: SwitchManager.keepAwakePreferenceKey),
                "active": manager.getCurrentStates().isKeepAwakeActive,
                "restored": restored
            ]
            if let data = try? JSONSerialization.data(withJSONObject: result, options: .sortedKeys),
               let json = String(data: data, encoding: .utf8) { print(json) }
            return true
        }
        let acceptanceAllowed = AutomationPolicy.allowsAcceptanceMode(environment: environment)
        let isBrightnessAcceptanceArg = arguments.contains("--acceptance-brightness-following")
            || arguments.contains("--acceptance-brightness-cycle")
            || arguments.contains("--acceptance-brightness-blackout")
            || arguments.contains("--acceptance-brightness-system-sync")
            || arguments.contains("--acceptance-brightness-restore")
        if arguments.contains("--brightness-status") || (acceptanceAllowed && isBrightnessAcceptanceArg) {
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)
            Task { @MainActor in
                let result: [String: Any]
                if acceptanceAllowed, let index = arguments.firstIndex(of: "--acceptance-brightness-restore"), index + 1 < arguments.count {
                    result = await BrightnessAcceptance.restore(from: arguments[index + 1])
                } else if acceptanceAllowed && arguments.contains("--acceptance-brightness-following") {
                    result = await BrightnessAcceptance.runFollowing()
                } else if acceptanceAllowed && arguments.contains("--acceptance-brightness-system-sync") {
                    result = await BrightnessAcceptance.runSystemSync()
                } else if acceptanceAllowed && (arguments.contains("--acceptance-brightness-cycle") || arguments.contains("--acceptance-brightness-blackout")) {
                    result = await BrightnessAcceptance.run(includeBlackout: arguments.contains("--acceptance-brightness-blackout"))
                } else {
                    result = ["displays": BrightnessAcceptance.record(await SystemBrightnessHardware(recoverPower: false).discover())]
                }
                if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]),
                   let json = String(data: data, encoding: .utf8) { print(json) }
                exit(result["passed"] as? Bool == false ? 1 : 0)
            }
            app.run()
            return true
        }
        if arguments.contains("--login-item-status") {
            print(LoginItemManager.shared.snapshot.status.rawValue)
            return true
        }
        if arguments.contains("--diagnose") {
            _ = SystemMonitor.shared.sample(fullMetrics: false)
            Thread.sleep(forTimeInterval: 1)
            let m = SystemMonitor.shared.sample(fullMetrics: true)
            print("CPU=\(m.cpuUsage) GPU=\(m.gpuUsage) GPU_CORES=\(m.gpuCoreCount) RAM_USED_GB=\(m.ramUsedGB) RAM_AVAILABLE_GB=\(m.ramFreeGB) RAM_TOTAL_GB=\(m.ramTotalGB) DISK_USED_GB=\(m.diskUsedGB) DISK_TOTAL_GB=\(m.diskTotalGB)")
            return true
        }
        return false
    }

    static func runtimeStatusPath(suffix: String, environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        let dir = environment["AETHERSWITCH_RUNTIME_STATUS_DIR"] ?? "/tmp"
        let file = suffix.isEmpty ? "AetherSwitch-runtime.json" : "AetherSwitch-runtime-\(getpid()).json"
        return (dir as NSString).appendingPathComponent(file)
    }

    /// 通过 `O_NOFOLLOW` + `0600` + `fstat` 校验消除符号链接 TOCTOU 与多用户权限泄露风险。
    @discardableResult
    static func writeSecureBytes(_ data: Data, to path: String, append: Bool = false) -> Bool {
        let flags = O_WRONLY | O_CREAT | O_NOFOLLOW | (append ? O_APPEND : O_TRUNC)
        let fd = path.withCString { cPath in
            open(cPath, flags, mode_t(0o600))
        }
        guard fd >= 0 else { return false }
        defer { close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_uid == getuid() else {
            return false
        }
        _ = fchmod(fd, mode_t(0o600))

        return data.withUnsafeBytes { rawBuffer -> Bool in
            guard let base = rawBuffer.baseAddress else { return true }
            var writtenTotal = 0
            while writtenTotal < rawBuffer.count {
                let n = Darwin.write(fd, base.advanced(by: writtenTotal), rawBuffer.count - writtenTotal)
                if n <= 0 {
                    if errno == EINTR { continue }
                    return false
                }
                writtenTotal += n
            }
            return true
        }
    }

    /// 拒绝向符号链接或非当前用户所有的路径写入状态回执，文件权限严格限定为 `0600`。
    @discardableResult
    static func writeStatusJSON(_ json: [String: Any], to path: String) -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: json, options: .sortedKeys) else {
            return false
        }
        return writeSecureBytes(data, to: path, append: false)
    }

    /// 安全追加单行 JSONL 记录（全程 `O_NOFOLLOW` + `0600`）。
    @discardableResult
    static func appendJSONLine(_ json: [String: Any], to path: String, truncate: Bool = false) -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: json, options: .sortedKeys) else {
            return false
        }
        var lineData = data
        lineData.append(0x0A)
        return writeSecureBytes(lineData, to: path, append: !truncate)
    }

    /// peak 为 true 时返回进程生命周期内的物理内存峰值，便于定位是哪一步推高了峰值。
    static func physicalFootprintMB(peak: Bool = false) -> Double? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return Double(peak ? UInt64(info.ledger_phys_footprint_peak) : info.phys_footprint) / 1_048_576
    }

    @MainActor
    static func findLoginItemSwitch(in root: NSView) -> NSSwitch? {
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let switches = descendants(root).compactMap { $0 as? NSSwitch }
        if let identified = switches.first(where: { $0.accessibilityIdentifier() == "login_item_switch" }) {
            return identified
        }
        let localized = L10n.string("login_item.title")
        return switches.first(where: {
            let label = $0.accessibilityLabel()
            return label == localized || label == "开机自启动" || label == "Launch at Login"
        })
    }

    /// Exercise the same switch action as the user, then restore the original registration.
    @MainActor
    static func runLoginItemAcceptance() {
        let manager = LoginItemManager.shared
        manager.refresh()
        let original = manager.snapshot.status
        var results: [String: Any] = ["original": original.rawValue]
        defer {
            manager.setEnabled(original.isEnabled)
            results["restored"] = manager.snapshot.status.rawValue
            let path = ProcessInfo.processInfo.environment["AETHERSWITCH_ACCEPTANCE_LOG"] ?? "/tmp/AetherSwitch-login-item.json"
            _ = writeStatusJSON(results, to: path)
            NSApp.terminate(nil)
        }
        guard original == .enabled || original == .disabled else { results["error"] = "Login item is unavailable or requires approval"; return }
        let controller = NativePanelController()
        guard let control = findLoginItemSwitch(in: controller.view) else { results["error"] = "Login switch was not found"; return }
        for enabled in [true, false] {
            control.state = enabled ? .on : .off
            _ = control.target?.perform(control.action, with: control)
            let expected: LoginItemStatus = enabled ? .enabled : .disabled
            let process = Process()
            process.executableURL = Bundle.main.executableURL
            process.arguments = ["--login-item-status"]
            let pipe = Pipe()
            process.standardOutput = pipe
            do {
                try process.run()
                process.waitUntilExit()
                let freshStatus = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
                results[enabled ? "enabled" : "disabled"] = ["system": manager.snapshot.status.rawValue, "freshProcess": freshStatus ?? "missing", "switchOn": control.state == .on]
                guard process.terminationStatus == 0, manager.snapshot.status == expected, freshStatus == expected.rawValue,
                      (control.state == .on) == enabled, manager.snapshot.error == nil else {
                    results["error"] = manager.snapshot.message ?? "System or UI state did not match"
                    return
                }
            } catch { results["error"] = error.localizedDescription; return }
        }
        results["passed"] = true
    }
}
