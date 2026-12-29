import Foundation
import Darwin

enum ProcessCleaner {
    static func terminate(
        targets: [ProcessRecord],
        allProcesses: [ProcessRecord],
        selfPID: pid_t = getpid(),
        timeoutSec: TimeInterval = 1.5,
        allowForceKill: Bool = true
    ) -> CleanOutcome {
        let ancestors = SafetyPolicy.ancestorPIDs(from: allProcesses, selfPID: selfPID)

        var seen = Set<pid_t>()
        var actionable: [ProcessRecord] = []
        var skippedProtected: [ProcessRecord] = []
        var alreadyGone: [pid_t] = []
        var permissionDenied: [ProcessRecord] = []
        var killed: [CleanTargetResult] = []

        for var target in targets {
            if seen.contains(target.pid) { continue }
            seen.insert(target.pid)

            // Defense-in-depth: re-verify protection immediately before signaling.
            if let reason = SafetyPolicy.protectedReason(for: target, ancestors: ancestors) {
                target.protectedReason = reason
                skippedProtected.append(target)
                continue
            }
            actionable.append(target)
        }

        var termSent: [ProcessRecord] = []
        for proc in actionable {
            if kill(proc.pid, SIGTERM) == 0 {
                termSent.append(proc)
            } else {
                let err = errno
                if err == ESRCH {
                    alreadyGone.append(proc.pid)
                } else if err == EPERM {
                    permissionDenied.append(proc)
                } else {
                    alreadyGone.append(proc.pid)
                }
            }
        }

        var survivors: [ProcessRecord] = []
        if !termSent.isEmpty {
            let deadline = Date().addingTimeInterval(timeoutSec)
            var remaining = termSent
            while !remaining.isEmpty && Date() < deadline {
                var next: [ProcessRecord] = []
                for proc in remaining {
                    if kill(proc.pid, 0) == 0 {
                        next.append(proc)
                    } else {
                        let err = errno
                        if err == ESRCH {
                            killed.append(CleanTargetResult(pid: proc.pid, name: proc.displayName, signalName: "SIGTERM"))
                        } else if err == EPERM {
                            permissionDenied.append(proc)
                        } else {
                            killed.append(CleanTargetResult(pid: proc.pid, name: proc.displayName, signalName: "SIGTERM"))
                        }
                    }
                }
                remaining = next
                if !remaining.isEmpty {
                    usleep(100_000)
                }
            }
            survivors = remaining
        }

        for proc in survivors {
            if !allowForceKill { continue }
            if kill(proc.pid, SIGKILL) == 0 {
                killed.append(CleanTargetResult(pid: proc.pid, name: proc.displayName, signalName: "SIGKILL"))
            } else {
                let err = errno
                if err == ESRCH {
                    killed.append(CleanTargetResult(pid: proc.pid, name: proc.displayName, signalName: "SIGTERM"))
                } else if err == EPERM {
                    permissionDenied.append(proc)
                }
            }
        }

        let sudoHint: String?
        if permissionDenied.isEmpty {
            sudoHint = nil
        } else {
            let pidStr = permissionDenied.map { String($0.pid) }.joined(separator: " ")
            sudoHint = "sudo kill -9 \(pidStr)"
        }

        return CleanOutcome(
            killed: killed,
            alreadyGone: alreadyGone,
            permissionDenied: permissionDenied,
            skippedProtected: skippedProtected,
            sudoHint: sudoHint,
            timestamp: Date()
        )
    }
}
