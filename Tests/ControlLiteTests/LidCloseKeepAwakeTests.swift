import XCTest
import AppKit
import IOKit.pwr_mgt
import os
import AetherSwitchPowerShared
@testable import ControlLite

private final class LidFakeAssertionControl: KeepAwakeAssertionControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var nextID: IOPMAssertionID = 900
    private(set) var released: [IOPMAssertionID] = []

    func createAssertion(type: String, name: String, timeout: TimeInterval?) -> IOPMAssertionID? {
        lock.lock()
        defer { lock.unlock() }
        let id = nextID
        nextID += 1
        return id
    }

    func releaseAssertion(_ id: IOPMAssertionID) {
        lock.lock()
        defer { lock.unlock() }
        released.append(id)
    }
}

private final class LidFakePowerMonitor: PowerSourceMonitoring, @unchecked Sendable {
    private let lock = NSLock()
    private var state = PowerSourceState(isOnBattery: false, batteryPercentage: 85)
    private var observer: (@Sendable (PowerSourceState) -> Void)?

    func currentPowerState() -> PowerSourceState {
        lock.lock()
        defer { lock.unlock() }
        return state
    }

    func startObserving(_ onChange: @escaping @Sendable (PowerSourceState) -> Void) {
        lock.lock()
        observer = onChange
        lock.unlock()
    }

    func stopObserving() {
        lock.lock()
        observer = nil
        lock.unlock()
    }

    func emit(_ newState: PowerSourceState) {
        let cb: (@Sendable (PowerSourceState) -> Void)?
        lock.lock()
        state = newState
        cb = observer
        lock.unlock()
        cb?(newState)
    }
}

private struct LidNoopFinder: FinderControlling {
    func isDesktopHidden() -> Bool { false }
    func isHiddenFilesVisible() -> Bool { false }
    func write(_ key: String, value: Bool) -> Bool { true }
    func restart() {}
}

private struct LidNoopDarkMode: DarkModeControlling {
    func isDarkModeActive() -> Bool { false }
    func setDarkMode(_ enabled: Bool) -> Bool { true }
}

private final class FakeLidCloseController: LidCloseSleepControlling, @unchecked Sendable {
    private let lock = NSLock()
    let supportsLidClose: Bool
    private var _helperStatus: LidCloseHelperStatus
    private var _registerResult: Result<LidCloseHelperStatus, LidCloseSleepError>?
    private var _setSleepDisabledResult: Result<Void, LidCloseSleepError> = .success(())
    private var _onUnexpectedDisconnect: (@Sendable () -> Void)?
    private(set) var registerCalls = 0
    private(set) var setSleepDisabledCalls: [Bool] = []
    private(set) var openSettingsCalls = 0

    init(
        supportsLidClose: Bool = true,
        helperStatus: LidCloseHelperStatus = .enabled
    ) {
        self.supportsLidClose = supportsLidClose
        self._helperStatus = helperStatus
    }

    var helperStatus: LidCloseHelperStatus {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _helperStatus
        }
        set {
            lock.lock()
            _helperStatus = newValue
            lock.unlock()
        }
    }

    var registerResult: Result<LidCloseHelperStatus, LidCloseSleepError>? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _registerResult
        }
        set {
            lock.lock()
            _registerResult = newValue
            lock.unlock()
        }
    }

    var setSleepDisabledResult: Result<Void, LidCloseSleepError> {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _setSleepDisabledResult
        }
        set {
            lock.lock()
            _setSleepDisabledResult = newValue
            lock.unlock()
        }
    }

    var onUnexpectedDisconnect: (@Sendable () -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _onUnexpectedDisconnect
        }
        set {
            lock.lock()
            _onUnexpectedDisconnect = newValue
            lock.unlock()
        }
    }

    func registerHelper() -> Result<LidCloseHelperStatus, LidCloseSleepError> {
        lock.lock()
        registerCalls += 1
        let override = _registerResult
        if case .success(let newStatus) = override {
            _helperStatus = newStatus
        } else if override == nil {
            _helperStatus = .requiresApproval
        }
        let result = override ?? .success(_helperStatus)
        lock.unlock()
        return result
    }

    func setSleepDisabled(_ disabled: Bool) -> Result<Void, LidCloseSleepError> {
        lock.lock()
        setSleepDisabledCalls.append(disabled)
        let result = _setSleepDisabledResult
        lock.unlock()
        return result
    }

    func openApprovalSettings() {
        lock.lock()
        openSettingsCalls += 1
        lock.unlock()
    }

    func simulateUnexpectedDisconnect() {
        let cb = onUnexpectedDisconnect
        cb?()
    }
}

final class LidCloseKeepAwakeTests: XCTestCase {
    override func tearDown() {
        L10n.overrideLanguageForTesting = nil
        super.tearDown()
    }

    // MARK: - 1. Helper Code Signing Requirement Builder

    func testPowerHelperCodeSigningRejectsInvalidIdentifiersAndBuildsStrictRequirement() {
        XCTAssertTrue(PowerHelperCodeSigning.isValidTeamIdentifier("AB12CD34EF"))
        XCTAssertFalse(PowerHelperCodeSigning.isValidTeamIdentifier("short"))
        XCTAssertFalse(PowerHelperCodeSigning.isValidTeamIdentifier("AB12\"CD34E"))
        XCTAssertFalse(PowerHelperCodeSigning.isValidTeamIdentifier("ab12cd34ef"))

        let req = PowerHelperCodeSigning.requirementString(
            bundleIdentifier: AetherSwitchPowerHelperConstants.mainAppBundleIdentifier,
            teamIdentifier: "AB12CD34EF"
        )
        XCTAssertEqual(
            req,
            "anchor apple generic and identifier \"com.aethernative.aetherswitch\" and certificate leaf[subject.OU] = \"AB12CD34EF\""
        )
        XCTAssertNil(
            PowerHelperCodeSigning.requirementString(
                bundleIdentifier: "com.evil\" or always",
                teamIdentifier: "AB12CD34EF"
            )
        )
        XCTAssertNil(
            PowerHelperCodeSigning.requirementString(
                bundleIdentifier: AetherSwitchPowerHelperConstants.mainAppBundleIdentifier,
                teamIdentifier: "BAD"
            )
        )
    }

    // MARK: - 2. Privileged Helper Session Tracker & Crash Auto-Restore

    func testPowerHelperSessionTrackerRestoresSleepOnLastClientDisconnectAndShutdown() {
        let appliedLock = OSAllocatedUnfairLock(initialState: [Bool]())
        let tracker = PowerHelperSessionTracker { disabled in
            appliedLock.withLock { $0.append(disabled) }
            return .success(())
        }

        let sessionA = UUID()
        let sessionB = UUID()

        XCTAssertNoThrow(try tracker.setSleepDisabled(true, for: sessionA).get())
        XCTAssertNoThrow(try tracker.setSleepDisabled(true, for: sessionB).get())
        XCTAssertEqual(appliedLock.withLock { $0 }, [true], "Second session must reuse active SleepDisabled without redundant pmset")
        XCTAssertTrue(tracker.snapshot.sleepDisabledApplied)

        // First client crashes / disconnects; second is still alive -> keep SleepDisabled active
        XCTAssertFalse(tracker.sessionDisconnected(sessionA))
        XCTAssertTrue(tracker.snapshot.sleepDisabledApplied)
        XCTAssertEqual(appliedLock.withLock { $0 }, [true])

        // Second client crashes / disconnects -> immediately restore SleepDisabled = 0
        XCTAssertTrue(tracker.sessionDisconnected(sessionB))
        XCTAssertFalse(tracker.snapshot.sleepDisabledApplied)
        XCTAssertEqual(appliedLock.withLock { $0 }, [true, false])

        // Shutdown safety restore
        let sessionC = UUID()
        XCTAssertNoThrow(try tracker.setSleepDisabled(true, for: sessionC).get())
        XCTAssertTrue(tracker.restoreIfNeededForShutdown())
        XCTAssertFalse(tracker.snapshot.sleepDisabledApplied)
        XCTAssertFalse(tracker.restoreIfNeededForShutdown(), "Repeated shutdown restore must be a no-op")
        XCTAssertEqual(appliedLock.withLock { $0 }, [true, false, true, false])
    }

    func testPowerHelperSessionTrackerDoesNotRecordSessionOnExecutionFailure() {
        let tracker = PowerHelperSessionTracker { _ in
            .failure(PowerHelperExecutionError("pmset failed"))
        }
        let session = UUID()
        let result = tracker.setSleepDisabled(true, for: session)
        if case .failure(let error) = result {
            XCTAssertEqual(error, PowerHelperExecutionError("pmset failed"))
        } else {
            XCTFail("Expected pmset failure")
        }
        XCTAssertFalse(tracker.snapshot.sleepDisabledApplied)
        XCTAssertTrue(tracker.snapshot.activeSessions.isEmpty)
    }

    // MARK: - 3. SwitchManager Lid-Close Lifecycle, Timeout, Low Battery & Approval

    func testSwitchManagerLidCloseLifecycleWithTimeoutLowBatteryAndQuit() {
        let defaults = InMemoryUserDefaults()
        let assertions = LidFakeAssertionControl()
        let power = LidFakePowerMonitor()
        let lid = FakeLidCloseController(supportsLidClose: true, helperStatus: .enabled)
        let clockLock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_700_000_000))
        let now: @Sendable () -> Date = { clockLock.withLock { $0 } }

        let mgr = SwitchManager(
            defaults: defaults,
            finder: LidNoopFinder(),
            darkMode: LidNoopDarkMode(),
            assertionControl: assertions,
            powerSourceMonitor: power,
            lidCloseController: lid,
            now: now,
            scheduleExpiryCallback: false
        )

        // 1. Enable timed Keep Awake with lid-close enabled
        XCTAssertTrue(mgr.setKeepAwake(true, duration: .minutes30, lowBatteryAutoRelease: true, allowLidClose: true))
        var status = mgr.getKeepAwakeStatus()
        XCTAssertTrue(status.isActive)
        XCTAssertTrue(status.allowLidClose)
        XCTAssertTrue(status.isLidCloseSleepDisabled)
        XCTAssertEqual(lid.setSleepDisabledCalls, [true])

        // 2. Advance past 30m deadline -> timeout automatically restores SleepDisabled = 0
        clockLock.withLock { $0 = $0.addingTimeInterval(1805) }
        status = mgr.getKeepAwakeStatus()
        XCTAssertFalse(status.isActive)
        XCTAssertFalse(status.isLidCloseSleepDisabled)
        XCTAssertEqual(status.lastReleaseReason, .timeout)
        XCTAssertEqual(lid.setSleepDisabledCalls, [true, false])

        // 3. Re-enable and drop battery to 15% -> low battery guard automatically restores SleepDisabled = 0
        XCTAssertTrue(mgr.setKeepAwake(true, duration: .indefinite, lowBatteryAutoRelease: true, allowLidClose: true))
        XCTAssertTrue(mgr.getKeepAwakeStatus().isLidCloseSleepDisabled)
        power.emit(PowerSourceState(isOnBattery: true, batteryPercentage: 15))
        status = mgr.getKeepAwakeStatus()
        XCTAssertFalse(status.isActive)
        XCTAssertFalse(status.isLidCloseSleepDisabled)
        XCTAssertEqual(status.lastReleaseReason, .lowBattery)
        XCTAssertEqual(lid.setSleepDisabledCalls, [true, false, true, false])

        // 4. Attempting to enable while battery is already <= 20% must NOT touch SleepDisabled
        XCTAssertFalse(mgr.setKeepAwake(true, duration: .indefinite, lowBatteryAutoRelease: true, allowLidClose: true))
        XCTAssertEqual(lid.setSleepDisabledCalls, [true, false, true, false])

        // 5. Plug in AC, enable, then app quit (releaseKeepAwake) -> restores SleepDisabled = 0
        power.emit(PowerSourceState(isOnBattery: false, batteryPercentage: 80))
        XCTAssertTrue(mgr.setKeepAwake(true, duration: .indefinite, lowBatteryAutoRelease: true, allowLidClose: true))
        XCTAssertTrue(mgr.getKeepAwakeStatus().isLidCloseSleepDisabled)
        mgr.releaseKeepAwake()
        XCTAssertFalse(mgr.getKeepAwakeStatus().isActive)
        XCTAssertFalse(mgr.getKeepAwakeStatus().isLidCloseSleepDisabled)
        XCTAssertEqual(lid.setSleepDisabledCalls, [true, false, true, false, true, false])
    }

    func testSwitchManagerRegistersHelperGracefullyAndActivatesAfterApproval() {
        let defaults = InMemoryUserDefaults()
        let lid = FakeLidCloseController(supportsLidClose: true, helperStatus: .notRegistered)
        lid.registerResult = .success(.requiresApproval)

        let mgr = SwitchManager(
            defaults: defaults,
            finder: LidNoopFinder(),
            darkMode: LidNoopDarkMode(),
            assertionControl: LidFakeAssertionControl(),
            powerSourceMonitor: LidFakePowerMonitor(),
            lidCloseController: lid,
            scheduleExpiryCallback: false
        )

        // Enable Keep Awake with lid-close requested when helper isn't registered yet:
        // Display Keep Awake stays ON, helper gets registered, and `.requiresApproval` is surfaced.
        XCTAssertTrue(mgr.setKeepAwake(true, duration: .indefinite, lowBatteryAutoRelease: true, allowLidClose: true))
        var status = mgr.getKeepAwakeStatus()
        XCTAssertTrue(status.isActive)
        XCTAssertTrue(status.allowLidClose)
        XCTAssertFalse(status.isLidCloseSleepDisabled)
        XCTAssertEqual(status.lidCloseHelperStatus, .requiresApproval)
        XCTAssertEqual(status.lidCloseError, .requiresApproval)
        XCTAssertEqual(lid.registerCalls, 1)
        XCTAssertTrue(lid.setSleepDisabledCalls.isEmpty)

        // User approves in System Settings -> refresh immediately activates SleepDisabled = 1
        lid.helperStatus = .enabled
        status = mgr.refreshLidCloseHelperStatus()
        XCTAssertTrue(status.isLidCloseSleepDisabled)
        XCTAssertNil(status.lidCloseError)
        XCTAssertEqual(lid.setSleepDisabledCalls, [true])

        // Unexpected helper disconnect clears active state
        lid.simulateUnexpectedDisconnect()
        status = mgr.getKeepAwakeStatus()
        XCTAssertTrue(status.isActive, "Display IOPMAssertion remains active even if helper disconnects")
        XCTAssertFalse(status.isLidCloseSleepDisabled)
        XCTAssertNotNil(status.lidCloseError)
    }

    func testDesktopMacIgnoresLidCloseRequestsSafely() {
        let lid = FakeLidCloseController(supportsLidClose: false, helperStatus: .unsupported)
        let mgr = SwitchManager(
            defaults: InMemoryUserDefaults(),
            finder: LidNoopFinder(),
            darkMode: LidNoopDarkMode(),
            assertionControl: LidFakeAssertionControl(),
            powerSourceMonitor: LidFakePowerMonitor(),
            lidCloseController: lid,
            scheduleExpiryCallback: false
        )

        XCTAssertTrue(mgr.setKeepAwake(true, duration: .indefinite, lowBatteryAutoRelease: true, allowLidClose: true))
        let status = mgr.getKeepAwakeStatus()
        XCTAssertTrue(status.isActive)
        XCTAssertFalse(status.supportsLidClose)
        XCTAssertFalse(status.isLidCloseSleepDisabled)
        XCTAssertTrue(lid.setSleepDisabledCalls.isEmpty)
    }

    // MARK: - 4. UI Menu, Bilingual 253pt Truncation Check & AppIntents

    @MainActor
    func testKeepAwakeCardMenuAndBilingualDescriptionsFit253pt() throws {
        for lang in ["zh-Hans", "en"] {
            L10n.overrideLanguageForTesting = lang
            let card = DashboardSwitchView(index: 0)
            card.frame = NSRect(x: 0, y: 0, width: 253, height: 42)
            card.active = true
            card.keepAwakeAllowLidClose = true

            // Active lid-closed indefinite
            card.keepAwakeStatus = KeepAwakeStatus(
                isActive: true,
                duration: .indefinite,
                allowLidClose: true,
                isLidCloseSleepDisabled: true,
                supportsLidClose: true,
                lidCloseHelperStatus: .enabled
            )
            XCTAssertTrue(card.fitsDescriptionWithoutTruncation(), "[\(lang)] Active lid-closed overflows 253pt: \(card.currentDescription)")

            // Active lid-closed countdown
            card.keepAwakeStatus = KeepAwakeStatus(
                isActive: true,
                duration: .hours2,
                expiresAt: Date().addingTimeInterval(7199),
                allowLidClose: true,
                isLidCloseSleepDisabled: true,
                supportsLidClose: true,
                lidCloseHelperStatus: .enabled
            )
            XCTAssertTrue(card.fitsDescriptionWithoutTruncation(), "[\(lang)] Active lid-closed countdown overflows 253pt: \(card.currentDescription)")

            // Pending approval
            card.keepAwakeStatus = KeepAwakeStatus(
                isActive: true,
                duration: .indefinite,
                allowLidClose: true,
                isLidCloseSleepDisabled: false,
                supportsLidClose: true,
                lidCloseHelperStatus: .requiresApproval
            )
            XCTAssertTrue(card.fitsDescriptionWithoutTruncation(), "[\(lang)] Pending approval overflows 253pt: \(card.currentDescription)")

            // Menu contains lid-close item + approval shortcut when requiresApproval
            let menu = try XCTUnwrap(card.makeKeepAwakeOptionsMenu())
            let titles = menu.items.map(\.title)
            XCTAssertTrue(titles.contains(L10n.string("keep_awake.allow_lid_close")))
            XCTAssertTrue(titles.contains(L10n.string("keep_awake.open_helper_settings")))

            // Desktop Mac omits lid-close menu items
            card.keepAwakeStatus = KeepAwakeStatus(
                isActive: true,
                supportsLidClose: false,
                lidCloseHelperStatus: .unsupported
            )
            let desktopMenu = try XCTUnwrap(card.makeKeepAwakeOptionsMenu())
            XCTAssertFalse(desktopMenu.items.map(\.title).contains(L10n.string("keep_awake.allow_lid_close")))
        }
    }

    func testEnableKeepAwakeIntentForwardsAllowLidClose() {
        let lid = FakeLidCloseController(supportsLidClose: true, helperStatus: .enabled)
        let mgr = SwitchManager(
            defaults: InMemoryUserDefaults(),
            finder: LidNoopFinder(),
            darkMode: LidNoopDarkMode(),
            assertionControl: LidFakeAssertionControl(),
            powerSourceMonitor: LidFakePowerMonitor(),
            lidCloseController: lid,
            scheduleExpiryCallback: false
        )
        let env = AetherSwitchIntentEnvironment.from(switchManager: mgr, metricsProvider: { SystemMetrics() })
        L10n.overrideLanguageForTesting = "zh-Hans"

        let intent = EnableKeepAwakeIntent(duration: .hours1, lowBatteryAutoRelease: true, allowLidClose: true)
        let message = intent.execute(using: env)
        XCTAssertTrue(mgr.getKeepAwakeStatus().isLidCloseSleepDisabled)
        XCTAssertEqual(lid.setSleepDisabledCalls, [true])
        XCTAssertTrue(message.contains("合盖防休眠"))
    }
}
