import XCTest
import CoreGraphics
import IOKit.pwr_mgt
import os
@testable import ControlLite

private final class CoreFixAssertionControl: KeepAwakeAssertionControlling, @unchecked Sendable {
    private let lock = NSLock()
    var shouldSucceed = true
    private var nextID: IOPMAssertionID = 900
    private(set) var createdCount = 0
    private(set) var releasedIDs: [IOPMAssertionID] = []

    func createAssertion(type: String, name: String, timeout: TimeInterval?) -> IOPMAssertionID? {
        lock.lock()
        defer { lock.unlock() }
        createdCount += 1
        guard shouldSucceed else { return nil }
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

private final class CoreFixPowerSourceMonitor: PowerSourceMonitoring, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var startCount = 0
    private(set) var stopCount = 0

    func currentPowerState() -> PowerSourceState {
        PowerSourceState(isOnBattery: false, batteryPercentage: 100)
    }

    func startObserving(_ onChange: @escaping @Sendable (PowerSourceState) -> Void) {
        lock.lock()
        startCount += 1
        lock.unlock()
    }

    func stopObserving() {
        lock.lock()
        stopCount += 1
        lock.unlock()
    }
}

private final class CoreFixFinderControl: FinderControlling, @unchecked Sendable {
    private let lock = NSLock()
    var desktopHidden = false
    var hiddenFilesVisible = false
    var restartResult = true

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
    func restartWithStatus() -> Bool { restartResult }
}

private final class CoreFixClock: @unchecked Sendable {
    private let lock = NSLock()
    private var nowDate: Date

    init(_ start: Date = Date()) {
        self.nowDate = start
    }

    func now() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return nowDate
    }

    func advance(by seconds: TimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        nowDate = nowDate.addingTimeInterval(seconds)
    }
}

private final class CoreFixBrightnessHardware: BrightnessHardware, Sendable {
    private struct State {
        var displays: [BrightnessDisplay]
        var writes: [(value: Double, ids: [UInt32])] = []
        var nativeWrites: [(value: Double, id: UInt32)] = []
    }

    private let state: OSAllocatedUnfairLock<State>

    init(displays: [BrightnessDisplay]) {
        self.state = OSAllocatedUnfairLock(initialState: State(displays: displays))
    }

    var writes: [(value: Double, ids: [UInt32])] { state.withLock { $0.writes } }

    func setDisplayValue(_ value: Double, for id: UInt32) {
        state.withLock { s in
            if let idx = s.displays.firstIndex(where: { $0.id == id }) {
                s.displays[idx].value = value
            }
        }
    }

    func discover() async -> [BrightnessDisplay] {
        state.withLock { $0.displays }
    }

    func readNativeBrightness(displays: [BrightnessDisplay]) async -> [BrightnessDisplay] {
        state.withLock { s in
            s.displays.filter { item in
                item.control == .native && displays.contains(where: { $0.id == item.id })
            }
        }
    }

    @MainActor
    func updateBrightnessTarget(_ value: Double, displays: [BrightnessDisplay]) -> Set<UInt32> {
        state.withLock { s in
            var scheduled: Set<UInt32> = []
            for d in displays where d.control == .native && d.isControllable {
                s.nativeWrites.append((value, d.id))
                scheduled.insert(d.id)
            }
            return scheduled
        }
    }

    func setBrightness(_ value: Double, displays: [BrightnessDisplay]) async -> [BrightnessDisplay] {
        state.withLock { s in
            s.writes.append((value, displays.map(\.id)))
            return displays.map { orig in
                var d = orig
                if d.isControllable {
                    d.value = value
                    if let idx = s.displays.firstIndex(where: { $0.id == d.id }) {
                        s.displays[idx].value = value
                    }
                }
                return d
            }
        }
    }
}

private final class CoreFixGammaBackend: DisplayGammaBackend, @unchecked Sendable {
    private let lock = NSLock()
    var tables: [UInt32: DisplayGammaTable] = [:]
    var identities: [UInt32: BrightnessDDC.Identity] = [:]

    func identity(_ id: UInt32) -> BrightnessDDC.Identity {
        lock.lock()
        defer { lock.unlock() }
        return identities[id] ?? .init(vendor: 1, product: 1, serial: id)
    }

    func read(_ id: UInt32) -> DisplayGammaTable? {
        lock.lock()
        defer { lock.unlock() }
        return tables[id]
    }

    func write(_ id: UInt32, table: DisplayGammaTable) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        tables[id] = table
        return true
    }
}

final class V200CoreFixTests: XCTestCase {

    // MARK: - P0-1 & P2-1: AccessoryBatteryMonitor Iterator & Multi-Part Dedupe

    func testDrainIteratorReleasesEachValidHandleExactlyOnceWithoutUAF() {
        var queue: [UInt32] = [101, 102, 103, 0]
        var released = Set<UInt32>()
        var events: [String] = []

        AccessoryBatteryMonitor.drainIterator(
            {
                queue.isEmpty ? 0 : queue.removeFirst()
            },
            release: { handle in
                XCTAssertNotEqual(handle, 0, "Zero sentinel must never be released")
                XCTAssertFalse(released.contains(handle), "Handle \(handle) released twice")
                released.insert(handle)
                events.append("release:\(handle)")
            },
            visit: { handle in
                XCTAssertFalse(released.contains(handle), "Handle \(handle) must stay retained during visit")
                events.append("visit:\(handle)")
            }
        )

        XCTAssertEqual(events, [
            "visit:101", "release:101",
            "visit:102", "release:102",
            "visit:103", "release:103"
        ])
    }

    func testDeduplicatePreservesMultiPartAccessoriesSharingSameName() {
        let rawSources: [[String: Any]] = [
            [
                kIOPSTypeKey: "Accessory Source",
                kIOPSNameKey: "AirPods Pro",
                "Accessory Identifier": "AA-BB-CC-01",
                "Part Identifier": "Left",
                "Accessory Category": "Headphone",
                kIOPSCurrentCapacityKey: 95,
                kIOPSMaxCapacityKey: 100,
                kIOPSIsPresentKey: true
            ],
            [
                kIOPSTypeKey: "Accessory Source",
                kIOPSNameKey: "AirPods Pro",
                "Accessory Identifier": "AA-BB-CC-01",
                "Part Identifier": "Right",
                "Accessory Category": "Headphone",
                kIOPSCurrentCapacityKey: 90,
                kIOPSMaxCapacityKey: 100,
                kIOPSIsPresentKey: true
            ],
            [
                kIOPSTypeKey: "Accessory Source",
                kIOPSNameKey: "AirPods Pro",
                "Accessory Identifier": "AA-BB-CC-01",
                "Part Identifier": "Case",
                "Accessory Category": "Audio Battery Case",
                kIOPSCurrentCapacityKey: 70,
                kIOPSMaxCapacityKey: 100,
                kIOPSIsChargingKey: true,
                kIOPSIsPresentKey: true
            ]
        ]

        let parsed = AccessoryBatteryMonitor.parseIOPS(rawSources)
        let deduped = AccessoryBatteryMonitor.deduplicate(parsed)
        XCTAssertEqual(deduped.count, 3, "Distinct #part hardware IDs must not be collapsed by identical display name")
        XCTAssertEqual(Set(deduped.map(\.percent)), [95, 90, 70])
    }

    // MARK: - P0-3 Core & P1-1: SwitchManager & PowerSourceMonitor

    func testTimedKeepAwakeDoesNotConvertToIndefiniteOnRestoreAndPreservesLowBatteryGuard() {
        let defaults = InMemoryUserDefaults()
        let assertion = CoreFixAssertionControl()
        let power = CoreFixPowerSourceMonitor()
        let manager = SwitchManager(
            defaults: defaults,
            finder: CoreFixFinderControl(),
            assertionControl: assertion,
            powerSourceMonitor: power,
            scheduleExpiryCallback: false
        )

        XCTAssertTrue(manager.setKeepAwake(true, duration: .minutes30, lowBatteryAutoRelease: false, lowBatteryThreshold: 20))
        XCTAssertFalse(
            defaults.bool(forKey: SwitchManager.keepAwakePreferenceKey),
            "Timed keep-awake sessions must not persist as permanent indefinite auto-restore across relaunch"
        )

        // Simulate app restart
        let relaunched = SwitchManager(
            defaults: defaults,
            finder: CoreFixFinderControl(),
            assertionControl: CoreFixAssertionControl(),
            powerSourceMonitor: CoreFixPowerSourceMonitor(),
            scheduleExpiryCallback: false
        )
        XCTAssertTrue(relaunched.restoreKeepAwakePreference())
        XCTAssertFalse(relaunched.getKeepAwakeStatus().isActive, "Timed keep-awake must not turn into indefinite after restart")

        // Indefinite with lowBatteryAutoRelease == false must restore with lowBatteryAutoRelease == false
        let manager2 = SwitchManager(
            defaults: defaults,
            finder: CoreFixFinderControl(),
            assertionControl: CoreFixAssertionControl(),
            powerSourceMonitor: CoreFixPowerSourceMonitor(),
            scheduleExpiryCallback: false
        )
        XCTAssertTrue(manager2.setKeepAwake(true, duration: .indefinite, lowBatteryAutoRelease: false, lowBatteryThreshold: 20))
        let relaunched2 = SwitchManager(
            defaults: defaults,
            finder: CoreFixFinderControl(),
            assertionControl: CoreFixAssertionControl(),
            powerSourceMonitor: CoreFixPowerSourceMonitor(),
            scheduleExpiryCallback: false
        )
        XCTAssertTrue(relaunched2.restoreKeepAwakePreference())
        XCTAssertTrue(relaunched2.getKeepAwakeStatus().isActive)
        XCTAssertFalse(relaunched2.getKeepAwakeStatus().lowBatteryAutoRelease, "Persisted lowBatteryAutoRelease=false must not be silently overridden on restore")
    }

    func testKeepAwakeCreateFailureClearsPersistedPreferenceAndNotifiesObserver() {
        let defaults = InMemoryUserDefaults()
        let assertion = CoreFixAssertionControl()
        assertion.shouldSucceed = true
        let manager = SwitchManager(
            defaults: defaults,
            finder: CoreFixFinderControl(),
            assertionControl: assertion,
            powerSourceMonitor: CoreFixPowerSourceMonitor(),
            scheduleExpiryCallback: false
        )

        XCTAssertTrue(manager.setKeepAwake(true, duration: .indefinite, lowBatteryAutoRelease: true))
        XCTAssertTrue(defaults.bool(forKey: SwitchManager.keepAwakePreferenceKey))

        let observed = OSAllocatedUnfairLock(initialState: [Bool]())
        manager.onKeepAwakeStatusChange = { status in
            observed.withLock { $0.append(status.isActive) }
        }
        assertion.shouldSucceed = false
        XCTAssertFalse(manager.setKeepAwake(true, duration: .indefinite, lowBatteryAutoRelease: true))
        XCTAssertFalse(defaults.bool(forKey: SwitchManager.keepAwakePreferenceKey))
        XCTAssertEqual(observed.withLock { $0.last }, false)
    }

    func testUpdatingLowBatteryGuardPreservesRemainingCountdown() {
        let defaults = InMemoryUserDefaults()
        let clock = CoreFixClock(Date(timeIntervalSince1970: 1_700_000_000))
        let manager = SwitchManager(
            defaults: defaults,
            finder: CoreFixFinderControl(),
            assertionControl: CoreFixAssertionControl(),
            powerSourceMonitor: CoreFixPowerSourceMonitor(),
            now: { clock.now() },
            scheduleExpiryCallback: false
        )

        XCTAssertTrue(manager.setKeepAwake(true, duration: .hours1, lowBatteryAutoRelease: true, lowBatteryThreshold: 20))
        let initialExpiresAt = manager.getKeepAwakeStatus().expiresAt
        clock.advance(by: 600)

        manager.updateKeepAwakeLowBatteryGuard(false)
        let afterToggle = manager.getKeepAwakeStatus()
        XCTAssertTrue(afterToggle.isActive)
        XCTAssertFalse(afterToggle.lowBatteryAutoRelease)
        XCTAssertEqual(afterToggle.expiresAt, initialExpiresAt, "Toggling low-battery guard must not reset the active timer")
    }

    func testEarlyExpiryTimerReschedulesAndZeroesOutOnceClockPassesDeadline() {
        let defaults = InMemoryUserDefaults()
        let clock = CoreFixClock(Date(timeIntervalSince1970: 1_700_000_000))
        let manager = SwitchManager(
            defaults: defaults,
            finder: CoreFixFinderControl(),
            assertionControl: CoreFixAssertionControl(),
            powerSourceMonitor: CoreFixPowerSourceMonitor(),
            now: { clock.now() },
            scheduleExpiryCallback: true
        )

        let expiredExpectation = expectation(description: "Keep awake expires after reschedule")
        let expiredStatusLock = OSAllocatedUnfairLock<KeepAwakeStatus?>(initialState: nil)
        manager.onKeepAwakeStatusChange = { status in
            if !status.isActive && status.lastReleaseReason == .timeout {
                let isFirst = expiredStatusLock.withLock { stored -> Bool in
                    guard stored == nil else { return false }
                    stored = status
                    return true
                }
                if isFirst { expiredExpectation.fulfill() }
            }
        }

        XCTAssertTrue(manager.setKeepAwake(true, duration: .indefinite, lowBatteryAutoRelease: true))
        // Trigger a short finite session by testing reschedule via internal helper
        manager.setTimedKeepAwakeForTesting(duration: .minutes30, timeoutOverride: 0.08)
        // Advance clock 140ms later so first wake (~80ms) sees now < expiresAt and must reschedule!
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.14) {
            clock.advance(by: 1.0)
        }

        wait(for: [expiredExpectation], timeout: 2.0)
        let expiredStatus = expiredStatusLock.withLock { $0 }
        XCTAssertEqual(expiredStatus?.isActive, false)
        XCTAssertEqual(expiredStatus?.lastReleaseReason, .timeout)
    }

    func testSystemPowerSourceMonitorConcurrentStartStopIsMemorySafe() {
        let monitor = SystemPowerSourceMonitor()
        let group = DispatchGroup()
        let queue = DispatchQueue(label: "test.power.concurrent", attributes: .concurrent)

        for i in 0..<80 {
            group.enter()
            queue.async {
                if i.isMultiple(of: 2) {
                    monitor.startObserving { _ in }
                } else {
                    monitor.stopObserving()
                }
                group.leave()
            }
        }

        let done = expectation(description: "Concurrent start/stop finished")
        group.notify(queue: .main) {
            monitor.stopObserving()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                done.fulfill()
            }
        }
        wait(for: [done], timeout: 5.0)
    }

    // MARK: - P1-2 & P1-6: SystemMonitor Preferred Disk & Intent Snapshot

    func testPreferredExternalDiskPathSurvivesTemporaryUnmountAndRestoresAutomatically() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("aetherswitch-vol-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let defaults = InMemoryUserDefaults()
        var currentNow: TimeInterval = 100
        let monitor = SystemMonitor(defaults: defaults, now: { currentNow })
        monitor.selectDisk(path: tempRoot.path)

        let m1 = monitor.sample(fullMetrics: false, activeTab: "overview", visibleMetrics: [.disk])
        XCTAssertEqual(m1.diskSelectedPath, tempRoot.path)
        XCTAssertEqual(monitor.selectedDiskPathForTesting, tempRoot.path)

        // Simulate temporary unmount
        try FileManager.default.removeItem(at: tempRoot)
        currentNow += 40
        let m2 = monitor.sample(fullMetrics: false, activeTab: "overview", visibleMetrics: [.disk])
        XCTAssertEqual(m2.diskSelectedPath, "/", "Should temporarily fall back to root when external volume is absent")
        XCTAssertEqual(
            monitor.selectedDiskPathForTesting,
            tempRoot.path,
            "Temporary absence must not permanently overwrite persisted preferredDiskPath"
        )
        XCTAssertEqual(defaults.string(forKey: SystemMonitor.selectedDiskPathKey), tempRoot.path)

        // Remount external volume
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        currentNow += 40
        let m3 = monitor.sample(fullMetrics: false, activeTab: "overview", visibleMetrics: [.disk])
        XCTAssertEqual(m3.diskSelectedPath, tempRoot.path, "Preferred volume should automatically recover on remount")
    }

    func testSampleIntentSnapshotLeaksNoHardwareHandlesInFoldedState() {
        let defaults = InMemoryUserDefaults()
        let monitor = SystemMonitor(defaults: defaults)

        _ = monitor.sample(fullMetrics: false, visibleMetrics: [.cpu, .ram])
        XCTAssertFalse(monitor.hasActiveGPUServiceForTesting)
        let baselineTempCount = TemperatureSensor.activeInstanceCount
        let baselineReportCount = ReportChannels.activeInstanceCount

        let metrics = monitor.sampleIntentSnapshot()
        XCTAssertGreaterThan(metrics.ramTotalGB, 0)
        XCTAssertFalse(monitor.hasActiveGPUServiceForTesting, "Intent snapshot must release GPU handle immediately")
        XCTAssertEqual(TemperatureSensor.activeInstanceCount, baselineTempCount, "Intent snapshot must not leave AppleSMC connection open")
        XCTAssertEqual(ReportChannels.activeInstanceCount, baselineReportCount, "Intent snapshot must not leave IOReport channels open")
    }

    // MARK: - P1-3, P1-4, P1-5: BrightnessManager & DisplayGammaBlackout

    @MainActor
    func testBuiltInPerDisplaySmoothIntermediateFramesDoNotOverwriteExternalFollowers() async {
        let defaults = InMemoryUserDefaults()
        let hardware = CoreFixBrightnessHardware(displays: [
            BrightnessDisplay(id: 1, name: "内置屏幕", control: .native, value: 0.50, isBuiltIn: true),
            BrightnessDisplay(id: 3, name: "Dell U2723QE", control: .ddc, value: 0.80, isBuiltIn: false)
        ])
        let manager = BrightnessManager(hardware: hardware, coalescingDelay: .zero, observeScreens: false, defaults: defaults)
        manager.setFollowExternalDisplays(true)
        manager.refresh()
        await manager.waitUntilIdle()

        // Adjust built-in display only from 0.50 -> 0.25
        manager.setDisplayBrightness(0.25, for: 1)

        // System fires smooth animation intermediate frames (0.40, 0.32) before settling at 0.25
        hardware.setDisplayValue(0.40, for: 1)
        manager.systemBrightnessChanged()
        await manager.waitUntilIdle()

        hardware.setDisplayValue(0.32, for: 1)
        manager.systemBrightnessChanged()
        await manager.waitUntilIdle()

        XCTAssertTrue(hardware.writes.isEmpty, "Smooth fade intermediate frames of built-in display must not overwrite external followers")
        XCTAssertEqual(manager.displayItems.first(where: { $0.id == 1 })?.brightness ?? -1, 0.25, accuracy: 0.001)
        XCTAssertEqual(manager.displayItems.first(where: { $0.id == 3 })?.brightness ?? -1, 0.80, accuracy: 0.001)
    }

    func testGammaBlackoutReconcilePreservesDPMSRecoveringDisplayLUT() {
        let backend = CoreFixGammaBackend()
        let orig = DisplayGammaTable(red: [0, 0.5, 1], green: [0, 0.5, 1], blue: [0, 0.5, 1])
        backend.tables = [1: orig, 3: orig]
        let blackout = DisplayGammaBlackout(backend: backend, defaults: InMemoryUserDefaults())

        XCTAssertTrue(blackout.setBlack(3))
        // Display 3 goes temporarily offline due to DPMS off, so online=[1] while preserving=[3]
        backend.identities[3] = .init(vendor: 0, product: 0, serial: 0)
        blackout.reconcile(online: [1], preserving: [3])

        XCTAssertTrue(blackout.isBlack(3) || backend.read(3)?.isBlack == true)
        backend.identities[3] = .init(vendor: 1, product: 1, serial: 3)
        XCTAssertTrue(blackout.restore(3))
        XCTAssertEqual(backend.read(3), orig, "Original Gamma LUT must stay preserved while DPMS recovering display is offline")
    }

    @MainActor
    func testSetBacklightOffAtZeroDoesNotBlackOutNonZeroExternalDisplayWhenBuiltInIsZero() async {
        let defaults = InMemoryUserDefaults()
        let hardware = CoreFixBrightnessHardware(displays: [
            BrightnessDisplay(id: 1, name: "内置屏幕", control: .native, value: 0.0, isBuiltIn: true),
            BrightnessDisplay(id: 3, name: "Dell U2723QE", control: .ddc, value: 0.80, isBuiltIn: false)
        ])
        let manager = BrightnessManager(hardware: hardware, coalescingDelay: .zero, observeScreens: false, defaults: defaults)
        manager.refresh()
        await manager.waitUntilIdle()

        manager.setBacklightOffAtZero(true)
        await manager.waitUntilIdle()

        XCTAssertTrue(hardware.writes.isEmpty, "Built-in being at 0 must not black out an external display that is at 0.80")
        XCTAssertEqual(manager.displayItems.first(where: { $0.id == 3 })?.brightness ?? -1, 0.80, accuracy: 0.001)
    }

    // MARK: - P2-5 & AdaptiveSamplingObserver

    func testHardwareMathParsesGreekMuJoulesAndPreservesLowGPUPower() {
        let parsed = HardwareMath.joules(500_000, unit: "μJ") // U+03BC
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed ?? -1, 0.5, accuracy: 0.0001)

        let power = HardwareMath.energyPower(
            channels: [
                (name: "CPU Energy", value: 1_500, unit: "mJ"),
                (name: "GPU Energy", value: 20, unit: "mJ")
            ],
            elapsed: 1.0
        )
        XCTAssertNotNil(power.gpuPowerWatts, "Idle GPU power below 0.05 W must not be discarded as nil")
        XCTAssertEqual(power.gpuPowerWatts ?? -1, 0.02, accuracy: 0.001)
    }

    func testAdaptiveSamplingObserverStopsDeliveringCallbacksAfterStop() {
        let center = NotificationCenter()
        let callbackCount = OSAllocatedUnfairLock(initialState: 0)
        let observer = AdaptiveSamplingObserver(notificationCenter: center) { _ in
            callbackCount.withLock { $0 += 1 }
        }

        center.post(name: ProcessInfo.thermalStateDidChangeNotification, object: nil)
        observer.stop()
        center.post(name: ProcessInfo.thermalStateDidChangeNotification, object: nil)

        XCTAssertEqual(callbackCount.withLock { $0 }, 1)
    }
}
