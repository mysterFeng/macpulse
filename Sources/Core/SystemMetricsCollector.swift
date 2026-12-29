import Foundation
import Darwin

final class SystemMetricsCollector {
    private struct CPULoadSample {
        let user: UInt64
        let system: UInt64
        let nice: UInt64
        let idle: UInt64
    }

    private var prevCPU: CPULoadSample?
    private var cachedDisk: DiskSnapshot = .empty
    private var lastDiskSampleTime: Date = .distantPast
    private var cachedThermal: ThermalSnapshot = .empty
    private let totalMemoryBytes: UInt64
    private let pageSize: UInt64

    init() {
        var memSize: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        if sysctlbyname("hw.memsize", &memSize, &size, nil, 0) == 0 {
            self.totalMemoryBytes = memSize
        } else {
            self.totalMemoryBytes = ProcessInfo.processInfo.physicalMemory
        }

        var vmPageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &vmPageSize)
        self.pageSize = UInt64(vmPageSize > 0 ? vmPageSize : 16_384)
    }

    func collect(includeThermal: Bool = true) -> SystemSnapshot {
        let cpu = sampleCPU()
        let memory = sampleMemory()
        let thermal: ThermalSnapshot
        if includeThermal || cachedThermal == .empty {
            thermal = sampleThermal()
            cachedThermal = thermal
        } else {
            thermal = cachedThermal
        }
        let disk = sampleDisk()
        return SystemSnapshot(
            cpu: cpu,
            memory: memory,
            thermal: thermal,
            disk: disk,
            timestamp: Date()
        )
    }

    private func sampleCPU() -> CPUSnapshot {
        var cpuCount: natural_t = 0
        var infoArray: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0

        let kr = host_processor_info(
            mach_host_self(),
            PROCESSOR_CPU_LOAD_INFO,
            &cpuCount,
            &infoArray,
            &infoCount
        )
        guard kr == KERN_SUCCESS, let info = infoArray else {
            return .empty
        }
        defer {
            let byteCount = vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), byteCount)
        }

        var user: UInt64 = 0
        var system: UInt64 = 0
        var nice: UInt64 = 0
        var idle: UInt64 = 0
        let stride = Int(CPU_STATE_MAX)
        for core in 0..<Int(cpuCount) {
            let base = core * stride
            user &+= UInt64(bitPattern: Int64(info[base + Int(CPU_STATE_USER)]))
            system &+= UInt64(bitPattern: Int64(info[base + Int(CPU_STATE_SYSTEM)]))
            nice &+= UInt64(bitPattern: Int64(info[base + Int(CPU_STATE_NICE)]))
            idle &+= UInt64(bitPattern: Int64(info[base + Int(CPU_STATE_IDLE)]))
        }

        let current = CPULoadSample(user: user, system: system, nice: nice, idle: idle)
        defer { prevCPU = current }

        guard let prev = prevCPU else {
            return .empty
        }

        let dUser = current.user &- prev.user
        let dSys = current.system &- prev.system
        let dNice = current.nice &- prev.nice
        let dIdle = current.idle &- prev.idle
        let dTotal = dUser &+ dSys &+ dNice &+ dIdle
        guard dTotal > 0 else {
            return .empty
        }

        let userPct = Double(dUser &+ dNice) / Double(dTotal) * 100.0
        let sysPct = Double(dSys) / Double(dTotal) * 100.0
        let totalPct = min(max(userPct + sysPct, 0), 100)
        return CPUSnapshot(userPct: userPct, systemPct: sysPct, totalPct: totalPct)
    }

    private func sampleMemory() -> MemorySnapshot {
        var vmStats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &vmStats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else {
            return .empty
        }

        let internalPages = UInt64(vmStats.internal_page_count)
        let purgeablePages = UInt64(vmStats.purgeable_count)
        let externalPages = UInt64(vmStats.external_page_count)
        let wirePages = UInt64(vmStats.wire_count)
        let compressorPages = UInt64(vmStats.compressor_page_count)

        let appPages = internalPages >= purgeablePages ? internalPages - purgeablePages : 0
        let appBytes = appPages * pageSize
        let wiredBytes = wirePages * pageSize
        let compressedBytes = compressorPages * pageSize
        let cachedBytes = (externalPages + purgeablePages) * pageSize

        var rawPressure: Int32 = 1
        var pSize = MemoryLayout<Int32>.size
        _ = sysctlbyname("kern.memorystatus_vm_pressure_level", &rawPressure, &pSize, nil, 0)
        let pressure: MemoryPressureLevel
        switch rawPressure {
        case 4: pressure = .critical
        case 2: pressure = .warning
        default: pressure = .normal
        }

        return MemorySnapshot(
            totalBytes: totalMemoryBytes,
            appBytes: appBytes,
            wiredBytes: wiredBytes,
            compressedBytes: compressedBytes,
            cachedBytes: cachedBytes,
            pressure: pressure
        )
    }

    private func sampleThermal() -> ThermalSnapshot {
        let raw = mp_sensors_read()
        var fans: [FanInfo] = []
        let fanCount = min(max(Int(raw.fanCount), 0), 4)
        let rpms = [raw.fanRPM.0, raw.fanRPM.1, raw.fanRPM.2, raw.fanRPM.3]
        let mins = [raw.fanMinRPM.0, raw.fanMinRPM.1, raw.fanMinRPM.2, raw.fanMinRPM.3]
        let maxs = [raw.fanMaxRPM.0, raw.fanMaxRPM.1, raw.fanMaxRPM.2, raw.fanMaxRPM.3]
        for i in 0..<fanCount {
            fans.append(FanInfo(
                id: i,
                rpm: Double(rpms[i]),
                minRPM: Double(mins[i]),
                maxRPM: Double(maxs[i])
            ))
        }

        let level: ThermalLevel
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: level = .nominal
        case .fair: level = .fair
        case .serious: level = .serious
        case .critical: level = .critical
        @unknown default: level = .nominal
        }

        return ThermalSnapshot(
            fans: fans,
            cpuTempC: raw.hasCpuTemp != 0 ? Double(raw.cpuTempC) : nil,
            cpuPeakTempC: raw.hasCpuTemp != 0 ? Double(raw.cpuPeakTempC) : nil,
            gpuTempC: raw.hasGpuTemp != 0 ? Double(raw.gpuTempC) : nil,
            batteryTempC: raw.hasBatteryTemp != 0 ? Double(raw.batteryTempC) : nil,
            thermalLevel: level,
            usedHidFallback: raw.usedHidFallback != 0
        )
    }

    private func sampleDisk() -> DiskSnapshot {
        let now = Date()
        if cachedDisk.totalBytes > 0 && now.timeIntervalSince(lastDiskSampleTime) < 30.0 {
            return cachedDisk
        }
        let url = URL(fileURLWithPath: "/")
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]) else {
            return cachedDisk
        }
        let available = UInt64(max(values.volumeAvailableCapacityForImportantUsage ?? 0, 0))
        let total = UInt64(max(values.volumeTotalCapacity ?? 0, 0))
        let snap = DiskSnapshot(availableBytes: available, totalBytes: total)
        if total > 0 {
            cachedDisk = snap
            lastDiskSampleTime = now
        }
        return snap
    }
}
