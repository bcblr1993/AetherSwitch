import XCTest
import AppKit
import Darwin
import IOKit.pwr_mgt
import os
@testable import ControlLite

private final class AuditAssertionControl: KeepAwakeAssertionControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var nextID: IOPMAssertionID = 1100
    private(set) var createdCount = 0
    private(set) var releasedIDs: [IOPMAssertionID] = []

    func createAssertion(type: String, name: String, timeout: TimeInterval?) -> IOPMAssertionID? {
        lock.lock()
        defer { lock.unlock() }
        createdCount += 1
        let id = nextID
        nextID += 1
        return id
    }

    func releaseAssertion(_ id: IOPMAssertionID) {
        lock.lock()
        defer { lock.unlock() }
        releasedIDs.append(id)
    }
}

private final class AuditPowerMonitor: PowerSourceMonitoring, @unchecked Sendable {
    private let lock = NSLock()
    var state: PowerSourceState
    init(_ initial: PowerSourceState) { self.state = initial }
    func currentPowerState() -> PowerSourceState { lock.lock(); defer { lock.unlock() }; return state }
    func startObserving(_ onChange: @escaping @Sendable (PowerSourceState) -> Void) {}
    func stopObserving() {}
}

private final class AuditFailingRestartFinder: FinderControlling, @unchecked Sendable {
    private let lock = NSLock()
    var desktopHidden = false
    var hiddenFilesVisible = false
    var restartSucceeds = false

    func isDesktopHidden() -> Bool { lock.lock(); defer { lock.unlock() }; return desktopHidden }
    func isHiddenFilesVisible() -> Bool { lock.lock(); defer { lock.unlock() }; return hiddenFilesVisible }
    func write(_ key: String, value: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if key == "CreateDesktop" { desktopHidden = !value }
        if key == "AppleShowAllFiles" { hiddenFilesVisible = value }
        return true
    }
    func restart() {}
    func restartWithStatus() -> Bool { lock.lock(); defer { lock.unlock() }; return restartSucceeds }
}

private final class AuditFailingWriteGammaBackend: DisplayGammaBackend, @unchecked Sendable {
    private let lock = NSLock()
    var table: DisplayGammaTable
    var allowWrite = false

    init(table: DisplayGammaTable) { self.table = table }
    func identity(_ id: UInt32) -> BrightnessDDC.Identity { .init(vendor: 1, product: 2, serial: id) }
    func read(_ id: UInt32) -> DisplayGammaTable? { lock.lock(); defer { lock.unlock() }; return table }
    func write(_ id: UInt32, table: DisplayGammaTable) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard allowWrite else { return false }
        self.table = table
        return true
    }
}

private final class AuditRapidNativeHardware: BrightnessHardware, Sendable {
    private struct State {
        var displays: [BrightnessDisplay]
        var externalWrites: [Double] = []
    }
    private let state: OSAllocatedUnfairLock<State>

    init(displays: [BrightnessDisplay]) {
        self.state = OSAllocatedUnfairLock(initialState: State(displays: displays))
    }

    var externalWrites: [Double] { state.withLock { $0.externalWrites } }

    func setHardwareNativeValue(_ value: Double, for id: UInt32) {
        state.withLock { s in
            if let idx = s.displays.firstIndex(where: { $0.id == id }) {
                s.displays[idx].value = value
            }
        }
    }

    func discover() async -> [BrightnessDisplay] { state.withLock { $0.displays } }

    func readNativeBrightness(displays: [BrightnessDisplay]) async -> [BrightnessDisplay] {
        state.withLock { s in
            s.displays.filter { item in item.control == .native && displays.contains(where: { $0.id == item.id }) }
        }
    }

    @MainActor
    func updateBrightnessTarget(_ value: Double, displays: [BrightnessDisplay]) -> Set<UInt32> {
        Set(displays.filter { $0.control == .native && $0.isControllable }.map(\.id))
    }

    func setBrightness(_ value: Double, displays: [BrightnessDisplay]) async -> [BrightnessDisplay] {
        state.withLock { s in
            for d in displays where d.control == .ddc {
                s.externalWrites.append(value)
            }
            return displays.map { orig in
                var copy = orig
                if copy.isControllable { copy.value = value }
                return copy
            }
        }
    }
}

final class AuditFixRegressionTests: XCTestCase {
    override func tearDown() {
        L10n.overrideLanguageForTesting = nil
        super.tearDown()
    }

    // MARK: - P0 #1: Security & IPC Gating + 0600 O_NOFOLLOW Status Writes

    func testUIAutomationAndAcceptanceModeRequireExplicitOptIn() {
        XCTAssertFalse(AutomationPolicy.allowsUIAutomation(environment: [:], arguments: []))
        XCTAssertFalse(AutomationPolicy.allowsUIAutomation(environment: [:], arguments: ["--acceptance-cycle"]))
        XCTAssertTrue(AutomationPolicy.allowsUIAutomation(environment: ["AETHERSWITCH_AUTOMATION": "1"], arguments: []))
        XCTAssertTrue(AutomationPolicy.allowsUIAutomation(
            environment: ["AETHERSWITCH_ENABLE_ACCEPTANCE": "1"],
            arguments: ["--acceptance-cycle"]
        ))
        XCTAssertFalse(AutomationPolicy.allowsAcceptanceMode(environment: [:]))
        XCTAssertTrue(AutomationPolicy.allowsAcceptanceMode(environment: ["AETHERSWITCH_ENABLE_ACCEPTANCE": "1"]))
    }

    func testSecureStatusAndJSONLWriterEnforce0600AndRejectSymlinks() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("aetherswitch-sec-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let statusFile = dir.appendingPathComponent("runtime.json")
        XCTAssertTrue(RuntimeAcceptance.writeStatusJSON(["pid": 42], to: statusFile.path))

        var st = stat()
        XCTAssertEqual(lstat(statusFile.path, &st), 0)
        XCTAssertEqual(st.st_mode & 0o777, mode_t(0o600), "Status file must be owner-only 0600")

        let jsonlFile = dir.appendingPathComponent("log.jsonl")
        XCTAssertTrue(RuntimeAcceptance.appendJSONLine(["step": "a"], to: jsonlFile.path, truncate: true))
        XCTAssertTrue(RuntimeAcceptance.appendJSONLine(["step": "b"], to: jsonlFile.path, truncate: false))
        let lines = try String(contentsOf: jsonlFile, encoding: .utf8)
            .split(separator: "\n")
            .map(String.init)
        XCTAssertEqual(lines.count, 2)

        let symlinkPath = dir.appendingPathComponent("link.jsonl")
        try FileManager.default.createSymbolicLink(at: symlinkPath, withDestinationURL: jsonlFile)
        XCTAssertFalse(RuntimeAcceptance.appendJSONLine(["step": "evil"], to: symlinkPath.path, truncate: false))

        let t0: TimeInterval = 50_000.0
        XCTAssertTrue(RuntimeAcceptance.shouldHandleReportStatus(now: t0))
        XCTAssertFalse(RuntimeAcceptance.shouldHandleReportStatus(now: t0 + 0.02), "Rapid reportStatus calls must be rate-limited")
        XCTAssertTrue(RuntimeAcceptance.shouldHandleReportStatus(now: t0 + 0.2))
    }

    // MARK: - P0 #3: Folded Resource Release in Icon-Only Mode

    func testReleaseExpandedResourcesClosesKernelHandlesAndBuffersInIconOnlyMode() {
        let monitor = SystemMonitor(defaults: InMemoryUserDefaults())
        _ = monitor.sample(fullMetrics: true, activeTab: "cpu", includeProcesses: true, visibleMetrics: [])
        _ = monitor.sample(fullMetrics: true, activeTab: "gpu", includeProcesses: true, visibleMetrics: [])

        monitor.releaseExpandedResourcesSync(keepingVisible: [])

        XCTAssertFalse(monitor.hasActiveGPUServiceForTesting)
        XCTAssertFalse(monitor.hasActiveDetailedCPUBufferForTesting)
        XCTAssertEqual(TemperatureSensor.activeInstanceCount, 0)
        XCTAssertEqual(ReportChannels.activeInstanceCount, 0)
    }

    // MARK: - P1 #4 & #5: 64-bit Network Counters, Interface List & Address Priority

    func testNetwork64BitCountersHighThroughputDeltaAndAddressPriority() {
        // High-speed 64-bit transfer (20 GB in a single interval) must not be dropped
        let prev = NetworkCounter(received: 50_000_000_000, sent: 10_000_000_000)
        let curr = NetworkCounter(received: 70_000_000_000, sent: 15_000_000_000)
        let delta = NetworkMonitor.delta(curr, previous: prev)
        XCTAssertEqual(delta, NetworkCounter(received: 20_000_000_000, sent: 5_000_000_000))

        // Selectable interface filter covers Thunderbolt Bridge & native IPSec VPN
        XCTAssertTrue(NetworkMonitor.isSelectableInterface("bridge0"))
        XCTAssertTrue(NetworkMonitor.isSelectableInterface("ipsec0"))
        XCTAssertTrue(NetworkMonitor.isSelectableInterface("vlan0"))
        XCTAssertTrue(NetworkMonitor.isSelectableInterface("en0"))
        XCTAssertFalse(NetworkMonitor.isSelectableInterface("lo0"))

        // Address priority: valid IPv4 > global IPv6 > link-local IPv4 > link-local IPv6
        XCTAssertEqual(NetworkMonitor.mergedAddress(existing: "192.168.1.10", candidate: "169.254.1.2"), "192.168.1.10")
        XCTAssertEqual(NetworkMonitor.mergedAddress(existing: "169.254.1.2", candidate: "192.168.1.10"), "192.168.1.10")
        XCTAssertEqual(NetworkMonitor.mergedAddress(existing: "2001:db8::1", candidate: "169.254.1.2"), "2001:db8::1")
        XCTAssertEqual(NetworkMonitor.mergedAddress(existing: "169.254.1.2", candidate: "2001:db8::1"), "2001:db8::1")
        XCTAssertEqual(NetworkMonitor.mergedAddress(existing: "fe80::1", candidate: "169.254.1.2"), "169.254.1.2")

        // Live 64-bit counter reader executes safely
        _ = NetworkMonitor.readInterfaceCounters64()
    }

    // MARK: - P1 #6: DDC VESA Standard Checksum Fallback & EDID Name Truncation

    func testDDCTransportFallsBackToVESAChecksumAndTruncatesEDIDNames() {
        // VESA DDC/CI 1.1 Get VCP packet includes source address 0x51 -> 0xAC
        XCTAssertEqual(BrightnessDDC.request(.brightness, includeSourceAddress: true), [0x82, 0x01, 0x10, 0xAC])

        let endpoint = BrightnessDDCEndpoint(
            identity: .init(vendor: 3, product: 303, serial: 3003),
            name: "StrictVESAMonitor",
            service: NSObject(),
            chip: 0x37
        )
        let lastSentChecksum = OSAllocatedUnfairLock<UInt8>(initialState: 0)
        let sentCount = OSAllocatedUnfairLock<Int>(initialState: 0)

        let transport = BrightnessDDCTransport(
            readI2C: { _, _, _, buffer, length in
                // Only respond when the strict VESA checksum (0xAC) was sent
                guard lastSentChecksum.withLock({ $0 }) == 0xAC else { return KERN_FAILURE }
                var reply: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x64, 0x00, 0x32]
                reply.append(reply.reduce(UInt8(0x50), ^))
                reply.withUnsafeBytes { buffer.copyMemory(from: $0.baseAddress!, byteCount: min(Int(length), reply.count)) }
                return KERN_SUCCESS
            },
            writeI2C: { _, _, _, buffer, length in
                let bytes = Array(UnsafeBufferPointer(start: buffer.assumingMemoryBound(to: UInt8.self), count: Int(length)))
                if let chk = bytes.last { lastSentChecksum.withLock { $0 = chk } }
                sentCount.withLock { $0 += 1 }
                return KERN_SUCCESS
            },
            sleepMicroseconds: { _ in }
        )

        let reading1 = transport.read(endpoint, command: .brightness, attempts: 3)
        XCTAssertEqual(reading1, BrightnessDDC.Reading(current: 50, maximum: 100))
        XCTAssertEqual(sentCount.withLock { $0 }, 2, "Should fail default 0xFD on attempt 0 and succeed with 0xAC on attempt 1")

        // Second read uses cached VESA mode and succeeds in 1 packet!
        sentCount.withLock { $0 = 0 }
        let reading2 = transport.read(endpoint, command: .brightness, attempts: 3)
        XCTAssertEqual(reading2, BrightnessDDC.Reading(current: 50, maximum: 100))
        XCTAssertEqual(sentCount.withLock { $0 }, 1, "Subsequent read must reuse cached VESA checksum mode")

        // EDID 0xFC descriptor with trailing LF + garbage after NUL
        var edid = [UInt8](repeating: 0, count: 128)
        edid[54...57] = [0, 0, 0, 0xFC]
        let rawName: [UInt8] = Array("DELL U2723QE".utf8) + [0x0A]
        for (i, b) in rawName.prefix(13).enumerated() {
            edid[54 + 5 + i] = b
        }
        XCTAssertEqual(BrightnessDDC.displayName(fromEDID: edid), "DELL U2723QE")
    }

    // MARK: - P1 #7: Rapid Per-Display Native Drag Guard & Gamma Failure Safety

    @MainActor
    func testRapidBackAndForthPerDisplayNativeDragDoesNotSyncExternalFollowers() async {
        let hw = AuditRapidNativeHardware(displays: [
            BrightnessDisplay(id: 1, name: "Built-in", control: .native, value: 0.80, isBuiltIn: true),
            BrightnessDisplay(id: 2, name: "External", control: .ddc, value: 0.50, isBuiltIn: false)
        ])
        let manager = BrightnessManager(hardware: hw, coalescingDelay: .zero, observeScreens: false, defaults: InMemoryUserDefaults())
        manager.setFollowExternalDisplays(true)
        manager.refresh()
        await manager.waitUntilIdle()

        // Drag built-in rapidly 0.80 -> 0.20 -> 0.50 while actual hardware is still mid-animation at 0.75
        manager.setDisplayBrightness(0.20, for: 1)
        manager.setDisplayBrightness(0.50, for: 1)
        hw.setHardwareNativeValue(0.75, for: 1)
        manager.systemBrightnessChanged()
        await manager.waitUntilIdle()

        XCTAssertTrue(hw.externalWrites.isEmpty, "Mid-animation native value 0.75 must remain inside widened guard and not sync external displays")
    }

    func testGammaBlackoutFailedWriteLeavesDimmingFactorClean() {
        let orig = DisplayGammaTable(red: [0, 0.5, 1], green: [0, 0.5, 1], blue: [0, 0.5, 1])
        let backend = AuditFailingWriteGammaBackend(table: orig)
        let blackout = DisplayGammaBlackout(backend: backend, defaults: InMemoryUserDefaults())

        XCTAssertFalse(blackout.setDimming(0.25, on: 9))
        XCTAssertEqual(blackout.dimmingFactor(9), 1.0, accuracy: 0.001)
    }

    // MARK: - P1 #8: Immediate Low-Battery Guard, Monotonic Expiry, Finder Rollback, Intent Sync

    func testKeepAwakeImmediatelyEnforcesLowBatteryAndUsesMonotonicExpiry() {
        let lowPower = AuditPowerMonitor(PowerSourceState(isOnBattery: true, batteryPercentage: 15))
        let manager = SwitchManager(
            defaults: InMemoryUserDefaults(),
            finder: AuditFailingRestartFinder(),
            assertionControl: AuditAssertionControl(),
            powerSourceMonitor: lowPower,
            scheduleExpiryCallback: false
        )

        // Already at 15% on battery with low-battery guard enabled -> refused immediately
        XCTAssertFalse(manager.setKeepAwake(true, duration: .hours1, lowBatteryAutoRelease: true, lowBatteryThreshold: 20))
        XCTAssertEqual(manager.getKeepAwakeStatus().lastReleaseReason, .lowBattery)

        // Active without low-battery guard -> enabling guard at 15% releases immediately
        XCTAssertTrue(manager.setKeepAwake(true, duration: .hours1, lowBatteryAutoRelease: false, lowBatteryThreshold: 20))
        manager.updateKeepAwakeLowBatteryGuard(true)
        XCTAssertFalse(manager.isKeepAwakeActive())
        XCTAssertEqual(manager.getKeepAwakeStatus().lastReleaseReason, .lowBattery)

        // Monotonic clock is immune to wall-clock NTP jumps
        let wallClock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_700_000_000))
        let monoClock = OSAllocatedUnfairLock<TimeInterval>(initialState: 1_000.0)
        let normalPower = AuditPowerMonitor(PowerSourceState(isOnBattery: false, batteryPercentage: 100))
        let timedMgr = SwitchManager(
            defaults: InMemoryUserDefaults(),
            finder: AuditFailingRestartFinder(),
            assertionControl: AuditAssertionControl(),
            powerSourceMonitor: normalPower,
            now: { wallClock.withLock { $0 } },
            monotonicNow: { monoClock.withLock { $0 } },
            scheduleExpiryCallback: false
        )
        XCTAssertTrue(timedMgr.setKeepAwake(true, duration: .minutes30, lowBatteryAutoRelease: true))
        // Jump wall clock forward 2 hours while monotonic time only moved 10 seconds -> still active!
        wallClock.withLock { $0 = $0.addingTimeInterval(7200) }
        monoClock.withLock { $0 += 10 }
        XCTAssertTrue(timedMgr.getKeepAwakeStatus().isActive, "Wall-clock NTP jump must not prematurely expire monotonic KeepAwake")

        // Advance monotonic clock past 30 minutes -> expires cleanly
        monoClock.withLock { $0 += 1800 }
        XCTAssertFalse(timedMgr.getKeepAwakeStatus().isActive)
        XCTAssertEqual(timedMgr.getKeepAwakeStatus().lastReleaseReason, .timeout)
    }

    @MainActor
    func testFinderRestartFailureRollsBackAndIntentSyncUpdatesPresetState() {
        let failingFinder = AuditFailingRestartFinder()
        failingFinder.restartSucceeds = false
        let mgr = SwitchManager(
            defaults: InMemoryUserDefaults(),
            finder: failingFinder,
            assertionControl: AuditAssertionControl(),
            powerSourceMonitor: AuditPowerMonitor(PowerSourceState(isOnBattery: false, batteryPercentage: 100)),
            scheduleExpiryCallback: false
        )
        XCTAssertFalse(mgr.toggleHideDesktop(), "Failed Finder restart must roll back CreateDesktop")
        XCTAssertFalse(failingFinder.isDesktopHidden())
        XCTAssertFalse(mgr.toggleHiddenFiles(), "Failed Finder restart must roll back AppleShowAllFiles")
        XCTAssertFalse(failingFinder.isHiddenFilesVisible())

        let state = AppState(defaults: InMemoryUserDefaults(), startMonitoring: false, switchManager: mgr)
        XCTAssertTrue(mgr.setKeepAwake(true, duration: .hours2, lowBatteryAutoRelease: false))
        state.syncFromSwitchManagerForIntent()
        XCTAssertEqual(state.keepAwakeDuration, .twoHours)
        XCTAssertFalse(state.keepAwakeAutoReleaseOnLowBattery)
    }

    // MARK: - P1 #9, P1 #12, P2 #13-#16: UInt64 Hours, Settings Style Banner, A11y, UpdateManager

    @MainActor
    func testLargeUInt64PowerOnHoursSettingsBannerSegmentedKeysAndUpdateRemindLater() throws {
        var m = SystemMetrics()
        m.diskHealth = DiskHealth(warning: 0, temperature: 36, remainingLife: 98, spare: 100, powerOnHours: 5_000_000_000)
        L10n.overrideLanguageForTesting = "en"
        let rows = DetailRowsView(kind: "disk", metrics: m)
        let hoursRow = try XCTUnwrap(rows.entriesForTesting.first { $0.0 == L10n.string("detail.disk_power_on") })
        XCTAssertEqual(hoursRow.1, "5000000000 h", "UInt64 power-on hours must not truncate under 32-bit %d")

        // Settings style notice banner & missing a11y labels
        let state = AppState(defaults: InMemoryUserDefaults(), startMonitoring: false)
        state.menuBarStyle = .compact
        let settings = MenuBarSettingsController(state: state)
        defer { settings.window?.close() }
        XCTAssertTrue(settings.isStyleInactiveNoticeVisibleForTesting, "Non-stats style must display inactive style banner")
        state.menuBarStyle = .statsColumns
        XCTAssertFalse(settings.isStyleInactiveNoticeVisibleForTesting, "Switching to statsColumns must hide inactive style banner")

        func descendants(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(descendants) }
        let popups = descendants(try XCTUnwrap(settings.window?.contentView)).compactMap { $0 as? NSPopUpButton }
        XCTAssertTrue(popups.contains { $0.accessibilityLabel() == L10n.string("settings.spacing") })
        XCTAssertTrue(popups.contains { $0.accessibilityLabel() == L10n.string("settings.font") })

        // GlassPillSegmentedControl arrow-key navigation
        let tabs = GlassPillSegmentedControl(labels: ["A", "B", "C"], trackingMode: .selectOne, target: nil, action: nil)
        tabs.selectedSegment = 0
        XCTAssertTrue(tabs.acceptsFirstResponder)
        let rightArrow = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 124))
        tabs.keyDown(with: rightArrow)
        XCTAssertEqual(tabs.selectedSegment, 1)

        // About panel includes Open Source Licenses row
        let about = AboutPanelView(versionString: "2.1.0", buildString: "1", onOpenLink: { _ in }, onClose: {})
        let aboutButtons = descendants(about).compactMap { $0 as? NSButton }.map(\.title)
        XCTAssertTrue(aboutButtons.contains(L10n.string("about.licenses")))

        // UpdateManager preserves availableVersion on Remind Me Later (dismiss) and clears on skip
        let updateMgr = UpdateManager.shared
        let origVer = updateMgr.currentVersion
        let origAvail = updateMgr.availableVersion
        defer { updateMgr.setVersionForSnapshot(version: origVer, availableVersion: origAvail) }
        updateMgr.handleUserChoiceForTesting(dismissed: true, skipped: false, version: "2.2.0")
        XCTAssertEqual(updateMgr.availableVersion, "2.2.0")
        updateMgr.handleUserChoiceForTesting(dismissed: false, skipped: true, version: "2.2.0")
        XCTAssertNil(updateMgr.availableVersion)
    }
}
