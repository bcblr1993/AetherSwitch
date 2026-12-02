import XCTest
import AppKit
import os
@testable import ControlLite

private final class UIFakeFinderControl: FinderControlling, @unchecked Sendable {
    private let lock = NSLock()
    var desktopHidden = false
    var hiddenFilesVisible = false
    private(set) var toggleCount = 0

    func isDesktopHidden() -> Bool { lock.lock(); defer { lock.unlock() }; return desktopHidden }
    func isHiddenFilesVisible() -> Bool { lock.lock(); defer { lock.unlock() }; return hiddenFilesVisible }
    func write(_ key: String, value: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        toggleCount += 1
        if key == "CreateDesktop" { desktopHidden = !value }
        if key == "AppleShowAllFiles" { hiddenFilesVisible = value }
        return true
    }
    func restart() {}
}

private final class UIFakeDarkModeControl: DarkModeControlling, @unchecked Sendable {
    private let lock = NSLock()
    var dark = false
    private(set) var toggleCount = 0
    func isDarkModeActive() -> Bool { lock.lock(); defer { lock.unlock() }; return dark }
    func setDarkMode(_ enabled: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        toggleCount += 1
        dark = enabled
        return true
    }
}

private final class UIFakeAssertionControl: KeepAwakeAssertionControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var nextID: IOPMAssertionID = 700
    func createAssertion(type: String, name: String, timeout: TimeInterval?) -> IOPMAssertionID? {
        lock.lock(); defer { lock.unlock() }
        let id = nextID; nextID += 1; return id
    }
    func releaseAssertion(_ id: IOPMAssertionID) {}
}

private final class UIFakePowerMonitor: PowerSourceMonitoring, @unchecked Sendable {
    func currentPowerState() -> PowerSourceState { PowerSourceState(isOnBattery: false, batteryPercentage: 100) }
    func startObserving(_ onChange: @escaping @Sendable (PowerSourceState) -> Void) {}
    func stopObserving() {}
}

final class V200UILayoutMemoryA11yTests: XCTestCase {

    override func tearDown() {
        L10n.overrideLanguageForTesting = nil
        super.tearDown()
    }

    @MainActor
    private func descendants(of view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants(of: $0) }
    }

    // MARK: - P0-5: Per-Display Drawer Scrolling & Zero Clipping

    @MainActor
    func testExpandedEightDisplayDrawerScrollsWithin520ptAndDoesNotClipFooterOrLoginSwitch() throws {
        let state = AppState(defaults: InMemoryUserDefaults(), startMonitoring: false)
        state.selectedTab = "overview"
        state.displayBrightnessRows = (1...8).map { idx in
            DisplayBrightnessItem(
                id: CGDirectDisplayID(idx),
                name: idx == 1 ? "Built-in Display" : "External Studio Display \(idx)",
                isBuiltIn: idx == 1,
                brightness: 0.65,
                supportsControl: true
            )
        }

        let controller = NativePanelController(state: state, maximumHeight: 520)
        let root = controller.view
        let brightnessSection = try XCTUnwrap(descendants(of: root).compactMap { $0 as? BrightnessControlSectionView }.first)
        brightnessSection.setDrawerExpanded(true)
        root.layoutSubtreeIfNeeded()

        XCTAssertLessThanOrEqual(controller.preferredContentSize.height, 520.5)
        XCTAssertLessThanOrEqual(root.frame.height, 520.5)
        XCTAssertNotNil(brightnessSection.drawerScrollViewForTesting, "Large multi-display drawer must embed its sliders inside an internal NSScrollView")

        let loginSwitch = try XCTUnwrap(RuntimeAcceptance.findLoginItemSwitch(in: root))
        let loginRect = loginSwitch.convert(loginSwitch.bounds, to: root)
        XCTAssertGreaterThanOrEqual(loginRect.height, 14, "Login item switch must not be squashed")
        XCTAssertLessThanOrEqual(loginRect.maxY, root.bounds.height + 0.5, "Login item switch must not be clipped below panel bounds")

        let quitButton = try XCTUnwrap(descendants(of: root).compactMap { $0 as? NSButton }.first {
            $0.title == L10n.string("footer.quit")
        })
        let quitRect = quitButton.convert(quitButton.bounds, to: root)
        XCTAssertGreaterThanOrEqual(quitRect.height, max(13.0, quitButton.fittingSize.height - 0.5), "Footer button must not be squashed")
        XCTAssertLessThanOrEqual(quitRect.maxY, root.bounds.height + 0.5, "Footer must not be clipped out of panel bounds")

        brightnessSection.setDrawerExpanded(false)
        XCTAssertNil(brightnessSection.drawerScrollViewForTesting, "Collapsing drawer must tear down its scroll view cleanly")
    }

    // MARK: - P1-8 & P2-6: AppKit Real Font Pixel Width Zero-Truncation Regression

    @MainActor
    func testNoTextTruncationAcrossTabsCardsStripSwitchAndSettingsAt253ptAnd270pt() throws {
        for lang in ["zh-Hans", "en"] {
            L10n.overrideLanguageForTesting = lang
            var m = SystemMetrics()
            m.cpuUsage = 88.0
            m.cpuUserUsage = 65.0
            m.cpuSystemUsage = 23.0
            m.cpuTemperature = 88.0
            m.thermalStateLevel = HardwareMath.thermalStateDescription(.fair).label
            m.thermalStateCode = 1
            m.fanRPMs = [1850, 2050]
            m.ramSwapUsedMB = 4200
            m.uptimeString = "12天18小时"
            m.diskVolumeName = "启动磁盘"
            let state = AppState(
                defaults: InMemoryUserDefaults(),
                startMonitoring: false,
                powerStateProvider: { true },
                thermalStateProvider: { .serious }
            )
            var swState = SwitchStates()
            swState.isKeepAwakeActive = true
            state.updateForSnapshot(metrics: m, switches: swState)

            let controller = NativePanelController(state: state)
            let root = controller.view
            root.layoutSubtreeIfNeeded()

            // 1. 7-Tab NSSegmentedControl must fit inside 270pt without clipping
            let tabs = try XCTUnwrap(descendants(of: root).compactMap { $0 as? NSSegmentedControl }.first)
            XCTAssertLessThanOrEqual(tabs.fittingSize.width, 270.0, "[\(lang)] 7-segment tab bar (\(tabs.fittingSize.width)pt) overflows 270pt")

            // 2. CPU overview card detail line fits inside legacy-scroller 253pt half-tile (122.5pt)
            let cpuTile = DashboardMetricView(kind: 0, metrics: m)
            XCTAssertTrue(cpuTile.fitsDetailWithoutTruncation(tileWidth: 122.5), "[\(lang)] CPU card detail overflows 122.5pt legacy tile")

            // 3. System strip wraps cleanly so every line fits inside 253pt (223pt text width)
            let stripSummary = SystemStatusStripSummary.make(from: m, isPowerSavingSamplingActive: true)
            let stripLines = DashboardSystemStripView.wrappedLines(for: stripSummary, availableWidth: 223.0)
            XCTAssertFalse(stripLines.isEmpty)
            for line in stripLines {
                let lineW = ceil((line as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)]).width)
                XCTAssertLessThanOrEqual(lineW, 223.0, "[\(lang)] Status strip line overflows 223pt: \(line)")
            }

            // 4. Keep-awake descriptions fit inside 253pt switch card
            let sw = DashboardSwitchView(index: 0)
            sw.frame = NSRect(x: 0, y: 0, width: 253, height: 42)
            sw.active = true
            sw.keepAwakeStatus = KeepAwakeStatus(isActive: true, duration: .hours2, expiresAt: Date().addingTimeInterval(7199), lowBatteryAutoRelease: true, lowBatteryThreshold: 20)
            XCTAssertTrue(sw.fitsDescriptionWithoutTruncation(), "[\(lang)] Active countdown overflows 253pt switch card: \(sw.currentDescription)")

            sw.active = false
            sw.keepAwakeStatus = KeepAwakeStatus(isActive: false, duration: .hours1, expiresAt: nil, lowBatteryAutoRelease: true, lowBatteryThreshold: 20, lastReleaseReason: .lowBattery)
            XCTAssertTrue(sw.fitsDescriptionWithoutTruncation(), "[\(lang)] Low-battery release description overflows 253pt switch card: \(sw.currentDescription)")

            // 5. Settings color popup width >= "Memory Pressure" width
            let settings = MenuBarSettingsController(state: state)
            let colorPopups = descendants(of: try XCTUnwrap(settings.window?.contentView)).compactMap { $0 as? NSPopUpButton }.filter { popup in
                popup.itemArray.contains { $0.title == L10n.string("menubar.color.pressure") }
            }
            let pressurePopup = try XCTUnwrap(colorPopups.first)
            XCTAssertGreaterThanOrEqual(pressurePopup.frame.width, 124.0, "[\(lang)] Color popup must be wide enough for Memory Pressure")
            settings.window?.close()
        }
    }

    // MARK: - P0-3 UI: Keep Awake Restart Status Description Accuracy

    @MainActor
    func testKeepAwakeDescriptionDoesNotFalselyClaimTimedDurationForIndefiniteAssertion() {
        L10n.overrideLanguageForTesting = "en"
        let sw = DashboardSwitchView(index: 0)
        sw.active = true
        sw.keepAwakeDuration = .oneHour // User's previous preset in popup
        sw.keepAwakeStatus = KeepAwakeStatus(
            isActive: true,
            duration: .indefinite,
            expiresAt: nil,
            lowBatteryAutoRelease: true,
            lowBatteryThreshold: 20
        )
        XCTAssertEqual(sw.currentDescription, L10n.string("switch.keep_awake.on"))
    }

    // MARK: - P1-9: VoiceOver Custom Actions & Focus Restoration

    @MainActor
    func testKeepAwakeSwitchExposesCustomActionsAndDrawerRestoresKeyboardFocus() throws {
        L10n.overrideLanguageForTesting = "en"
        let state = AppState(defaults: InMemoryUserDefaults(), startMonitoring: false)
        state.displayBrightnessRows = [
            DisplayBrightnessItem(id: 1, name: "Built-in", isBuiltIn: true, brightness: 0.5, supportsControl: true),
            DisplayBrightnessItem(id: 2, name: "External", isBuiltIn: false, brightness: 0.7, supportsControl: true)
        ]

        let controller = NativePanelController(state: state)
        let root = controller.view
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 640), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = root
        defer { window.close() }

        let keepAwakeSwitch = try XCTUnwrap(descendants(of: root).compactMap { $0 as? DashboardSwitchView }.first { $0.index == 0 })
        let actions = keepAwakeSwitch.accessibilityCustomActions() ?? []
        XCTAssertTrue(actions.contains { $0.name == KeepAwakePreset.thirtyMinutes.title })
        XCTAssertTrue(actions.contains { $0.name == L10n.string("keep_awake.auto_release_low_battery") })

        let brightnessSection = try XCTUnwrap(descendants(of: root).compactMap { $0 as? BrightnessControlSectionView }.first)
        brightnessSection.setDrawerExpanded(true)
        root.layoutSubtreeIfNeeded()

        let sliders = descendants(of: brightnessSection).compactMap { $0 as? NSSlider }
        XCTAssertGreaterThanOrEqual(sliders.count, 3) // master + 2 per-display
        XCTAssertTrue(window.makeFirstResponder(sliders.last))

        brightnessSection.setDrawerExpanded(false)
        let toggle = try XCTUnwrap(descendants(of: brightnessSection).compactMap { $0 as? NSButton }.first {
            $0.accessibilityLabel() == L10n.string("brightness.per_display_toggle")
        })
        XCTAssertTrue(window.firstResponder === toggle, "Collapsing drawer while a per-display slider was focused must return focus to drawerToggleButton")
    }

    // MARK: - P1-7: Memory Peak Optimizations

    @MainActor
    func testMemoryPeakOptimizationsQuantizeBarPieAndSuppressPrepareForCloseRedraw() {
        var m1 = SystemMetrics()
        m1.cpuUsage = 12.31
        var m2 = SystemMetrics()
        m2.cpuUsage = 12.34
        var prefs = MenuBarPreferences()
        prefs[.cpu].widget = .bar
        let key1 = MenuBarStatusView.renderingKey(m1, visible: [.cpu], preferences: prefs)
        let key2 = MenuBarStatusView.renderingKey(m2, visible: [.cpu], preferences: prefs)
        XCTAssertEqual(key1, key2, "Bar/Pie widgets should quantize to 1% steps to avoid jitter redraws")

        let card = DashboardCardView(frame: NSRect(x: 0, y: 0, width: 100, height: 60))
        card.wantsLayer = true
        card.display()
        XCTAssertTrue(card.hasBackingImageForTesting)
        card.releaseBackingImage(markNeedsDisplay: false)
        XCTAssertFalse(card.hasBackingImageForTesting)
        XCTAssertFalse(card.needsDisplay, "Closing panel must release backing image without immediately requesting redraw")
    }

    // MARK: - P2-6 & P2-7: MainMenu Shortcuts, Background Interval Sync & AppState Injection

    @MainActor
    func testSettingsWindowSyncsBackgroundIntervalAndAppStateUsesInjectedSwitchManager() async {
        let defaults = InMemoryUserDefaults()
        let finder = UIFakeFinderControl()
        let dark = UIFakeDarkModeControl()
        let switchMgr = SwitchManager(
            defaults: defaults,
            finder: finder,
            darkMode: dark,
            assertionControl: UIFakeAssertionControl(),
            powerSourceMonitor: UIFakePowerMonitor(),
            scheduleExpiryCallback: false
        )

        let state = AppState(defaults: defaults, startMonitoring: false, switchManager: switchMgr)
        XCTAssertTrue(state.keepAwakeAutoReleaseOnLowBattery, "Auto-release low battery must default to true cleanly matching SwitchManager")

        state.toggleHideDesktop()
        state.toggleDarkMode()
        for _ in 0..<200 {
            if finder.toggleCount > 0 && dark.toggleCount > 0 { break }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertGreaterThan(finder.toggleCount, 0, "AppState.toggleHideDesktop must use injected switchMgr")
        XCTAssertGreaterThan(dark.toggleCount, 0, "AppState.toggleDarkMode must use injected switchMgr")

        let settings = MenuBarSettingsController(state: state)
        state.backgroundInterval = 10.0
        XCTAssertEqual(settings.selectedRefreshIntervalForTesting, 10.0, accuracy: 0.01)
        settings.window?.close()

        let menu = AppDelegate.buildMinimalMainMenu()
        let hasClose = menu.items.flatMap { $0.submenu?.items ?? [] }.contains { $0.keyEquivalent == "w" }
        let hasQuit = menu.items.flatMap { $0.submenu?.items ?? [] }.contains { $0.keyEquivalent == "q" }
        XCTAssertTrue(hasClose && hasQuit, "Minimal main menu must wire Cmd+W and Cmd+Q")
    }
}
