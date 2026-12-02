import XCTest
import AppKit
import AppIntents
import os
@testable import ControlLite

private final class FailingLoginItemService: LoginItemService {
    var status: LoginItemStatus = .disabled
    func register() throws {
        throw NSError(domain: "AetherSwitchTest", code: 42, userInfo: [NSLocalizedDescriptionKey: "Operation not permitted"])
    }
    func unregister() throws {}
}

private final class DummyBrightnessProbe: BrightnessHardware, Sendable {
    let items: [BrightnessDisplay]
    init(_ items: [BrightnessDisplay]) { self.items = items }
    func discover() async -> [BrightnessDisplay] { items }
    func setBrightness(_ value: Double, displays: [BrightnessDisplay]) async -> [BrightnessDisplay] { displays }
    func readNativeBrightness(displays: [BrightnessDisplay]) async -> [BrightnessDisplay] { [] }
}

final class V200L10nAndIntentsTests: XCTestCase {

    private let cjkRegex = try! NSRegularExpression(pattern: "[\\u4e00-\\u9fff]")

    private func assertNoCJK(_ text: String, context: String, file: StaticString = #filePath, line: UInt = #line) {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        XCTAssertNil(cjkRegex.firstMatch(in: text, range: range), "\(context) leaked CJK text in English mode: \(text)", file: file, line: line)
    }

    override func tearDown() {
        L10n.overrideLanguageForTesting = nil
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                UpdateManager.shared.setVersionForSnapshot(version: "1.0.0", availableVersion: nil)
            }
        }
        super.tearDown()
    }

    @MainActor
    func testEnglishModeEmitsZeroCJKAcrossCoreStatusUptimeBrightnessLoginItemUpdateTablesAndIntents() async throws {
        L10n.overrideLanguageForTesting = "en"

        // 1. All 4 ThermalStates via HardwareMath -> L10n.localizeCoreStatus
        for state in [ProcessInfo.ThermalState.nominal, .fair, .serious, .critical] {
            let raw = HardwareMath.thermalStateDescription(state).label
            let localized = L10n.localizeCoreStatus(raw)
            assertNoCJK(localized, context: "ThermalState \(state)")
            XCTAssertNotEqual(localized, raw, "ThermalState '\(raw)' must translate in English mode")
        }

        // 2. Uptime formatting in SystemMonitor & L10n
        assertNoCJK(SystemMonitor.formatUptime(seconds: 3 * 86400 + 5 * 3600 + 120), context: "Uptime days")
        assertNoCJK(SystemMonitor.formatUptime(seconds: 2 * 3600 + 15 * 60), context: "Uptime hours")
        assertNoCJK(L10n.localizeUptime("2天4小时"), context: "localizeUptime days")
        assertNoCJK(L10n.localizeUptime("0小时18分"), context: "localizeUptime hours")

        // 3. BrightnessManager.Snapshot.message across all branches
        var s = BrightnessManager.Snapshot()
        assertNoCJK(s.message, context: "Brightness loading")
        s.hasRefreshed = true
        assertNoCJK(s.message, context: "Brightness empty")
        s.displays = [BrightnessDisplay(id: 1, name: L10n.string("brightness.builtin_display"), control: .native, value: 0.4, issue: L10n.string("brightness.error.ddc_unreadable"), isBuiltIn: true)]
        assertNoCJK(s.message, context: "Brightness issue")
        s.displays = [BrightnessDisplay(id: 2, name: "External", control: .ddc, value: 0.0, isBacklightOff: true)]
        assertNoCJK(s.message, context: "Brightness backlight off")
        s.displays = [BrightnessDisplay(id: 2, name: "External", control: .ddc, value: 0.0, isSoftwareBlackout: true)]
        assertNoCJK(s.message, context: "Brightness software blackout")
        s.displays = [BrightnessDisplay(id: 1, name: L10n.string("brightness.builtin_display"), control: .native, value: 0.4)]
        s.systemObservationUnavailable = true
        assertNoCJK(s.message, context: "Brightness system sync unavailable")
        s.systemObservationUnavailable = false
        s.displays = [
            BrightnessDisplay(id: 1, name: "Built-in", control: .native, value: 0.2),
            BrightnessDisplay(id: 2, name: "Ext", control: .ddc, value: 0.8)
        ]
        assertNoCJK(s.message, context: "Brightness differs")
        s.displays[1].value = 0.2
        assertNoCJK(s.message, context: "Brightness synced")

        // 4. LoginItemManager & UpdateManager
        let loginReq = LoginItemManager(service: FailingLoginItemService())
        loginReq.setEnabled(true)
        assertNoCJK(loginReq.snapshot.message ?? "", context: "LoginItem error")

        UpdateManager.shared.setVersionForSnapshot(version: "2.0.0", availableVersion: nil)
        assertNoCJK(UpdateManager.shared.checkTitle, context: "UpdateManager checkTitle default")
        UpdateManager.shared.setVersionForSnapshot(version: "2.0.0", availableVersion: "2.1.0")
        assertNoCJK(UpdateManager.shared.checkTitle, context: "UpdateManager checkTitle available")

        // 5. DetailRowsView disk & network default empty metrics
        let emptyMetrics = SystemMetrics()
        let diskTable = DetailRowsView(kind: "disk", metrics: emptyMetrics)
        let netTable = DetailRowsView(kind: "network", metrics: emptyMetrics)
        for row in diskTable.entriesForTesting {
            assertNoCJK(row.0, context: "Disk detail key")
            assertNoCJK(row.1, context: "Disk detail value")
        }
        for row in netTable.entriesForTesting {
            assertNoCJK(row.0, context: "Net detail key")
            assertNoCJK(row.1, context: "Net detail value")
        }

        // 6. All 3 AppIntents execution outputs in English mode
        var snap = SystemMetrics()
        snap.cpuUsage = 18.0
        snap.cpuTemperature = 44.0
        snap.thermalStateLevel = HardwareMath.thermalStateDescription(.fair).label
        snap.battery.available = true
        snap.battery.percentage = 77
        snap.battery.charging = true
        let frozenSnap = snap
        let env = AetherSwitchIntentEnvironment(
            setKeepAwake: { enabled, duration, lowBat in
                KeepAwakeStatus(isActive: enabled, duration: duration, lowBatteryAutoRelease: lowBat)
            },
            isKeepAwakeActive: { false },
            isDesktopHidden: { false },
            setDesktopHidden: { $0 },
            sampleSystemMetrics: { frozenSnap }
        )

        assertNoCJK(EnableKeepAwakeIntent(duration: .minutes30, lowBatteryAutoRelease: true).execute(using: env), context: "EnableKeepAwakeIntent ok")
        let failEnv = AetherSwitchIntentEnvironment(
            setKeepAwake: { _, duration, lowBat in KeepAwakeStatus(isActive: false, duration: duration, lowBatteryAutoRelease: lowBat) },
            isKeepAwakeActive: { false },
            isDesktopHidden: { false },
            setDesktopHidden: { $0 },
            sampleSystemMetrics: { frozenSnap }
        )
        assertNoCJK(EnableKeepAwakeIntent().execute(using: failEnv), context: "EnableKeepAwakeIntent fail")
        assertNoCJK(TogglePresentationModeIntent(enabled: true).execute(using: env), context: "TogglePresentation on")
        assertNoCJK(TogglePresentationModeIntent(enabled: false).execute(using: env), context: "TogglePresentation off")
        assertNoCJK(GetSystemSnapshotIntent().execute(using: env), context: "GetSystemSnapshotIntent")
    }

    @MainActor
    func testRuntimeAcceptanceFindsLoginSwitchInEnglishMode() {
        L10n.overrideLanguageForTesting = "en"
        let state = AppState(defaults: InMemoryUserDefaults(), startMonitoring: false)
        let controller = NativePanelController(state: state)
        XCTAssertNotNil(
            RuntimeAcceptance.findLoginItemSwitch(in: controller.view),
            "RuntimeAcceptance must locate login item NSSwitch even when running under English locale"
        )
    }

    func testIntentPerformInvokesOnStateChangedHook() async throws {
        let synced = OSAllocatedUnfairLock(initialState: false)
        let env = AetherSwitchIntentEnvironment(
            setKeepAwake: { enabled, duration, lowBat in
                KeepAwakeStatus(isActive: enabled, duration: duration, lowBatteryAutoRelease: lowBat)
            },
            isKeepAwakeActive: { false },
            isDesktopHidden: { false },
            setDesktopHidden: { $0 },
            sampleSystemMetrics: { SystemMetrics() },
            onStateChanged: { @MainActor in
                synced.withLock { $0 = true }
            }
        )

        _ = try await AetherSwitchIntentEnvironment.withOverride(env) {
            try await TogglePresentationModeIntent(enabled: true).perform()
        }
        XCTAssertTrue(synced.withLock { $0 }, "Intent perform() must invoke onStateChanged to keep AppState in sync")
    }
}
