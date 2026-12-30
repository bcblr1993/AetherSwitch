import Cocoa
import Combine
import ObjectiveC.runtime

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    var statusItem: NSStatusItem!
    var popover: NSPopover?
    private static var isApplyingMinimumMenuBarHeight = false
    private var cancellables = Set<AnyCancellable>()
    private var menuBarStatusView: MenuBarStatusView?
    private var appliedMenuBarStyle: MenuBarStyle?
    private var menuBarSettings: MenuBarSettingsController?
    private var statusWindowResizeObserver: NSObjectProtocol?
    private weak var observedStatusWindow: NSWindow?
    var observedStatusWindowForTesting: NSWindow? { observedStatusWindow }
    var onShowContextMenu: ((NSMenu) -> Void)?

    static func main() {
        if RuntimeAcceptance.handleLaunchArguments() { return }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 1. 设置为附属模式（隐藏 Dock 栏图标，纯净菜单栏驻留）
        NSApp.setActivationPolicy(.accessory)
        NSApp.mainMenu = Self.buildMinimalMainMenu()

        // 在线更新交给 Sparkle：每日静默检查，发现新版本只在面板和菜单里提示。
        UpdateManager.shared.start()
        // Repair only our own curves left behind by an abnormal exit.
        DisplayGammaBlackout.shared.restoreAll()
        // Observe native brightness even while the panel is folded, without polling.
        BrightnessManager.shared.refresh()

        // 2. 初始化 Popover 与 NSStatusItem
        setupStatusItem()

        // 监听系统指标与样式变更，自适应动态调整状态栏宽度
        AppState.shared.$metrics
            .sink { [weak self] metrics in
                self?.updateStatusItemWidth(metrics: metrics)
            }
            .store(in: &cancellables)

        AppState.shared.$menuBarMetrics
            .dropFirst()
            .sink { [weak self] visible in
                self?.updateStatusItemWidth(visible: visible)
            }
            .store(in: &cancellables)

        AppState.shared.$menuBarStyle
            .sink { [weak self] style in
                self?.updateStatusItemWidth(style: style)
            }
            .store(in: &cancellables)

        AppState.shared.$menuBarPreferences.dropFirst()
            .sink { [weak self] preferences in self?.updateStatusItemWidth(preferences: preferences) }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .showMenuBarSettings)
            .sink { [weak self] _ in self?.showMenuBarSettings() }
            .store(in: &cancellables)

        // 4. 分布式通知控制面默认关闭，防止沙盒进程抢占焦点、改写偏好或触发更新弹窗；仅显式启用自动化时注册。
        if AutomationPolicy.allowsUIAutomation() {
            DistributedNotificationCenter.default().addObserver(
                forName: NSNotification.Name(AutomationPolicy.togglePopover),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.togglePopover()
                }
            }

            DistributedNotificationCenter.default().addObserver(
                forName: NSNotification.Name(AutomationPolicy.selectTab),
                object: nil,
                queue: .main
            ) { [weak self] note in
                let tab = note.userInfo?["tab"] as? String
                Task { @MainActor in
                    if let tab {
                        AppState.shared.selectedTab = AppState.normalizedTab(tab)
                    }
                    AppState.shared.showAbout = false
                    if let self = self, self.popover?.isShown != true {
                        self.togglePopover()
                    }
                }
            }

            DistributedNotificationCenter.default().addObserver(
                forName: NSNotification.Name(AutomationPolicy.showAbout),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.showAboutAction()
                }
            }

            DistributedNotificationCenter.default().addObserver(
                forName: NSNotification.Name(AutomationPolicy.setMenuBarStyle),
                object: nil,
                queue: .main
            ) { [weak self] note in
                let raw = note.userInfo?["style"] as? String
                Task { @MainActor in
                    if let raw, let style = MenuBarStyle(rawValue: raw) {
                        AppState.shared.menuBarStyle = style
                        self?.updateStatusItemWidth()
                    }
                }
            }

            DistributedNotificationCenter.default().addObserver(
                forName: NSNotification.Name(AutomationPolicy.checkForUpdates),
                object: nil,
                queue: .main
            ) { _ in
                Task { @MainActor in
                    UpdateManager.shared.checkForUpdates()
                }
            }
        }

        // 会改变系统状态（甚至重启 Finder）的命令默认不响应分布式通知，见 AutomationPolicy。
        if AutomationPolicy.allowsSystemChanges() {
            let handlers: [String: @MainActor () -> Void] = [
                AutomationPolicy.toggleKeepAwake: { AppState.shared.toggleKeepAwake() },
                AutomationPolicy.toggleHideDesktop: { AppState.shared.toggleHideDesktop() },
                AutomationPolicy.toggleHiddenFiles: { AppState.shared.toggleHiddenFiles() },
                AutomationPolicy.toggleDarkMode: { AppState.shared.toggleDarkMode() }
            ]
            for name in AutomationPolicy.systemChangingCommands {
                guard let action = handlers[name] else { assertionFailure("未登记处理函数：\(name)"); continue }
                DistributedNotificationCenter.default().addObserver(
                    forName: NSNotification.Name(name),
                    object: nil,
                    queue: .main
                ) { _ in
                    Task { @MainActor in action() }
                }
            }
        }

        for suffix in ["", ".\(getpid())"] {
            DistributedNotificationCenter.default().addObserver(forName: NSNotification.Name("com.aethernative.aetherswitch.reportStatus\(suffix)"), object: nil, queue: .main) { _ in
                guard RuntimeAcceptance.shouldHandleReportStatus() else { return }
                Task { @MainActor in
                    let state = AppState.shared
                    let json: [String: Any] = ["pid": getpid(), "popoverOpen": state.isPopoverOpen, "tab": state.selectedTab, "cpu": state.metrics.cpuUsage, "gpu": state.metrics.gpuUsage, "ramUsedGB": state.metrics.ramUsedGB, "timestamp": Date().timeIntervalSince1970]
                    let path = RuntimeAcceptance.runtimeStatusPath(suffix: suffix)
                    RuntimeAcceptance.writeStatusJSON(json, to: path)
                }
            }
        }

        if AutomationPolicy.allowsAcceptanceMode() && CommandLine.arguments.contains("--acceptance-login-item-cycle") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                RuntimeAcceptance.runLoginItemAcceptance()
            }
        } else if AutomationPolicy.allowsAcceptanceMode() && CommandLine.arguments.contains("--acceptance-cycle") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                if let initialTab = ProcessInfo.processInfo.environment["AETHERSWITCH_ACCEPTANCE_INITIAL_TAB"] {
                    AppState.shared.selectedTab = AppState.normalizedTab(initialTab)
                }
                self.togglePopover()
                self.runAcceptanceCycle(at: 0)
            }
        } else if CommandLine.arguments.contains("--open") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                Task { @MainActor in
                    self.togglePopover()
                }
            }
        }
    }

    /// Release-gate UI exercise: change tabs on the app's own main thread, without
    /// activating another app and accidentally dismissing the transient popover.
    private func runAcceptanceCycle(at index: Int) {
        let sequence = ProcessInfo.processInfo.environment["AETHERSWITCH_ACCEPTANCE_TABS"]?
            .split(separator: ",").map(String.init)
            ?? ["overview", "cpu", "gpu", "ram", "disk", "network", "battery", "overview"]
        guard index < sequence.count else {
            finishAcceptanceCycleIfNeeded()
            return
        }
        let requested = Double(ProcessInfo.processInfo.environment["AETHERSWITCH_ACCEPTANCE_TAB_INTERVAL"] ?? "1.5") ?? 1.5
        let interval = requested.isFinite ? min(15, max(1.5, requested)) : 1.5
        let rawStep = sequence[index].trimmingCharacters(in: .whitespacesAndNewlines)
        DispatchQueue.main.asyncAfter(deadline: .now() + interval) { [weak self] in
            self?.performAcceptanceStep(rawStep, at: index)
        }
    }

    @MainActor
    private func finishAcceptanceCycleIfNeeded() {
        guard ProcessInfo.processInfo.environment["AETHERSWITCH_ACCEPTANCE_CLOSE_AFTER_CYCLE"] == "1" else { return }
        popover?.performClose(nil)
        menuBarSettings?.close()
        guard let postClosePath = ProcessInfo.processInfo.environment["AETHERSWITCH_ACCEPTANCE_POST_CLOSE_JSON"],
              !postClosePath.isEmpty else {
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            let summary: [String: Any] = [
                "popoverOpen": self?.popover?.isShown == true,
                "menuBarSettingsShown": self?.menuBarSettings?.window?.isVisible == true,
                "footprintMB": RuntimeAcceptance.physicalFootprintMB() ?? -1,
                "peakFootprintMB": RuntimeAcceptance.physicalFootprintMB(peak: true) ?? -1,
                "timestamp": Date().timeIntervalSince1970
            ]
            RuntimeAcceptance.writeStatusJSON(summary, to: postClosePath)
        }
    }

    @MainActor
    private func performAcceptanceStep(_ rawStep: String, at index: Int) {
        if index == 0 && ProcessInfo.processInfo.environment["AETHERSWITCH_ACCEPTANCE_MENU_BAR_SETTINGS"] == "1" {
            showMenuBarSettings()
        }
        var drawerHeight: CGFloat?
        var drawerExercised = false
        let tab: String
        if rawStep == "about" {
            tab = "about"
            AppState.shared.showAbout = true
        } else if rawStep == "drawer" {
            tab = "overview"
            AppState.shared.showAbout = false
            if AppState.shared.selectedTab != "overview" {
                AppState.shared.selectedTab = "overview"
            }
            (drawerHeight, drawerExercised) = exerciseBrightnessDrawerForAcceptance()
        } else {
            tab = AppState.normalizedTab(rawStep)
            AppState.shared.showAbout = false
            if AppState.shared.selectedTab != tab {
                AppState.shared.selectedTab = tab
            }
        }

        let record: [String: Any] = [
            "step": rawStep,
            "tab": tab,
            "showAbout": AppState.shared.showAbout,
            "drawerExercised": drawerExercised,
            "drawerHeight": drawerHeight ?? 0,
            "popoverShown": popover?.isShown == true,
            "height": popover?.contentSize.height ?? 0,
            "footprintMB": RuntimeAcceptance.physicalFootprintMB() ?? -1,
            "peakFootprintMB": RuntimeAcceptance.physicalFootprintMB(peak: true) ?? -1,
            "updaterRunning": UpdateManager.shared.isRunning,
            "menuBarSettingsShown": menuBarSettings?.window?.isVisible == true,
            "timestamp": Date().timeIntervalSince1970
        ]
        let path = ProcessInfo.processInfo.environment["AETHERSWITCH_ACCEPTANCE_LOG"] ?? "/tmp/AetherSwitch-acceptance.jsonl"
        RuntimeAcceptance.appendJSONLine(record, to: path, truncate: index == 0)
        runAcceptanceCycle(at: index + 1)
    }

    @MainActor
    private func exerciseBrightnessDrawerForAcceptance() -> (CGFloat?, Bool) {
        guard let panel = popover?.contentViewController else { return (nil, false) }
        func findBrightnessSection(in view: NSView) -> BrightnessControlSectionView? {
            if let section = view as? BrightnessControlSectionView { return section }
            return view.subviews.lazy.compactMap { findBrightnessSection(in: $0) }.first
        }
        let savedRows = AppState.shared.displayBrightnessRows
        let injected = savedRows.count < 2
        if injected {
            var previewRows: [DisplayBrightnessItem] = []
            for idx in 1...4 {
                let displayName: String = if idx == 1 {
                    L10n.string("brightness.builtin_display")
                } else {
                    L10n.format("brightness.external_display_format", UInt32(idx))
                }
                let item = DisplayBrightnessItem(
                    id: CGDirectDisplayID(idx),
                    name: displayName,
                    isBuiltIn: idx == 1,
                    brightness: 0.7,
                    supportsControl: true
                )
                previewRows.append(item)
            }
            AppState.shared.displayBrightnessRows = previewRows
        }
        var drawerHeight: CGFloat?
        var drawerExercised = false
        if let section = findBrightnessSection(in: panel.view) {
            section.setDrawerExpanded(true)
            panel.view.layoutSubtreeIfNeeded()
            drawerHeight = popover?.contentSize.height ?? 0
            drawerExercised = section.isDrawerExpanded
            section.setDrawerExpanded(false)
            panel.view.layoutSubtreeIfNeeded()
        }
        if injected {
            AppState.shared.displayBrightnessRows = savedRows
        }
        return (drawerHeight, drawerExercised)
    }

    func applicationWillTerminate(_ notification: Notification) {
        BrightnessManager.shared.stopObservingSystemBrightness()
        // 先完成无 I2C 阻塞的 Gamma 曲线恢复与常亮断言释放，防止外屏 DDC 挂起导致退出被系统强杀而遗留全黑。
        DisplayGammaBlackout.shared.shutdownAndRestore()
        SwitchManager.shared.releaseKeepAwake()
        // 在独立非协作线程上限时恢复外屏背光（最多等待 1.5 秒），避免异常显示器阻塞 macOS 注销或退出。
        let backlightDone = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            DisplayBacklightControl.shared.shutdownAndRestore()
            backlightDone.signal()
        }
        _ = backlightDone.wait(timeout: .now() + 1.5)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if popover?.isShown != true {
            togglePopover()
        } else {
            NSApp.activate()
        }
        return true
    }

    func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        updateStatusItemWidth()
        ensureStatusBarWindowInteractable()
    }

    func tearDownStatusItem() {
        if let observer = statusWindowResizeObserver {
            NotificationCenter.default.removeObserver(observer)
            statusWindowResizeObserver = nil
        }
        observedStatusWindow = nil
        if popover?.isShown == true {
            popover?.performClose(nil)
        }
        (popover?.contentViewController as? NativePanelController)?.prepareForClose()
        popover = nil
        AppState.shared.isPopoverOpen = false
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
        }
        statusItem = nil
        menuBarStatusView = nil
        appliedMenuBarStyle = nil
    }

    /// macOS 27 `NSSceneStatusItem` 在 `MenuBarAgent` 尚未完成异步场景握手或处于 `XX-None[0]` 状态时，
    /// 会将宿主 `NSStatusBarWindow` 的 `menuBarHeight` 设为 `0`，导致窗口高度坍缩为 `0` 且合成点击事件在 `hitTest` 阶段全部丢失。
    /// 此处主动将窗口最小菜单栏高度锁定在 `>= 22pt` 并监听窗口尺寸重置以自愈。
    static func menuBarHeightArgumentScalarType(for method: Method) -> Character? {
        guard method_getNumberOfArguments(method) == 3,
              let rawType = method_copyArgumentType(method, 2) else {
            return nil
        }
        defer { free(rawType) }
        let encoding = String(cString: rawType)
        let stripped = encoding.drop { "rnNoORV".contains($0) }
        guard stripped.count == 1, let scalar = stripped.first, scalar == "d" || scalar == "f" else {
            return nil
        }
        return scalar
    }

    static func applyMinimumMenuBarHeight(to window: NSWindow) {
        guard !isApplyingMinimumMenuBarHeight else { return }
        guard window.frame.height < 22 else { return }
        isApplyingMinimumMenuBarHeight = true
        defer { isApplyingMinimumMenuBarHeight = false }

        let minHeight = max(NSStatusBar.system.thickness, 22)
        let setHeightSel = NSSelectorFromString("setMenuBarHeight:")
        if let cls = object_getClass(window),
           let method = class_getInstanceMethod(cls, setHeightSel),
           let scalarType = menuBarHeightArgumentScalarType(for: method) {
            if scalarType == "d" {
                typealias SetDoubleHeightFn = @convention(c) (AnyObject, Selector, Double) -> Void
                let setHeight = unsafeBitCast(method_getImplementation(method), to: SetDoubleHeightFn.self)
                setHeight(window, setHeightSel, Double(minHeight))
            } else if scalarType == "f" {
                typealias SetFloatHeightFn = @convention(c) (AnyObject, Selector, Float) -> Void
                let setHeight = unsafeBitCast(method_getImplementation(method), to: SetFloatHeightFn.self)
                setHeight(window, setHeightSel, Float(minHeight))
            }
            window.layoutIfNeeded()
        }
        if window.frame.height < minHeight {
            window.setFrame(
                NSRect(
                    x: window.frame.origin.x,
                    y: window.frame.origin.y,
                    width: max(window.frame.width, 24),
                    height: minHeight
                ),
                display: false
            )
        }
    }

    private func ensureStatusBarWindowInteractable() {
        guard let window = statusItem?.button?.window else { return }
        Self.applyMinimumMenuBarHeight(to: window)
        if statusWindowResizeObserver == nil || observedStatusWindow !== window {
            if let observer = statusWindowResizeObserver {
                NotificationCenter.default.removeObserver(observer)
                statusWindowResizeObserver = nil
            }
            observedStatusWindow = window
            statusWindowResizeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResizeNotification,
                object: window,
                queue: nil
            ) { note in
                guard let resizedWindow = note.object as? NSWindow else { return }
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        guard resizedWindow.frame.height < 22 else { return }
                        Self.applyMinimumMenuBarHeight(to: resizedWindow)
                    }
                } else {
                    Task { @MainActor in
                        guard resizedWindow.frame.height < 22 else { return }
                        Self.applyMinimumMenuBarHeight(to: resizedWindow)
                    }
                }
            }
        }
    }

    func refreshStatusWindowObservationForTesting(button: NSStatusBarButton) {
        guard let window = button.window else { return }
        Self.applyMinimumMenuBarHeight(to: window)
        if statusWindowResizeObserver == nil || observedStatusWindow !== window {
            if let observer = statusWindowResizeObserver {
                NotificationCenter.default.removeObserver(observer)
                statusWindowResizeObserver = nil
            }
            observedStatusWindow = window
            statusWindowResizeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResizeNotification,
                object: window,
                queue: nil
            ) { note in
                guard let resizedWindow = note.object as? NSWindow else { return }
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        guard resizedWindow.frame.height < 22 else { return }
                        Self.applyMinimumMenuBarHeight(to: resizedWindow)
                    }
                } else {
                    Task { @MainActor in
                        guard resizedWindow.frame.height < 22 else { return }
                        Self.applyMinimumMenuBarHeight(to: resizedWindow)
                    }
                }
            }
        }
    }

    private static func fixedStatusItemWidth(for style: MenuBarStyle, button: NSStatusBarButton) -> CGFloat {
        let font = button.font ?? .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        let templateTitle: String
        switch style {
        case .statsColumns:
            return button.bounds.width
        case .compact:
            templateTitle = "◈ 100%  ↓ 1023 KB/s"
        case .iconOnly:
            return 28
        case .iconAndSpeed:
            templateTitle = "↓ 1023 KB/s  ↑ 1023 KB/s"
        case .iconAndRAM:
            templateTitle = "100%"
        case .iconAndTemperature:
            templateTitle = "100°C"
        }
        let textWidth = ceil((templateTitle as NSString).size(withAttributes: [.font: font]).width)
        return textWidth + 28
    }

    // MARK: - 动态调整状态栏宽度

    func updateStatusItemWidth(metrics: SystemMetrics? = nil, style: MenuBarStyle? = nil, visible: Set<MenuBarMetric>? = nil, preferences: MenuBarPreferences? = nil) {
        guard let button = statusItem?.button else { return }
        let state = AppState.shared
        // @Published emits before the stored property changes; render the emitted value.
        let m = metrics ?? state.metrics
        let style = style ?? state.menuBarStyle
        let visible = visible ?? state.menuBarMetrics
        let preferences = preferences ?? state.menuBarPreferences
        let styleChanged = appliedMenuBarStyle != style
        if !styleChanged && style == .iconOnly {
            ensureStatusBarWindowInteractable()
            return
        }
        switch style {
        case .statsColumns:
            if styleChanged {
                button.title = ""
                button.image = nil
            }
            // 宽度随面板中打开的指标列变化。
            let display = menuBarStatusView ?? MenuBarStatusView(frame: button.bounds)
            display.visible = visible
            display.preferences = preferences
            display.metrics = m
            let effectiveHeight = max(button.bounds.height, NSStatusBar.system.thickness)
            let width = display.requiredWidth(height: effectiveHeight)
            if statusItem.length != width { statusItem.length = width }
            if display.superview == nil {
                display.wantsLayer = true
                display.layerContentsRedrawPolicy = .onSetNeedsDisplay
                display.autoresizingMask = [.width, .height]
                button.addSubview(display)
            }
            menuBarStatusView = display
            let frame = NSRect(x: 0, y: 0, width: width, height: max(button.bounds.height, effectiveHeight))
            if display.frame != frame { display.frame = frame }
        case .compact:
            releaseMenuBarStatusView()
            let title = "◈ \(m.ramPercent)%  ↓ \(m.menuBarDownloadFormatted)"
            if button.title != title { button.title = title }
        case .iconOnly:
            releaseMenuBarStatusView()
            if !button.title.isEmpty { button.title = "" }
        case .iconAndSpeed:
            releaseMenuBarStatusView()
            let title = "↓ \(m.menuBarDownloadFormatted)  ↑ \(m.menuBarUploadFormatted)"
            if button.title != title { button.title = title }
        case .iconAndRAM:
            releaseMenuBarStatusView()
            let title = "\(m.ramPercent)%"
            if button.title != title { button.title = title }
        case .iconAndTemperature:
            releaseMenuBarStatusView()
            let title = m.cpuTemperature.map { String(format: "%.0f°C", $0) } ?? "—"
            if button.title != title { button.title = title }
        }
        if style != .statsColumns {
            if styleChanged {
                button.image = BrandGlyph.templateImage(size: NSSize(width: 18, height: 16))
            }
            let fixedWidth = Self.fixedStatusItemWidth(for: style, button: button)
            if statusItem.length != fixedWidth {
                statusItem.length = fixedWidth
            }
        }
        if styleChanged {
            button.imagePosition = style == .iconOnly ? .imageOnly : .imageLeading
            button.toolTip = L10n.string("menubar.tooltip")
            appliedMenuBarStyle = style
        }
        ensureStatusBarWindowInteractable()
    }

    private func releaseMenuBarStatusView() {
        guard let existing = menuBarStatusView else { return }
        existing.releaseRasterCache()
        existing.removeFromSuperview()
        menuBarStatusView = nil
    }

    static func buildMinimalMainMenu() -> NSMenu {
        let mainMenu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: L10n.string("menu.quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windowMenu
        mainMenu.addItem(windowItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)
        return mainMenu
    }

    // MARK: - 交互事件

    @objc func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let isContextClick = event?.type == .rightMouseUp
            || event?.type == .rightMouseDown
            || ((event?.type == .leftMouseUp || event?.type == .leftMouseDown)
                && event?.modifierFlags.contains(.control) == true)
        if isContextClick {
            // 右键或 Control+左键快捷菜单（关于/官网/样式/更新/退出）
            showContextMenu(sender)
        } else {
            togglePopover()
        }
    }

    func togglePopover() {
        guard let button = statusItem?.button else { return }

        if popover?.isShown == true {
            popover?.performClose(nil)
            AppState.shared.isPopoverOpen = false
        } else {
            let popover = NSPopover()
            popover.behavior = (AutomationPolicy.allowsAcceptanceMode() && CommandLine.arguments.contains("--acceptance-cycle")) ? .applicationDefined : .transient
            popover.animates = false
            popover.delegate = self
            self.popover = popover
            let controller = NativePanelController(maximumHeight: min(800, (button.window?.screen?.visibleFrame.height ?? 860) - 60))
            controller.onPreferredSizeChange = { [weak popover] size in
                popover?.contentSize = size
            }
            _ = controller.view
            popover.contentViewController = controller
            popover.contentSize = controller.preferredContentSize
            AppState.shared.isPopoverOpen = true
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate()
        }
    }

    func showContextMenu(_ sender: NSStatusBarButton) {
        LoginItemManager.shared.refresh()
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: L10n.format("menu.version_format", UpdateManager.shared.currentVersion), action: #selector(showAboutAction), keyEquivalent: ""))
        menu.addItem(NSMenuItem.separator())

        // 菜单栏样式子菜单
        let styleParent = NSMenuItem(title: L10n.string("menu.style"), action: nil, keyEquivalent: "")
        let styleSubmenu = NSMenu()
        for style in MenuBarStyle.allCases {
            let item = NSMenuItem(title: style.title, action: #selector(changeMenuBarStyleAction(_:)), keyEquivalent: "")
            item.representedObject = style
            item.state = (AppState.shared.menuBarStyle == style) ? .on : .off
            styleSubmenu.addItem(item)
        }
        styleParent.submenu = styleSubmenu
        menu.addItem(styleParent)
        menu.addItem(NSMenuItem(title: L10n.string("menu.appearance_settings"), action: #selector(showMenuBarSettings), keyEquivalent: ","))

        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: L10n.string("menu.about"), action: #selector(showAboutAction), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: L10n.string("menu.website"), action: #selector(openWebsiteAction), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: L10n.string("menu.github"), action: #selector(openGitHubAction), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: L10n.string("menu.issues"), action: #selector(openIssuesAction), keyEquivalent: ""))

        menu.addItem(NSMenuItem.separator())
        let updateTitle = UpdateManager.shared.availableVersion.map { L10n.format("footer.update_to_format", $0) } ?? L10n.string("footer.check_updates")
        menu.addItem(NSMenuItem(title: updateTitle + "…", action: #selector(checkUpdateAction), keyEquivalent: "u"))
        let autoCheck = NSMenuItem(title: L10n.string("menu.auto_check_updates"), action: #selector(toggleAutoCheckAction), keyEquivalent: "")
        autoCheck.state = UpdateManager.shared.automaticallyChecks ? .on : .off
        autoCheck.isEnabled = UpdateManager.shared.isRunning
        menu.addItem(autoCheck)
        let loginItem = NSMenuItem(title: L10n.string("menu.login_item"), action: #selector(toggleLoginItemAction), keyEquivalent: "")
        let loginStatus = LoginItemManager.shared.snapshot.status
        loginItem.state = loginStatus == .requiresApproval ? .mixed : (loginStatus.isEnabled ? .on : .off)
        loginItem.isEnabled = loginStatus != .unavailable
        menu.addItem(loginItem)
        if loginStatus == .requiresApproval {
            menu.addItem(NSMenuItem(title: L10n.string("menu.login_item_approve"), action: #selector(openLoginItemSettingsAction), keyEquivalent: ""))
        }
        menu.addItem(NSMenuItem(title: L10n.string("menu.refresh"), action: #selector(refreshAction), keyEquivalent: "r"))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: L10n.string("menu.quit"), action: #selector(quitAction), keyEquivalent: "q"))

        if let onShowContextMenu {
            onShowContextMenu(menu)
            return
        }
        if popover?.isShown == true {
            popover?.performClose(nil)
            AppState.shared.isPopoverOpen = false
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    @objc private func showAboutAction() {
        AppState.shared.showAbout = true
        if popover?.isShown != true {
            togglePopover()
        }
    }

    @objc private func showMenuBarSettings() {
        if let menuBarSettings { menuBarSettings.showWindow(nil); NSApp.activate(); return }
        let controller = MenuBarSettingsController()
        controller.onClose = { [weak self] in
            self?.menuBarSettings = nil
            malloc_zone_pressure_relief(nil, 0)
        }
        menuBarSettings = controller
        controller.showWindow(nil)
        NSApp.activate()
        DispatchQueue.main.async {
            malloc_zone_pressure_relief(nil, 0)
        }
    }

    @objc private func changeMenuBarStyleAction(_ sender: NSMenuItem) {
        if let style = sender.representedObject as? MenuBarStyle {
            AppState.shared.menuBarStyle = style
            updateStatusItemWidth()
        }
    }

    @objc private func openWebsiteAction() {
        NSWorkspace.shared.open(URL(string: "https://aethernative.com")!)
    }

    @objc private func openGitHubAction() {
        NSWorkspace.shared.open(URL(string: "https://github.com/bcblr1993/AetherSwitch")!)
    }

    @objc private func openIssuesAction() {
        NSWorkspace.shared.open(URL(string: "https://github.com/bcblr1993/AetherSwitch/issues")!)
    }

    @objc private func checkUpdateAction() {
        UpdateManager.shared.checkForUpdates()
    }

    @objc private func toggleAutoCheckAction() {
        UpdateManager.shared.automaticallyChecks.toggle()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        LoginItemManager.shared.refresh()
        if AppState.shared.keepAwakeAllowLidClose && AppState.shared.keepAwakeStatus.lidCloseHelperStatus == .requiresApproval {
            AppState.shared.refreshLidCloseHelperStatus()
        }
    }

    @objc private func toggleLoginItemAction() {
        let manager = LoginItemManager.shared
        manager.setEnabled(manager.snapshot.status == .disabled)
        if let error = manager.snapshot.error {
            NSApp.activate()
            let alert = NSAlert()
            alert.messageText = L10n.string("alert.login_item_failed")
            alert.informativeText = error
            alert.runModal()
        }
    }

    @objc private func openLoginItemSettingsAction() { LoginItemManager.shared.openSystemSettings() }

    @objc private func refreshAction() {
        AppState.shared.refreshFull()
    }

    @objc private func quitAction() {
        NSApplication.shared.terminate(nil)
    }

    // MARK: - NSPopoverDelegate

    func popoverWillShow(_ notification: Notification) {
        AppState.shared.isPopoverOpen = true
    }

    func popoverDidClose(_ notification: Notification) {
        AppState.shared.isPopoverOpen = false
        AppState.shared.showAbout = false
        (popover?.contentViewController as? NativePanelController)?.prepareForClose()
        popover?.contentViewController = nil
        popover = nil
        Palette.clearSymbolCache()
        malloc_zone_pressure_relief(nil, 0)
    }
}
