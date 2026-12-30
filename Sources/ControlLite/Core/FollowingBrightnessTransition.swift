import Foundation
import os

/// Retarget one running fade instead of cancelling and restarting it. Sleeping
/// after each presented frame prevents overdue frames from being replayed in a burst.
final class FollowingBrightnessTransition: Sendable {
    private struct State {
        var value: Double
        var target: Double
        var failed = false
        var stopped = false
        var worker: Task<Void, Never>?
    }
    private let state: OSAllocatedUnfairLock<State>
    private let interval: Duration
    private let apply: @Sendable (Double) -> Bool

    init(initial: Double, interval: Duration = .milliseconds(16), apply: @escaping @Sendable (Double) -> Bool) {
        state = OSAllocatedUnfairLock(initialState: State(value: initial, target: initial))
        self.interval = interval
        self.apply = apply
    }

    var value: Double { state.withLock { $0.value } }
    var target: Double { state.withLock { $0.target } }
    var failed: Bool { state.withLock { $0.failed } }
    var isRunning: Bool { state.withLock { $0.worker != nil } }

    @discardableResult
    func retarget(_ value: Double, animated: Bool = true) -> Bool {
        guard value.isFinite, (0...1).contains(value) else { return false }
        if animated {
            return state.withLock { state in
                guard !state.stopped else { return false }
                state.target = value
                state.failed = false
                if state.value != state.target, state.worker == nil {
                    state.worker = Task.detached { [self] in await run() }
                }
                return true
            }
        }
        if Thread.isMainThread {
            return state.withLock { state in
                guard !state.stopped else { return false }
                state.target = value
                state.failed = false
                if state.worker == nil {
                    state.worker = Task.detached { [self] in await runImmediate() }
                }
                return true
            }
        }
        let canProceed = state.withLock { state -> Bool in
            guard !state.stopped else { return false }
            state.target = value
            state.failed = false
            return true
        }
        guard canProceed else { return false }
        let ok = apply(value)
        return state.withLock { state in
            guard !state.stopped else { return false }
            state.failed = !ok
            if ok { state.value = value }
            if !state.failed, state.value != state.target, state.worker == nil {
                state.worker = Task.detached { [self] in await run() }
            }
            return !state.failed
        }
    }

    private func runImmediate() async {
        while let next = state.withLock({ state -> Double? in
            guard !state.stopped, !state.failed else {
                state.worker = nil
                return nil
            }
            return state.target
        }) {
            let ok = apply(next)
            let done = state.withLock { state -> Bool in
                guard !state.stopped else {
                    state.worker = nil
                    return true
                }
                state.failed = !ok
                if ok { state.value = next }
                if state.failed || state.value == state.target {
                    state.worker = nil
                    return true
                }
                return false
            }
            if done { break }
        }
    }

    private func run() async {
        while let next = state.withLock({ state -> Double? in
            guard !state.stopped, !state.failed, state.value != state.target else {
                state.worker = nil
                return nil
            }
            let delta = state.target - state.value
            // Follow the moving target from the last displayed value.
            // Bound each change so a stalled WindowServer cannot cause a large jump.
            let limit = state.value < 0.31 ? 0.015 : 0.04
            return abs(delta) < 0.002 ? state.target : state.value + max(-limit, min(limit, delta * 0.24))
        }) {
            let ok = apply(next)
            let shouldContinue = state.withLock { state -> Bool in
                guard !state.stopped else {
                    state.worker = nil
                    return false
                }
                state.failed = !ok
                if ok { state.value = next }
                if state.failed || state.value == state.target {
                    state.worker = nil
                    return false
                }
                return true
            }
            guard shouldContinue else { break }
            try? await Task.sleep(for: interval)
        }
    }

    func waitUntilIdle() async {
        while let worker = state.withLock({ $0.worker }) { await worker.value }
    }

    func stop() { state.withLock { $0.stopped = true } }
}

/// A separate lane for slow DDC writes on a dedicated non-cooperative GCD queue
/// (avoiding Swift Concurrency cooperative pool starvation). There is only one
/// in-flight write and one latest desired value; obsolete intermediate values never form a queue.
final class CoalescedBrightnessWriter: Sendable {
    private static let ioQueue = DispatchQueue(
        label: "com.aethernative.aetherswitch.ddc.writer",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private struct State {
        var desired: UInt16
        var applied: UInt16
        var failed = false
        var stopped = false
        var running = false
        var waiters: [CheckedContinuation<Void, Never>] = []
    }
    private let state: OSAllocatedUnfairLock<State>
    private let maximumStep: UInt16
    private let write: @Sendable (UInt16, @Sendable () -> Bool) -> Bool
    init(initial: UInt16, maximumStep: UInt16 = .max, write: @escaping @Sendable (UInt16, @Sendable () -> Bool) -> Bool) {
        state = OSAllocatedUnfairLock(initialState: State(desired: initial, applied: initial))
        self.maximumStep = max(1, maximumStep)
        self.write = write
    }
    var applied: UInt16 { state.withLock { $0.applied } }
    var failed: Bool { state.withLock { $0.failed } }
    var isRunning: Bool { state.withLock { $0.running } }
    private var mayWrite: Bool { state.withLock { !$0.stopped } }

    func request(_ value: UInt16) -> Bool {
        let shouldStart = state.withLock { state -> Bool? in
            guard !state.stopped, !state.failed else { return nil }
            state.desired = value
            if state.desired != state.applied, !state.running {
                state.running = true
                return true
            }
            return false
        }
        guard let shouldStart else { return false }
        if shouldStart {
            Self.ioQueue.async { [self] in drain() }
        }
        return true
    }
    private func drain() {
        while let value = state.withLock({ state -> UInt16? in
            guard !state.stopped, !state.failed, state.desired != state.applied else {
                state.running = false
                return nil
            }
            return state.desired > state.applied ? state.applied + min(maximumStep, state.desired - state.applied) :
                state.applied - min(maximumStep, state.applied - state.desired)
        }) {
            let success = write(value, { [self] in mayWrite })
            state.withLock { state in
                state.failed = !success && !state.stopped
                if success { state.applied = value }
            }
        }
        let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            guard !state.running else { return [] }
            let pending = state.waiters
            state.waiters.removeAll()
            return pending
        }
        for continuation in waiters {
            continuation.resume()
        }
    }
    func waitUntilIdle() async {
        await withCheckedContinuation { continuation in
            let resumeImmediately = state.withLock { state -> Bool in
                if !state.running { return true }
                state.waiters.append(continuation)
                return false
            }
            if resumeImmediately {
                continuation.resume()
            }
        }
    }
    func stop() { state.withLock { $0.stopped = true } }
}
