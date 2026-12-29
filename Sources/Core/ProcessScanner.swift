import Foundation
import Darwin

final class ProcessScanner {
    private struct ProcKey: Hashable {
        let pid: pid_t
        let startSec: UInt64
    }

    private struct PrevSample {
        let totalTicks: UInt64
        let timestampNs: UInt64
    }

    private let timebaseFactor: Double
    private var prevSamples: [ProcKey: PrevSample] = [:]
    private var argsCache: [ProcKey: String] = [:]

    init() {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        if tb.denom > 0 {
            self.timebaseFactor = Double(tb.numer) / Double(tb.denom)
        } else {
            self.timebaseFactor = 1.0
        }
    }

    func scan() -> [ProcessRecord] {
        let nowNs = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
        let nowSec = Int(Date().timeIntervalSince1970)

        let estimated = proc_listallpids(nil, 0)
        guard estimated > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(estimated) + 128)
        let byteCount = Int32(pids.count * MemoryLayout<pid_t>.stride)
        let actualCount = proc_listallpids(&pids, byteCount)
        guard actualCount > 0 else { return [] }

        var records: [ProcessRecord] = []
        records.reserveCapacity(Int(actualCount))

        var missingPIDs = Set<pid_t>()
        var nextSamples: [ProcKey: PrevSample] = [:]
        nextSamples.reserveCapacity(Int(actualCount))
        var aliveKeys = Set<ProcKey>()
        aliveKeys.reserveCapacity(Int(actualCount))

        let expectedSize = Int32(MemoryLayout<proc_taskallinfo>.size)

        for i in 0..<Int(actualCount) {
            let pid = pids[i]
            if pid <= 0 { continue }

            var info = proc_taskallinfo()
            let ret = proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, &info, expectedSize)
            if ret != expectedSize {
                missingPIDs.insert(pid)
                continue
            }

            let startSec = UInt64(info.pbsd.pbi_start_tvsec)
            let key = ProcKey(pid: pid, startSec: startSec)
            aliveKeys.insert(key)

            let totalTicks = info.ptinfo.pti_total_user &+ info.ptinfo.pti_total_system
            var cpuPct = 0.0
            if let prev = prevSamples[key], nowNs > prev.timestampNs, totalTicks >= prev.totalTicks {
                let deltaNs = Double(nowNs - prev.timestampNs)
                let deltaCpuNs = Double(totalTicks - prev.totalTicks) * timebaseFactor
                cpuPct = (deltaCpuNs / deltaNs) * 100.0
            }
            nextSamples[key] = PrevSample(totalTicks: totalTicks, timestampNs: nowNs)

            let comm = withUnsafePointer(to: info.pbsd.pbi_comm) { ptr -> String in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXCOMLEN)) { cPtr in
                    String(cString: cPtr)
                }
            }

            let args: String
            if let cached = argsCache[key] {
                args = cached
            } else {
                let fetched = readCommandLine(pid: pid) ?? comm
                argsCache[key] = fetched
                args = fetched
            }

            let elapsedSec = startSec > 0 ? max(nowSec - Int(startSec), 0) : 0
            records.append(ProcessRecord(
                pid: pid,
                ppid: pid_t(info.pbsd.pbi_ppid),
                uid: info.pbsd.pbi_uid,
                comm: comm,
                args: args,
                cpuPct: cpuPct,
                rssBytes: info.ptinfo.pti_resident_size,
                elapsedSec: elapsedSec,
                isSystemReadOnly: false,
                protectedReason: nil
            ))
        }

        // Read-only fallback for other-user / system processes (e.g. WindowServer).
        if !missingPIDs.isEmpty {
            let sysRecords = readKinfoFallback(targetPIDs: missingPIDs, nowSec: nowSec)
            records.append(contentsOf: sysRecords)
        }

        prevSamples = nextSamples
        if argsCache.count > aliveKeys.count + 64 {
            argsCache = argsCache.filter { aliveKeys.contains($0.key) }
        }

        let ancestors = SafetyPolicy.ancestorPIDs(from: records)
        for idx in records.indices {
            records[idx].protectedReason = SafetyPolicy.protectedReason(for: records[idx], ancestors: ancestors)
        }

        return records
    }

    private func readCommandLine(pid: pid_t) -> String? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var length = 0
        guard sysctl(&mib, 3, nil, &length, nil, 0) == 0, length > MemoryLayout<Int32>.size else {
            return nil
        }

        let cappedLen = min(length, 65_536)
        var buffer = [UInt8](repeating: 0, count: cappedLen)
        var actualLen = cappedLen
        guard sysctl(&mib, 3, &buffer, &actualLen, nil, 0) == 0, actualLen > MemoryLayout<Int32>.size else {
            return nil
        }

        let argc = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
        guard argc > 0 else { return nil }

        var idx = MemoryLayout<Int32>.size
        // Skip executable path
        while idx < actualLen && buffer[idx] != 0 { idx += 1 }
        // Skip null padding bytes between exec path and argv[0]
        while idx < actualLen && buffer[idx] == 0 { idx += 1 }

        var parts: [String] = []
        parts.reserveCapacity(min(Int(argc), 32))
        var remaining = Int(argc)
        while idx < actualLen && remaining > 0 {
            let start = idx
            while idx < actualLen && buffer[idx] != 0 { idx += 1 }
            if idx > start {
                let slice = buffer[start..<idx]
                if let s = String(bytes: slice, encoding: .utf8) ?? String(bytes: slice, encoding: .isoLatin1) {
                    parts.append(s)
                }
            }
            idx += 1
            remaining -= 1
        }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: " ")
    }

    private func readKinfoFallback(targetPIDs: Set<pid_t>, nowSec: Int) -> [ProcessRecord] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var length = 0
        guard sysctl(&mib, 4, nil, &length, nil, 0) == 0, length > 0 else {
            return []
        }

        let stride = MemoryLayout<kinfo_proc>.stride
        let count = (length / stride) + 16
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: count)
        var actualLen = count * stride
        guard sysctl(&mib, 4, &procs, &actualLen, nil, 0) == 0 else {
            return []
        }

        let actualCount = actualLen / stride
        var result: [ProcessRecord] = []
        for i in 0..<actualCount {
            let kp = procs[i]
            let pid = kp.kp_proc.p_pid
            guard pid > 0, targetPIDs.contains(pid) else { continue }

            let comm = withUnsafePointer(to: kp.kp_proc.p_comm) { ptr -> String in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXCOMLEN) + 1) { cPtr in
                    String(cString: cPtr)
                }
            }
            let cpuPct = Double(kp.kp_proc.p_pctcpu) / 2048.0 * 100.0
            let startSec = kp.kp_proc.p_starttime.tv_sec
            let elapsedSec = startSec > 0 ? max(nowSec - Int(startSec), 0) : 0
            result.append(ProcessRecord(
                pid: pid,
                ppid: kp.kp_eproc.e_ppid,
                uid: kp.kp_eproc.e_ucred.cr_uid,
                comm: comm,
                args: comm,
                cpuPct: max(cpuPct, 0),
                rssBytes: 0,
                elapsedSec: elapsedSec,
                isSystemReadOnly: true,
                protectedReason: nil
            ))
        }
        return result
    }
}
