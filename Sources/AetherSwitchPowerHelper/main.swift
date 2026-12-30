import Foundation
import IOKit
import AetherSwitchPowerShared

/// 仅执行固定路径 `/usr/bin/pmset -a disablesleep 0|1` 的最小特权执行器，不调用任何 shell。
private enum PMSetExecutor {
    static func setSleepDisabled(_ disabled: Bool) -> Result<Void, PowerHelperExecutionError> {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        task.arguments = ["-a", "disablesleep", disabled ? "1" : "0"]
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        let errPipe = Pipe()
        task.standardError = errPipe

        let done = DispatchSemaphore(value: 0)
        task.terminationHandler = { _ in
            done.signal()
        }

        do {
            try task.run()
            if done.wait(timeout: .now() + 5.0) == .timedOut {
                task.terminate()
                if done.wait(timeout: .now() + 0.2) == .timedOut, task.isRunning {
                    kill(task.processIdentifier, SIGKILL)
                    _ = done.wait(timeout: .now() + 0.5)
                }
                return .failure(PowerHelperExecutionError("pmset timed out"))
            }
            if task.terminationStatus == 0 {
                return .success(())
            }
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            let errText = String(data: errData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let suffix = errText.isEmpty ? "exit \(task.terminationStatus)" : errText
            return .failure(PowerHelperExecutionError("pmset failed: \(suffix)"))
        } catch {
            return .failure(PowerHelperExecutionError("failed to launch pmset: \(error.localizedDescription)"))
        }
    }

    static func readSleepDisabled() -> Bool? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        guard let prop = IORegistryEntryCreateCFProperty(
            service,
            "SleepDisabled" as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() else {
            return nil
        }
        if let number = prop as? NSNumber {
            return number.boolValue
        }
        return nil
    }
}

private final class PowerHelperClientEndpoint: NSObject, AetherSwitchPowerHelperProtocol, @unchecked Sendable {
    private let sessionID: UUID
    private let tracker: PowerHelperSessionTracker
    private let onActivity: @Sendable () -> Void

    init(sessionID: UUID, tracker: PowerHelperSessionTracker, onActivity: @escaping @Sendable () -> Void) {
        self.sessionID = sessionID
        self.tracker = tracker
        self.onActivity = onActivity
    }

    func setSleepDisabled(_ disabled: Bool, reply: @escaping (Bool, String?) -> Void) {
        onActivity()
        switch tracker.setSleepDisabled(disabled, for: sessionID) {
        case .success:
            reply(true, nil)
        case .failure(let error):
            reply(false, error.message)
        }
    }

    func readSleepDisabled(reply: @escaping (Bool, Bool) -> Void) {
        onActivity()
        if let value = PMSetExecutor.readSleepDisabled() {
            reply(true, value)
        } else {
            reply(false, false)
        }
    }

    func ping(reply: @escaping (String) -> Void) {
        onActivity()
        reply(AetherSwitchPowerHelperConstants.protocolVersion)
    }
}

private final class PowerHelperDaemon: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    private let listener: NSXPCListener
    private let tracker: PowerHelperSessionTracker
    private let clientRequirement: String?
    private let stateQueue = DispatchQueue(label: "com.aethernative.aetherswitch.powerhelper.state")
    private var processWatchers: [UUID: DispatchSourceProcess] = [:]
    private var idleExitTimer: DispatchWorkItem?
    private var sigtermSource: DispatchSourceSignal?
    private var activeConnectionCount = 0

    override init() {
        self.listener = NSXPCListener(machServiceName: AetherSwitchPowerHelperConstants.machServiceName)
        self.tracker = PowerHelperSessionTracker { disabled in
            PMSetExecutor.setSleepDisabled(disabled)
        }
        if let teamID = PowerHelperCodeSigning.currentProcessTeamIdentifier() {
            self.clientRequirement = PowerHelperCodeSigning.requirementString(
                bundleIdentifier: AetherSwitchPowerHelperConstants.mainAppBundleIdentifier,
                teamIdentifier: teamID
            )
        } else {
            self.clientRequirement = nil
        }
        super.init()
        self.listener.delegate = self
    }

    func run() -> Never {
        signal(SIGTERM, SIG_IGN)
        let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: stateQueue)
        term.setEventHandler { [weak self] in
            self?.tracker.restoreIfNeededForShutdown()
            exit(0)
        }
        term.resume()
        sigtermSource = term

        listener.resume()
        scheduleIdleExitIfInactive()
        dispatchMain()
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        // 严格要求已签名的同团队 AetherSwitch 主进程才能接入，防止本地提权滥用。
        guard let requirement = clientRequirement else {
            return false
        }
        newConnection.setCodeSigningRequirement(requirement)

        let sessionID = UUID()
        let pid = newConnection.processIdentifier
        let interface = NSXPCInterface(with: AetherSwitchPowerHelperProtocol.self)
        newConnection.exportedInterface = interface
        newConnection.exportedObject = PowerHelperClientEndpoint(
            sessionID: sessionID,
            tracker: tracker,
            onActivity: { [weak self] in
                guard let self else { return }
                self.stateQueue.async {
                    self.cancelIdleExit()
                }
            }
        )

        stateQueue.async { [weak self] in
            guard let self else { return }
            self.activeConnectionCount += 1
            self.cancelIdleExit()
            if pid > 0 {
                let watcher = DispatchSource.makeProcessSource(
                    identifier: pid,
                    eventMask: .exit,
                    queue: self.stateQueue
                )
                watcher.setEventHandler { [weak self] in
                    self?.handleSessionEnded(sessionID: sessionID)
                }
                watcher.resume()
                self.processWatchers[sessionID] = watcher
            }
        }

        newConnection.invalidationHandler = { [weak self] in
            guard let self else { return }
            self.stateQueue.async {
                self.handleConnectionClosed(sessionID: sessionID)
            }
        }
        newConnection.interruptionHandler = { [weak self] in
            guard let self else { return }
            self.stateQueue.async {
                self.handleSessionEnded(sessionID: sessionID)
            }
        }
        newConnection.resume()
        return true
    }

    private func handleSessionEnded(sessionID: UUID) {
        if let watcher = processWatchers.removeValue(forKey: sessionID) {
            watcher.cancel()
        }
        tracker.sessionDisconnected(sessionID)
        scheduleIdleExitIfInactive()
    }

    private func handleConnectionClosed(sessionID: UUID) {
        activeConnectionCount = max(0, activeConnectionCount - 1)
        handleSessionEnded(sessionID: sessionID)
    }

    private func cancelIdleExit() {
        idleExitTimer?.cancel()
        idleExitTimer = nil
    }

    private func scheduleIdleExitIfInactive() {
        cancelIdleExit()
        guard activeConnectionCount == 0, !tracker.snapshot.sleepDisabledApplied else {
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard self.activeConnectionCount == 0, !self.tracker.snapshot.sleepDisabledApplied else {
                return
            }
            exit(0)
        }
        idleExitTimer = work
        stateQueue.asyncAfter(deadline: .now() + 15.0, execute: work)
    }
}

private let daemon = PowerHelperDaemon()
daemon.run()
