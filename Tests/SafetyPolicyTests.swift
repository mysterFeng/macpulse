import Foundation
import Darwin

var passed = 0
var failed = 0

func expect(_ condition: Bool, _ message: String) {
    if condition {
        passed += 1
    } else {
        failed += 1
        fputs("❌ FAIL: \(message)\n", stderr)
    }
}

func makeProc(
    pid: pid_t,
    ppid: pid_t = 1,
    comm: String = "proc",
    args: String? = nil,
    cpuPct: Double = 0,
    rssBytes: UInt64 = 10_000_000,
    elapsedSec: Int = 60,
    isSystemReadOnly: Bool = false
) -> ProcessRecord {
    ProcessRecord(
        pid: pid,
        ppid: ppid,
        uid: 501,
        comm: comm,
        args: args ?? comm,
        cpuPct: cpuPct,
        rssBytes: rssBytes,
        elapsedSec: elapsedSec,
        isSystemReadOnly: isSystemReadOnly,
        protectedReason: nil
    )
}

@main
struct SafetyPolicyTestRunner {
    static func main() {
        // 1. Protected processes must never be killable or flagged as anomalies
        let protectedCases: [ProcessRecord] = [
            makeProc(pid: 0, ppid: 0, comm: "kernel_task"),
            makeProc(pid: 1, ppid: 0, comm: "launchd"),
            makeProc(pid: 154, ppid: 1, comm: "WindowServer", args: "/System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer -daemon", cpuPct: 95),
            makeProc(pid: 300, ppid: 1, comm: "loginwindow"),
            makeProc(pid: 301, ppid: 1, comm: "Dock"),
            makeProc(pid: 302, ppid: 1, comm: "Finder"),
            makeProc(pid: 500, ppid: 1, comm: "Termbridge", args: "/Applications/Termbridge.app/Contents/MacOS/Termbridge", cpuPct: 50),
            makeProc(pid: 501, ppid: 500, comm: "termbridge-desktop", args: "/Applications/Termbridge.app/Contents/MacOS/termbridge-desktop -listen 127.0.0.1:0 -parent-pid 500", cpuPct: 60),
            makeProc(pid: 502, ppid: 1, comm: "termbridge-agent", args: "/Users/builder/.local/bin/termbridge-agent run", cpuPct: 50),
            makeProc(pid: 503, ppid: 1, comm: "tmux", args: "tmux -L termbridge -f /dev/null start-server", cpuPct: 45),
            makeProc(pid: 504, ppid: 1, comm: "Google Chrome", args: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", cpuPct: 70),
            makeProc(pid: 505, ppid: 1, comm: "Lark", args: "/Applications/Lark.app/Contents/MacOS/Lark", cpuPct: 50),
            makeProc(pid: 506, ppid: 1, comm: "Feishu", args: "/Applications/Feishu.app/Contents/MacOS/Feishu", cpuPct: 50),
            makeProc(pid: 507, ppid: 1, comm: "sysdaemon", args: "/usr/libexec/sysdaemon", cpuPct: 80, isSystemReadOnly: true),
        ]

        // Include self & parent ancestor chain
        let ancestorParent = makeProc(pid: 900, ppid: 1, comm: "parent_shell")
        let selfProc = makeProc(pid: 901, ppid: 900, comm: "macpulse_test")
        let allProtected = protectedCases + [ancestorParent, selfProc]
        let ancestors = SafetyPolicy.ancestorPIDs(from: allProtected, selfPID: 901)

        expect(ancestors.contains(901), "self PID must be in ancestors")
        expect(ancestors.contains(900), "parent PID must be in ancestors")
        expect(ancestors.contains(1), "PID 1 must be in ancestors")

        for proc in allProtected {
            let reason = SafetyPolicy.protectedReason(for: proc, ancestors: ancestors)
            expect(reason != nil, "Expected \(proc.comm) (pid \(proc.pid)) to be protected")
        }

        let protectedAnomalies = SafetyPolicy.classifyAnomalies(processes: allProtected, ancestors: ancestors)
        expect(protectedAnomalies.isEmpty, "Protected processes must never be classified as anomalies")

        // 2. Anomaly classification boundary checks
        let anomalyCases: [ProcessRecord] = [
            // Orphan termbridge-desktop (PPID == 1) -> MATCH
            makeProc(pid: 1001, ppid: 1, comm: "termbridge-desktop", args: "/Applications/Termbridge.app/Contents/MacOS/termbridge-desktop -listen 127.0.0.1:0", cpuPct: 12),
            // Replayd high CPU >= 25% -> MATCH
            makeProc(pid: 1002, ppid: 1, comm: "replayd", args: "/usr/libexec/replayd", cpuPct: 25.0, elapsedSec: 100),
            // Replayd running >= 24h and CPU >= 10% -> MATCH
            makeProc(pid: 1003, ppid: 1, comm: "replayd", args: "/usr/libexec/replayd -x", cpuPct: 10.5, elapsedSec: 86_400),
            // Replayd idle -> MUST NOT MATCH
            makeProc(pid: 1004, ppid: 1, comm: "replayd", args: "/usr/libexec/replayd", cpuPct: 2.0, elapsedSec: 90_000),
            // agent-browser stale (>= 2h) -> MATCH
            makeProc(pid: 1005, ppid: 1, comm: "chrome-headless", args: "/Users/builder/.agent-browser/browsers/chrome-mac/chrome --headless", cpuPct: 0.5, elapsedSec: 7_200),
            // agent-browser high CPU (>= 10%) -> MATCH
            makeProc(pid: 1006, ppid: 1, comm: "agent-browser", args: "agent-browser-darwin-arm64 daemon", cpuPct: 15.0, elapsedSec: 30),
            // agent-browser fresh and low CPU -> MUST NOT MATCH
            makeProc(pid: 1007, ppid: 1, comm: "agent-browser", args: "agent-browser-darwin-arm64 daemon", cpuPct: 1.0, elapsedSec: 60),
            // Test tmux残留 -> MATCH
            makeProc(pid: 1008, ppid: 1, comm: "tmux", args: "tmux -L termbridge-test-123 start-server", cpuPct: 0.2),
            makeProc(pid: 1009, ppid: 1, comm: "tmux", args: "tmux -L termbridge-e2e-xyz start-server", cpuPct: 0.2),
        ]

        let combined = allProtected + anomalyCases
        let groups = SafetyPolicy.classifyAnomalies(processes: combined, ancestors: ancestors)
        let byKind = Dictionary(uniqueKeysWithValues: groups.map { ($0.kind, $0) })

        expect(byKind[.orphanTermbridgeDesktop]?.pids == [1001], "orphan_termbridge_desktop should match only pid 1001")
        expect(Set(byKind[.runawayReplayd]?.pids ?? []) == Set([1002, 1003]), "runaway_replayd should match pids 1002, 1003")
        expect(Set(byKind[.staleAgentBrowser]?.pids ?? []) == Set([1005, 1006]), "stale_agent_browser should match pids 1005, 1006")
        expect(Set(byKind[.staleTestTmux]?.pids ?? []) == Set([1008, 1009]), "stale_test_tmux should match pids 1008, 1009")

        // 3. ProcessCleaner refuses protected PIDs
        let refuseOutcome = ProcessCleaner.terminate(targets: protectedCases, allProcesses: allProtected, selfPID: 901)
        expect(refuseOutcome.killed.isEmpty, "ProcessCleaner must not kill any protected process")
        expect(refuseOutcome.skippedProtected.count == protectedCases.count, "All protected targets must be recorded in skippedProtected")

        // 4. ProcessCleaner terminates a harmless spawned sleep process
        let sleeper = Process()
        sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleeper.arguments = ["60"]
        try! sleeper.run()
        let sleepPID = sleeper.processIdentifier
        let sleepRec = makeProc(pid: sleepPID, ppid: getpid(), comm: "sleep", args: "/bin/sleep 60", cpuPct: 0)
        let killOutcome = ProcessCleaner.terminate(targets: [sleepRec], allProcesses: [sleepRec], selfPID: getpid())
        sleeper.waitUntilExit()
        expect(killOutcome.killed.contains(where: { $0.pid == sleepPID }), "ProcessCleaner should cleanly terminate harmless sleep process")

        // 5. LaunchAgentManager writes & removes valid plist in temp directory
        let tmpPlist = FileManager.default.temporaryDirectory
            .appendingPathComponent("macpulse-test-la-\(UUID().uuidString)")
            .appendingPathComponent("local.macpulse.app.plist")
        let mgr = LaunchAgentManager(plistURL: tmpPlist)
        expect(!mgr.isEnabled, "Temp LaunchAgent should start disabled")
        do {
            try mgr.setEnabled(true, executablePath: "/Applications/MacPulse.app/Contents/MacOS/MacPulse")
            expect(mgr.isEnabled, "Temp LaunchAgent should be enabled after write")
            let data = try Data(contentsOf: tmpPlist)
            let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
            expect(plist?["Label"] as? String == LaunchAgentManager.label, "LaunchAgent plist Label mismatch")
            expect(plist?["RunAtLoad"] as? Bool == true, "LaunchAgent plist RunAtLoad must be true")
            try mgr.setEnabled(false)
            expect(!mgr.isEnabled, "Temp LaunchAgent should be removed after disable")
            try? FileManager.default.removeItem(at: tmpPlist.deletingLastPathComponent())
        } catch {
            expect(false, "LaunchAgentManager threw unexpected error: \(error)")
        }

        if failed == 0 {
            print("✅ All \(passed) assertions passed.")
        } else {
            fputs("❌ Tests failed: \(failed) failed, \(passed) passed.\n", stderr)
            exit(1)
        }
    }
}
