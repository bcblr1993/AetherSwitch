import XCTest
import AppKit
@testable import ControlLite

final class UIStyleRefactorTests: XCTestCase {
    @MainActor
    func testPanelWidthAndGlassPillSegmentedControl() {
        XCTAssertEqual(NativePanelController.panelWidth, 320)

        let tabs = GlassPillSegmentedControl(
            labels: ["概览", "CPU", "GPU", "内存", "磁盘", "网络", "电池"],
            trackingMode: .selectOne,
            target: nil,
            action: nil
        )
        XCTAssertLessThanOrEqual(tabs.fittingSize.width, 270)
        XCTAssertEqual(tabs.fittingSize.height, 28, accuracy: 0.5)
        tabs.selectedSegment = 2
        XCTAssertEqual(tabs.selectedSegment, 2)
        tabs.selectedSegment = -1
        XCTAssertEqual(tabs.selectedSegment, -1)
    }

    @MainActor
    func testPaletteSurfaceAndRadiusTokensAdaptCleanly() {
        XCTAssertEqual(Palette.Radius.xs, 8)
        XCTAssertEqual(Palette.Radius.sm, 10)
        XCTAssertEqual(Palette.Radius.md, 12)
        XCTAssertEqual(Palette.Radius.lg, 14)

        let dynamicColors: [NSColor] = [
            Palette.cardFill,
            Palette.cardHoverFill,
            Palette.cardStroke,
            Palette.cardTopHighlight,
            Palette.hairlineDivider,
            Palette.segmentTrackFill,
            Palette.segmentThumbFill,
            Palette.segmentHoverFill,
            Palette.controlPillFill,
            Palette.controlPillHoverFill,
            Palette.track,
            Palette.gridLine,
            Palette.wiredAccent
        ]
        for appearanceName in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = NSAppearance(named: appearanceName)!
            appearance.performAsCurrentDrawingAppearance {
                for color in dynamicColors {
                    XCTAssertNotNil(color.usingColorSpace(.sRGB))
                }
            }
        }
    }

    @MainActor
    func testAllTabsAndSettingsRenderCleanlyInBothLanguagesAndAppearances() throws {
        let defaults = InMemoryUserDefaults()
        let state = AppState(defaults: defaults, startMonitoring: false)
        var metrics = SystemMetrics()
        metrics.cpuUsage = 34
        metrics.cpuUserUsage = 24
        metrics.cpuSystemUsage = 10
        metrics.cpuIdleUsage = 66
        metrics.cpuTemperature = 54
        metrics.cpuHistory = [22, 28, 30, 35, 34]
        metrics.cpuCoreLoads = [32, 20, 48, 42, 18, 12, 55, 40]
        metrics.cpuCoreKinds = [.efficiency, .efficiency, .performance, .performance, .efficiency, .efficiency, .performance, .performance]
        metrics.gpuAvailable = true
        metrics.gpuUsage = 18
        metrics.gpuRenderAvailable = true
        metrics.gpuRenderUsage = 16
        metrics.gpuTilerAvailable = true
        metrics.gpuTilerUsage = 8
        metrics.gpuCoreCount = 24
        metrics.gpuHistory = [10, 14, 18]
        metrics.ramPercent = 66
        metrics.ramUsedGB = 42.3
        metrics.ramTotalGB = 64
        metrics.ramAppGB = 24.5
        metrics.ramWiredGB = 6.2
        metrics.ramCompressedGB = 4.1
        metrics.ramPressureCode = 1
        metrics.ramPressureLevel = "正常"
        metrics.ramHistory = [62, 64, 66]
        metrics.diskPercent = 72
        metrics.diskUsedGB = 665
        metrics.diskTotalGB = 926
        metrics.diskIOAvailable = true
        metrics.diskReadBytesSec = 2_400_000
        metrics.diskWriteBytesSec = 950_000
        metrics.diskReadHistory = [1_200_000, 2_400_000]
        metrics.diskWriteHistory = [600_000, 950_000]
        metrics.netDownloadBytesSec = 571 * 1024
        metrics.netUploadBytesSec = 36 * 1024
        metrics.topProcessesAvailable = true
        metrics.topProcessesPending = false
        metrics.cpuTopProcesses = [
            ProcessUsageItem(name: "Xcode", valueString: "18.4%", pid: 101),
            ProcessUsageItem(name: "WindowServer", valueString: "11.2%", pid: 102)
        ]
        metrics.ramTopProcesses = [
            ProcessUsageItem(name: "Xcode", valueString: "4.2 GB", pid: 101),
            ProcessUsageItem(name: "Safari", valueString: "1.8 GB", pid: 103)
        ]
        metrics.battery.available = true
        metrics.battery.percentage = 84
        metrics.accessoryBatteries = [
            AccessoryBattery(id: "trackpad-1", name: "Magic Trackpad", category: .trackpad, percent: 76, isCharging: false)
        ]
        var switches = SwitchStates()
        switches.isKeepAwakeActive = true
        switches.isHiddenFilesVisible = true
        switches.isDarkModeActive = true
        state.updateForSnapshot(metrics: metrics, switches: switches)

        for lang in ["zh-Hans", "en"] {
            L10n.overrideLanguageForTesting = lang
            let controller = NativePanelController(state: state, maximumHeight: 800)
            let root = controller.view
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: controller.preferredContentSize),
                styleMask: .borderless,
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            defer { window.contentViewController = nil; window.close() }
            window.contentViewController = controller

            let auditDir = ProcessInfo.processInfo.environment["AETHERSWITCH_CAPTURE_UI_AUDIT_DIR"]
            for appearanceName in [NSAppearance.Name.aqua, .darkAqua] {
                let isDark = appearanceName == .darkAqua
                let appearanceTag = isDark ? "dark" : "light"
                let appearance = NSAppearance(named: appearanceName)!
                window.appearance = appearance
                root.wantsLayer = true
                root.layer?.cornerRadius = 12
                root.layer?.cornerCurve = .continuous
                root.layer?.backgroundColor = (
                    isDark ? NSColor(srgbRed: 0.11, green: 0.115, blue: 0.13, alpha: 1) : NSColor(srgbRed: 0.945, green: 0.95, blue: 0.965, alpha: 1)
                ).cgColor
                for tab in ["overview", "cpu", "gpu", "ram", "disk", "network", "battery"] {
                    state.showAbout = false
                    state.selectedTab = tab
                    window.setContentSize(controller.preferredContentSize)
                    root.layoutSubtreeIfNeeded()
                    window.displayIfNeeded()
                    XCTAssertEqual(controller.preferredContentSize.width, 320, accuracy: 0.5)
                    XCTAssertLessThanOrEqual(controller.preferredContentSize.height, 800.5)
                    if let auditDir, lang == "zh-Hans", ["overview", "cpu", "ram", "disk", "network", "battery"].contains(tab) {
                        if let rep = root.bitmapImageRepForCachingDisplay(in: root.bounds) {
                            appearance.performAsCurrentDrawingAppearance { root.cacheDisplay(in: root.bounds, to: rep) }
                            if let data = rep.representation(using: .png, properties: [:]) {
                                try data.write(to: URL(fileURLWithPath: auditDir).appendingPathComponent("\(tab)-\(appearanceTag).png"))
                            }
                        }
                    }
                }
                state.showAbout = true
                window.setContentSize(controller.preferredContentSize)
                root.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                XCTAssertLessThanOrEqual(controller.preferredContentSize.height, 800.5)
                if let auditDir, lang == "zh-Hans" {
                    if let rep = root.bitmapImageRepForCachingDisplay(in: root.bounds) {
                        appearance.performAsCurrentDrawingAppearance { root.cacheDisplay(in: root.bounds, to: rep) }
                        if let data = rep.representation(using: .png, properties: [:]) {
                            try data.write(to: URL(fileURLWithPath: auditDir).appendingPathComponent("about-\(appearanceTag).png"))
                        }
                    }
                }
                if let auditDir, lang == "zh-Hans" {
                    let settings = MenuBarSettingsController(state: state)
                    defer { settings.window?.close() }
                    if let settingsWin = settings.window, let contentView = settingsWin.contentView {
                        settingsWin.appearance = appearance
                        contentView.appearance = appearance
                        contentView.wantsLayer = true
                        contentView.layer?.backgroundColor = (
                            isDark ? NSColor(srgbRed: 0.12, green: 0.125, blue: 0.14, alpha: 1) : NSColor(srgbRed: 0.945, green: 0.95, blue: 0.965, alpha: 1)
                        ).cgColor
                        contentView.layoutSubtreeIfNeeded()
                        contentView.displayIfNeeded()
                        if let rep = contentView.bitmapImageRepForCachingDisplay(in: contentView.bounds) {
                            appearance.performAsCurrentDrawingAppearance { contentView.cacheDisplay(in: contentView.bounds, to: rep) }
                            if let data = rep.representation(using: .png, properties: [:]) {
                                try data.write(to: URL(fileURLWithPath: auditDir).appendingPathComponent("settings-\(appearanceTag).png"))
                            }
                        }
                    }
                }
            }
        }
        L10n.overrideLanguageForTesting = nil
    }
}
