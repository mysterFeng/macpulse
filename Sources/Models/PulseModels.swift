import Foundation

enum AlertLevel: Int, Comparable {
    case normal = 0
    case warning = 1
    case critical = 2

    static func < (lhs: AlertLevel, rhs: AlertLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var label: String {
        switch self {
        case .normal: return "运行良好"
        case .warning: return "负载偏高"
        case .critical: return "需要关注"
        }
    }
}

enum MemoryPressureLevel: Int {
    case normal = 1
    case warning = 2
    case critical = 4

    var label: String {
        switch self {
        case .normal: return "正常"
        case .warning: return "偏高"
        case .critical: return "严重"
        }
    }
}

enum ThermalLevel: Int, Comparable {
    case nominal = 0
    case fair = 1
    case serious = 2
    case critical = 3

    static func < (lhs: ThermalLevel, rhs: ThermalLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var label: String {
        switch self {
        case .nominal: return "正常"
        case .fair: return "微温"
        case .serious: return "降频"
        case .critical: return "过热"
        }
    }
}

struct FanInfo: Equatable, Identifiable {
    let id: Int
    let rpm: Double
    let minRPM: Double
    let maxRPM: Double

    var ratio: Double {
        guard maxRPM > 0 else { return 0 }
        return min(max(rpm / maxRPM, 0), 1)
    }

    var isStopped: Bool {
        rpm < 50
    }
}

struct ThermalSnapshot: Equatable {
    let fans: [FanInfo]
    let cpuTempC: Double?
    let cpuPeakTempC: Double?
    let gpuTempC: Double?
    let batteryTempC: Double?
    let thermalLevel: ThermalLevel
    let usedHidFallback: Bool

    static let empty = ThermalSnapshot(
        fans: [],
        cpuTempC: nil,
        cpuPeakTempC: nil,
        gpuTempC: nil,
        batteryTempC: nil,
        thermalLevel: .nominal,
        usedHidFallback: false
    )

    var primaryFan: FanInfo? {
        fans.max(by: { $0.rpm < $1.rpm })
    }

    var maxFanRPM: Double {
        fans.map(\.rpm).max() ?? 0
    }
}

struct CPUSnapshot: Equatable {
    let userPct: Double
    let systemPct: Double
    let totalPct: Double

    static let empty = CPUSnapshot(userPct: 0, systemPct: 0, totalPct: 0)
}

struct MemorySnapshot: Equatable {
    let totalBytes: UInt64
    let appBytes: UInt64
    let wiredBytes: UInt64
    let compressedBytes: UInt64
    let cachedBytes: UInt64
    let pressure: MemoryPressureLevel

    var usedBytes: UInt64 {
        appBytes + wiredBytes + compressedBytes
    }

    var usedPct: Double {
        guard totalBytes > 0 else { return 0 }
        return min(max(Double(usedBytes) / Double(totalBytes) * 100.0, 0), 100)
    }

    static let empty = MemorySnapshot(
        totalBytes: 0,
        appBytes: 0,
        wiredBytes: 0,
        compressedBytes: 0,
        cachedBytes: 0,
        pressure: .normal
    )
}

struct DiskSnapshot: Equatable {
    let availableBytes: UInt64
    let totalBytes: UInt64

    var usedBytes: UInt64 {
        totalBytes >= availableBytes ? totalBytes - availableBytes : 0
    }

    var usedPct: Double {
        guard totalBytes > 0 else { return 0 }
        return min(max(Double(usedBytes) / Double(totalBytes) * 100.0, 0), 100)
    }

    var availableGB: Double {
        Double(availableBytes) / 1_000_000_000.0
    }

    var totalGB: Double {
        Double(totalBytes) / 1_000_000_000.0
    }

    static let empty = DiskSnapshot(availableBytes: 0, totalBytes: 0)
}

struct SystemSnapshot: Equatable {
    let cpu: CPUSnapshot
    let memory: MemorySnapshot
    let thermal: ThermalSnapshot
    let disk: DiskSnapshot
    let timestamp: Date

    static let empty = SystemSnapshot(
        cpu: .empty,
        memory: .empty,
        thermal: .empty,
        disk: .empty,
        timestamp: Date()
    )
}

struct ProcessRecord: Identifiable, Equatable {
    var id: pid_t { pid }
    let pid: pid_t
    let ppid: pid_t
    let uid: uid_t
    let comm: String
    let args: String
    let cpuPct: Double
    let rssBytes: UInt64
    let elapsedSec: Int
    let isSystemReadOnly: Bool
    var protectedReason: String?

    var isProtected: Bool {
        protectedReason != nil
    }

    var rssMB: Double {
        Double(rssBytes) / (1024.0 * 1024.0)
    }

    var displayName: String {
        if !comm.isEmpty { return comm }
        if let first = args.split(separator: " ").first {
            return URL(fileURLWithPath: String(first)).lastPathComponent
        }
        return "pid \(pid)"
    }
}

enum AnomalyGroupKind: String, CaseIterable, Identifiable {
    case orphanTermbridgeDesktop = "orphan_termbridge_desktop"
    case runawayReplayd = "runaway_replayd"
    case staleAgentBrowser = "stale_agent_browser"
    case staleTestTmux = "stale_test_tmux"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .orphanTermbridgeDesktop: return "Termbridge 孤儿后端"
        case .runawayReplayd: return "失控录屏进程 replayd"
        case .staleAgentBrowser: return "陈旧 agent-browser 浏览器"
        case .staleTestTmux: return "残留单测 tmux 服务"
        }
    }

    var subtitle: String {
        switch self {
        case .orphanTermbridgeDesktop: return "PPID=1，父进程已退出"
        case .runawayReplayd: return "异常高 CPU，结束后系统自动重启"
        case .staleAgentBrowser: return "长时间滞留或高占用的无头实例"
        case .staleTestTmux: return "termbridge-test-* / e2e-* 残留"
        }
    }
}

struct AnomalyGroup: Identifiable, Equatable {
    var id: String { kind.rawValue }
    let kind: AnomalyGroupKind
    let items: [ProcessRecord]

    var count: Int { items.count }
    var totalCPUPct: Double { items.reduce(0) { $0 + $1.cpuPct } }
    var totalRSSBytes: UInt64 { items.reduce(0) { $0 + $1.rssBytes } }
    var totalRSSMB: Double { Double(totalRSSBytes) / (1024.0 * 1024.0) }
    var pids: [pid_t] { items.map(\.pid) }
}

enum ProcessSortMode: String, CaseIterable, Identifiable {
    case cpu = "CPU"
    case memory = "内存"

    var id: String { rawValue }
}

struct CleanTargetResult: Equatable {
    let pid: pid_t
    let name: String
    let signalName: String
}

struct CleanOutcome: Equatable {
    let killed: [CleanTargetResult]
    let alreadyGone: [pid_t]
    let permissionDenied: [ProcessRecord]
    let skippedProtected: [ProcessRecord]
    let sudoHint: String?
    let timestamp: Date

    var freedRSSMB: Double {
        0 // populated in summary message via pre-clean snapshot
    }

    var summaryText: String {
        var parts: [String] = []
        if !killed.isEmpty {
            parts.append("已安全清理 \(killed.count) 个进程")
        }
        if !alreadyGone.isEmpty {
            parts.append("\(alreadyGone.count) 个已提前退出")
        }
        if !permissionDenied.isEmpty {
            parts.append("\(permissionDenied.count) 个需要 root 权限")
        }
        if !skippedProtected.isEmpty {
            parts.append("已拦截 \(skippedProtected.count) 个受保护进程")
        }
        return parts.isEmpty ? "没有可清理的目标" : parts.joined(separator: " · ")
    }
}

enum PulseFormat {
    static func bytes(_ value: UInt64) -> String {
        let gb = Double(value) / 1_073_741_824.0
        if gb >= 1.0 {
            return String(format: "%.1f GB", gb)
        }
        let mb = Double(value) / 1_048_576.0
        return String(format: "%.0f MB", mb)
    }

    static func duration(_ seconds: Int) -> String {
        if seconds >= 86_400 {
            let d = seconds / 86_400
            let h = (seconds % 86_400) / 3_600
            return "\(d)天\(h)时"
        }
        if seconds >= 3_600 {
            let h = seconds / 3_600
            let m = (seconds % 3_600) / 60
            return "\(h)时\(m)分"
        }
        if seconds >= 60 {
            return "\(seconds / 60)分"
        }
        return "\(max(seconds, 0))秒"
    }

    static func compactRPM(_ rpm: Double) -> String {
        if rpm >= 1000 {
            return String(format: "%.1fk", rpm / 1000.0)
        }
        return String(format: "%.0f", rpm)
    }
}
