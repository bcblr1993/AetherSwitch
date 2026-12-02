import XCTest
import Darwin
@testable import ControlLite

final class ProcessSamplerTests: XCTestCase {
    /// 回归：proc_listallpids 返回的是进程个数而不是字节数。把它当字节数换算会让缓冲区只有真实进程数的
    /// 约四分之一，再被除以 4，结果只采样到 PID 最小的少数系统进程，主要进程榜单漏掉几乎所有用户应用。
    func testListPIDsCoversEveryRunningProcess() {
        var reference = [Int32](repeating: 0, count: 16_384)
        let total = Int(reference.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) })
        XCTAssertGreaterThan(total, 50, "测试环境应至少有数十个进程")
        let expected = Set(reference.prefix(total).filter { $0 > 0 })

        let listed = ProcessSampler.listPIDs()
        let covered = expected.intersection(listed).count
        // 采样期间进程会出现和退出，留出少量误差；旧实现只覆盖约 8%。
        XCTAssertGreaterThan(Double(covered) / Double(expected.count), 0.95,
                             "只列出了 \(covered)/\(expected.count) 个进程")
        XCTAssertTrue(listed.contains(getpid()), "必须包含当前进程")
        XCTAssertTrue(listed.contains(1), "必须包含 launchd")
        let sharedHighPID = try? XCTUnwrap(expected.intersection(listed).max())
        if let sharedHighPID {
            XCTAssertGreaterThanOrEqual(listed.max() ?? 0, sharedHighPID, "高 PID 进程不能被截断")
        }
        XCTAssertGreaterThanOrEqual(listed.max() ?? 0, getpid(), "最大 PID 不应低于当前进程")
        XCTAssertFalse(listed.contains { $0 <= 0 })
        XCTAssertEqual(Set(listed).count, listed.count, "不应有重复 PID")
    }

    func testSampleReportsProcessesBeyondTheLowestPIDs() {
        let sampler = ProcessSampler()
        _ = sampler.sample(.memory)
        let result = sampler.sample(.memory)
        XCTAssertTrue(result.available)
        XCTAssertGreaterThanOrEqual(result.items.count, 1)
        XCTAssertLessThanOrEqual(result.items.count, 5)
        XCTAssertTrue(result.items.allSatisfy { ($0.pid ?? 0) > 0 && !$0.name.isEmpty && !$0.valueString.isEmpty })
        XCTAssertTrue(ProcessSampler.listPIDs().contains(getpid()), "完整进程列表必须覆盖当前测试宿主进程")

        // 确定性验证高 PID 大内存进程不会被低 PID 截断（兼容冷启动 CI VM 低 PID 环境）
        var synthetic = (1...200).map { pid in
            ProcessSampler.Counter(
                pid: Int32(pid),
                started: 1,
                cpuTicks: 0,
                footprint: 1_048_576,
                readBytes: 0,
                writeBytes: 0
            )
        }
        synthetic.append(contentsOf: (50_001...50_005).map { pid in
            ProcessSampler.Counter(
                pid: Int32(pid),
                started: 1,
                cpuTicks: 0,
                footprint: UInt64(pid) * 1_048_576,
                readBytes: 0,
                writeBytes: 0
            )
        })
        let top5 = Array(ProcessSampler.rank(synthetic, previous: [:], elapsed: 1.0, mode: .memory).prefix(5))
        XCTAssertEqual(top5.map(\.pid), [50_005, 50_004, 50_003, 50_002, 50_001])
    }

    private func burnThreadCPUNanoseconds(_ minimumDelta: UInt64 = 3_000_000) {
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        var acc: UInt64 = 1
        while clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) &- start < minimumDelta {
            acc &+= 1
            if acc == 0 { break }
        }
    }

    func testSampleOverviewComputesBothCPUAndMemoryTopProcesses() {
        let sampler = ProcessSampler()
        let t0 = ProcessInfo.processInfo.systemUptime
        let first = sampler.sampleOverview(now: t0)
        XCTAssertFalse(first.cpu.available)
        XCTAssertTrue(first.cpu.pending, "首次概览采样需建立 CPU 基线")
        XCTAssertTrue(first.memory.available)
        XCTAssertFalse(first.memory.pending, "内存驻留集无需历史基线，首次即可返回")
        XCTAssertEqual(first.memory.items.count, 5)

        burnThreadCPUNanoseconds()
        let second = sampler.sampleOverview(now: t0 + 2.1)
        XCTAssertTrue(second.cpu.available)
        XCTAssertFalse(second.cpu.pending)
        XCTAssertFalse(second.cpu.items.isEmpty)
        XCTAssertEqual(second.memory.items.count, 5)
    }

    func testResolveNamePrefersFullExecutableNameOverTruncatedComm() {
        let currentName = ProcessSampler.resolveName(pid: getpid())
        XCTAssertFalse(currentName.isEmpty)
        XCTAssertNotEqual(currentName, "PID \(getpid())")
    }
}
