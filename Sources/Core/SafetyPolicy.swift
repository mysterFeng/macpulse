import Foundation
import Darwin

enum SafetyPolicy {
    static let protectedExactComms: Set<String> = [
        "WindowServer",
        "kernel_task",
        "launchd",
        "loginwindow",
        "Dock",
        "Finder",
    ]

    private static let protectedSuffixes: [String] = protectedExactComms.map { "/" + $0 }
    private static let protectedPrefixes: [String] = protectedExactComms.map { $0 + " " }

    static let protectedArgSubstrings: [String] = [
        "/Applications/Termbridge.app/Contents/MacOS/Termbridge",
        "termbridge-agent",
        "/Applications/Google Chrome.app/",
        "/Applications/Lark.app/",
        "/Applications/Feishu.app/",
    ]

    private static let testTmuxRegex = try! NSRegularExpression(pattern: #"\btmux\s+-L\s+termbridge-(?:test|e2e)-"#)
    private static let mainTmuxRegex = try! NSRegularExpression(pattern: #"\btmux\s+-L\s+termbridge(?:\s|$)"#)

    private static func matches(_ regex: NSRegularExpression, in text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        return regex.firstMatch(in: text, options: [], range: range) != nil
    }

    static func ancestorPIDs(from processes: [ProcessRecord], selfPID: pid_t = getpid()) -> Set<pid_t> {
        var parentMap: [pid_t: pid_t] = [:]
        parentMap.reserveCapacity(processes.count)
        for p in processes {
            parentMap[p.pid] = p.ppid
        }

        var chain = Set<pid_t>()
        var cur = selfPID
        while cur > 0 && !chain.contains(cur) {
            chain.insert(cur)
            if cur <= 1 { break }
            cur = parentMap[cur] ?? 0
        }
        return chain
    }

    static func protectedReason(for proc: ProcessRecord, ancestors: Set<pid_t>) -> String? {
        let pid = proc.pid
        if pid == 0 || pid == 1 {
            return "system_core_pid"
        }
        if ancestors.contains(pid) {
            return "self_or_ancestor_process"
        }

        let comm = proc.comm
        let args = proc.args
        if protectedExactComms.contains(comm) ||
            protectedSuffixes.contains(where: { args.hasSuffix($0) }) ||
            protectedPrefixes.contains(where: { args.hasPrefix($0) }) {
            return "protected_system_process:\(comm)"
        }

        if proc.isSystemReadOnly {
            return "system_other_user_process"
        }

        if args.contains("/Contents/MacOS/termbridge-desktop") && proc.ppid != 1 {
            return "active_termbridge_desktop"
        }

        if !args.contains("/.agent-browser/browsers/") {
            for needle in protectedArgSubstrings where args.contains(needle) {
                return "protected_app:\(needle.trimmingCharacters(in: CharacterSet(charactersIn: "/")))"
            }
        }

        if args.contains("tmux") && matches(mainTmuxRegex, in: args) && !matches(testTmuxRegex, in: args) {
            return "active_main_termbridge_tmux"
        }

        return nil
    }

    static func classifyAnomalies(processes: [ProcessRecord], ancestors: Set<pid_t>, useCachedProtection: Bool = false) -> [AnomalyGroup] {
        var buckets: [AnomalyGroupKind: [ProcessRecord]] = [:]

        for var proc in processes {
            if useCachedProtection {
                if proc.protectedReason != nil {
                    continue
                }
            } else if let reason = protectedReason(for: proc, ancestors: ancestors) {
                proc.protectedReason = reason
                continue
            }

            let args = proc.args

            if proc.ppid == 1 && args.contains("/Contents/MacOS/termbridge-desktop") {
                buckets[.orphanTermbridgeDesktop, default: []].append(proc)
                continue
            }

            if (args == "/usr/libexec/replayd" || args.hasPrefix("/usr/libexec/replayd ")) &&
                (proc.cpuPct >= 25.0 || (proc.elapsedSec >= 86_400 && proc.cpuPct >= 10.0)) {
                buckets[.runawayReplayd, default: []].append(proc)
                continue
            }

            if (args.contains("/.agent-browser/browsers/") || args.contains("agent-browser-darwin-")) &&
                !args.contains("/Applications/Google Chrome.app/") &&
                (proc.elapsedSec >= 7_200 || proc.cpuPct >= 10.0) {
                buckets[.staleAgentBrowser, default: []].append(proc)
                continue
            }

            if args.contains("tmux") && matches(testTmuxRegex, in: args) && !matches(mainTmuxRegex, in: args) {
                buckets[.staleTestTmux, default: []].append(proc)
                continue
            }
        }

        return AnomalyGroupKind.allCases.compactMap { kind in
            guard let items = buckets[kind], !items.isEmpty else { return nil }
            let sorted = items.sorted { $0.cpuPct > $1.cpuPct }
            return AnomalyGroup(kind: kind, items: sorted)
        }
    }
}
