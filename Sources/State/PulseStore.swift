import Foundation
import SwiftUI
import AppKit
import UserNotifications

@MainActor
final class MenuBarState: ObservableObject {
    @Published var statusText: String = "CPU 0% · MEM 0%"
    @Published var alertLevel: AlertLevel = .normal
}

@MainActor
final class PulseStore: ObservableObject {
    let menuBar = MenuBarState()

    @Published private(set) var system: SystemSnapshot = .empty
    @Published private(set) var cpuHistory: [Double] = []
    @Published private(set) var memoryHistory: [Double] = []
    @Published private(set) var allProcesses: [ProcessRecord] = []
    @Published private(set) var topProcesses: [ProcessRecord] = []
    @Published private(set) var anomalies: [AnomalyGroup] = []
    @Published private(set) var alertLevel: AlertLevel = .normal
    @Published private(set) var isPopoverOpen: Bool = false
    @Published private(set) var isCleaning: Bool = false
    @Published private(set) var lastCleanOutcome: CleanOutcome?
    @Published private(set) var lastError: String?
    @Published private(set) var lastUpdated: Date?
    @Published var confirmingKillPID: pid_t?

    @Published var sortMode: ProcessSortMode = .cpu {
        didSet { updateTopProcesses() }
    }

    @Published var showTempInMenuBar: Bool {
        didSet {
            UserDefaults.standard.set(showTempInMenuBar, forKey: Keys.showTemp)
            updateMenuBarState()
        }
    }

    @Published var showFanInMenuBar: Bool {
        didSet {
            UserDefaults.standard.set(showFanInMenuBar, forKey: Keys.showFan)
            updateMenuBarState()
        }
    }

    @Published var enableNotifications: Bool {
        didSet {
            UserDefaults.standard.set(enableNotifications, forKey: Keys.enableNotify)
            if enableNotifications {
                requestNotificationPermissionIfNeeded()
            }
        }
    }

    @Published private(set) var launchAtLogin: Bool = false

    private enum Keys {
        static let showTemp = "macpulse.showTempInMenuBar"
        static let showFan = "macpulse.showFanInMenuBar"
        static let enableNotify = "macpulse.enableNotifications"
    }

    private var latestSystem: SystemSnapshot = .empty
    private var latestCPUHistory: [Double] = []
    private var latestMemoryHistory: [Double] = []
    private var latestAllProcesses: [ProcessRecord] = []
    private var latestAnomalies: [AnomalyGroup] = []
    private var latestAlertLevel: AlertLevel = .normal
    private var latestLastUpdated: Date?

    private let metricsCollector = SystemMetricsCollector()
    private let processScanner = ProcessScanner()
    private let launchAgent = LaunchAgentManager()
    private let sampleQueue = DispatchQueue(label: "local.macpulse.sampler", qos: .utility)

    private let historyCapacity = 30
    private var timer: Timer?
    private var consecutiveHighCPU = 0
    private var consecutiveCriticalCPU = 0
    private var systemTickCounter = 0
    private var lastProcessScanTime: Date = .distantPast
    private var lastNotificationTime: Date = .distantPast
    private var confirmResetTask: DispatchWorkItem?
    private var outcomeClearTask: DispatchWorkItem?
    private var isSystemTickInFlight = false
    private var isProcessScanInFlight = false

    var anomalyCount: Int {
        latestAnomalies.reduce(0) { $0 + $1.count }
    }

    var totalAnomalyCPU: Double {
        latestAnomalies.reduce(0) { $0 + $1.totalCPUPct }
    }

    var totalAnomalyRSSBytes: UInt64 {
        latestAnomalies.reduce(0) { $0 + $1.totalRSSBytes }
    }

    init() {
        let defaults = UserDefaults.standard
        self.showTempInMenuBar = defaults.object(forKey: Keys.showTemp) as? Bool ?? false
        self.showFanInMenuBar = defaults.object(forKey: Keys.showFan) as? Bool ?? false
        self.enableNotifications = defaults.object(forKey: Keys.enableNotify) as? Bool ?? true
        self.launchAtLogin = launchAgent.isEnabled

        // Seed initial samples (two quick CPU reads establish a valid first delta).
        sampleSystem(forceProcessScan: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            self?.sampleSystem(forceProcessScan: true)
        }
        restartTimer()
    }

    deinit {
        timer?.invalidate()
        confirmResetTask?.cancel()
        outcomeClearTask?.cancel()
    }

    func setPopoverOpen(_ open: Bool) {
        guard isPopoverOpen != open else { return }
        isPopoverOpen = open
        if open {
            syncPublishedFromLatest()
            restartTimer()
            sampleSystem(forceProcessScan: true)
        } else {
            confirmingKillPID = nil
            confirmResetTask?.cancel()
            restartTimer()
        }
    }

    private func syncPublishedFromLatest() {
        system = latestSystem
        cpuHistory = latestCPUHistory
        memoryHistory = latestMemoryHistory
        allProcesses = latestAllProcesses
        anomalies = latestAnomalies
        if alertLevel != latestAlertLevel {
            alertLevel = latestAlertLevel
        }
        lastUpdated = latestLastUpdated
        updateTopProcesses()
    }

    func manualRefresh() {
        sampleSystem(forceProcessScan: true)
    }

    func toggleLaunchAtLogin() {
        let target = !launchAtLogin
        do {
            try launchAgent.setEnabled(target)
            launchAtLogin = launchAgent.isEnabled
            lastError = nil
        } catch {
            lastError = "开机自启动设置失败：\(error.localizedDescription)"
        }
    }

    func requestKill(for process: ProcessRecord) {
        guard !process.isProtected else { return }
        if confirmingKillPID == process.pid {
            confirmResetTask?.cancel()
            confirmingKillPID = nil
            executeClean(targets: [process])
        } else {
            confirmingKillPID = process.pid
            confirmResetTask?.cancel()
            let pid = process.pid
            let work = DispatchWorkItem { [weak self] in
                guard let store = self else { return }
                Task { @MainActor in
                    if store.confirmingKillPID == pid {
                        store.confirmingKillPID = nil
                    }
                }
            }
            confirmResetTask = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: work)
        }
    }

    func cleanAllAnomalies() {
        let targets = latestAnomalies.flatMap(\.items)
        guard !targets.isEmpty else { return }
        executeClean(targets: targets)
    }

    func cleanGroup(_ group: AnomalyGroup) {
        guard !group.items.isEmpty else { return }
        executeClean(targets: group.items)
    }

    func copySudoCommand(_ cmd: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(cmd, forType: .string)
    }

    func dismissOutcome() {
        outcomeClearTask?.cancel()
        lastCleanOutcome = nil
    }

    private func executeClean(targets: [ProcessRecord]) {
        guard !isCleaning else { return }
        isCleaning = true
        let snapshotProcs = latestAllProcesses

        sampleQueue.async { [weak self] in
            let outcome = ProcessCleaner.terminate(targets: targets, allProcesses: snapshotProcs)
            let updatedProcs = self?.processScanner.scan() ?? []
            let ancestors = SafetyPolicy.ancestorPIDs(from: updatedProcs)
            let updatedAnomalies = SafetyPolicy.classifyAnomalies(processes: updatedProcs, ancestors: ancestors, useCachedProtection: true)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isCleaning = false
                self.lastCleanOutcome = outcome
                self.latestAllProcesses = updatedProcs
                self.latestAnomalies = updatedAnomalies
                self.lastProcessScanTime = Date()
                if self.isPopoverOpen {
                    self.allProcesses = updatedProcs
                    self.anomalies = updatedAnomalies
                    self.updateTopProcesses()
                }
                self.recomputeAlertLevel()

                self.outcomeClearTask?.cancel()
                if outcome.permissionDenied.isEmpty {
                    let clear = DispatchWorkItem { [weak self] in
                        guard let store = self else { return }
                        Task { @MainActor in
                            store.lastCleanOutcome = nil
                        }
                    }
                    self.outcomeClearTask = clear
                    DispatchQueue.main.asyncAfter(deadline: .now() + 5.0, execute: clear)
                }
            }
        }
    }

    private func restartTimer() {
        timer?.invalidate()
        let interval: TimeInterval = isPopoverOpen ? 2.0 : 3.0
        let newTimer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            guard let store = self else { return }
            Task { @MainActor in
                store.sampleSystem(forceProcessScan: false)
            }
        }
        newTimer.tolerance = isPopoverOpen ? 0.2 : 0.6
        RunLoop.main.add(newTimer, forMode: .common)
        timer = newTimer
    }

    private func sampleSystem(forceProcessScan: Bool) {
        guard !isSystemTickInFlight else { return }
        isSystemTickInFlight = true
        let tick = systemTickCounter
        systemTickCounter &+= 1
        let needThermal = forceProcessScan || isPopoverOpen || showTempInMenuBar || showFanInMenuBar || (tick % 5 == 0)

        sampleQueue.async { [weak self] in
            guard let self else { return }
            let snap = self.metricsCollector.collect(includeThermal: needThermal)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isSystemTickInFlight = false
                self.latestSystem = snap
                self.latestLastUpdated = snap.timestamp
                self.appendHistory(cpu: snap.cpu.totalPct, mem: snap.memory.usedPct)
                if self.isPopoverOpen {
                    self.system = snap
                    self.lastUpdated = snap.timestamp
                    self.cpuHistory = self.latestCPUHistory
                    self.memoryHistory = self.latestMemoryHistory
                }

                if snap.cpu.totalPct >= 60.0 {
                    self.consecutiveHighCPU += 1
                } else {
                    self.consecutiveHighCPU = 0
                }
                if snap.cpu.totalPct >= 85.0 {
                    self.consecutiveCriticalCPU += 1
                } else {
                    self.consecutiveCriticalCPU = 0
                }

                let elapsedSinceProcScan = Date().timeIntervalSince(self.lastProcessScanTime)
                let shouldScanProcesses: Bool
                if forceProcessScan || self.isPopoverOpen {
                    shouldScanProcesses = true
                } else if self.consecutiveHighCPU >= 2 && elapsedSinceProcScan >= 15.0 {
                    shouldScanProcesses = true
                } else if elapsedSinceProcScan >= 30.0 {
                    shouldScanProcesses = true
                } else {
                    shouldScanProcesses = false
                }

                if shouldScanProcesses {
                    self.runProcessScan()
                } else {
                    self.recomputeAlertLevel()
                }
            }
        }
    }

    private func runProcessScan() {
        guard !isProcessScanInFlight else { return }
        isProcessScanInFlight = true

        sampleQueue.async { [weak self] in
            guard let self else { return }
            let procs = self.processScanner.scan()
            let ancestors = SafetyPolicy.ancestorPIDs(from: procs)
            let groups = SafetyPolicy.classifyAnomalies(processes: procs, ancestors: ancestors, useCachedProtection: true)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isProcessScanInFlight = false
                self.latestAllProcesses = procs
                self.latestAnomalies = groups
                self.lastProcessScanTime = Date()
                if self.isPopoverOpen {
                    self.allProcesses = procs
                    self.anomalies = groups
                    self.updateTopProcesses()
                }
                self.recomputeAlertLevel()
                self.maybeSendNotification()
            }
        }
    }

    private func appendHistory(cpu: Double, mem: Double) {
        latestCPUHistory.append(cpu)
        if latestCPUHistory.count > historyCapacity {
            latestCPUHistory.removeFirst(latestCPUHistory.count - historyCapacity)
        }
        latestMemoryHistory.append(mem)
        if latestMemoryHistory.count > historyCapacity {
            latestMemoryHistory.removeFirst(latestMemoryHistory.count - historyCapacity)
        }
    }

    private func updateTopProcesses() {
        let sorted: [ProcessRecord]
        switch sortMode {
        case .cpu:
            sorted = latestAllProcesses.sorted { lhs, rhs in
                if abs(lhs.cpuPct - rhs.cpuPct) > 0.05 {
                    return lhs.cpuPct > rhs.cpuPct
                }
                return lhs.rssBytes > rhs.rssBytes
            }
        case .memory:
            sorted = latestAllProcesses.sorted { lhs, rhs in
                if lhs.rssBytes != rhs.rssBytes {
                    return lhs.rssBytes > rhs.rssBytes
                }
                return lhs.cpuPct > rhs.cpuPct
            }
        }
        topProcesses = Array(sorted.prefix(8))
    }

    private func recomputeAlertLevel() {
        let cpuTemp = latestSystem.thermal.cpuPeakTempC ?? latestSystem.thermal.cpuTempC ?? 0
        let maxRPM = latestSystem.thermal.maxFanRPM
        let diskAvailGB = latestSystem.disk.availableGB
        let diskLow = latestSystem.disk.totalBytes > 0 && diskAvailGB < 20.0

        let nextAlert: AlertLevel
        if anomalyCount > 0 ||
            consecutiveCriticalCPU >= 3 ||
            cpuTemp >= 90.0 ||
            latestSystem.thermal.thermalLevel >= .serious ||
            latestSystem.memory.pressure == .critical {
            nextAlert = .critical
        } else if consecutiveHighCPU >= 2 ||
            latestSystem.memory.usedPct >= 85.0 ||
            cpuTemp >= 78.0 ||
            maxRPM >= 4500.0 ||
            diskLow ||
            latestSystem.memory.pressure == .warning {
            nextAlert = .warning
        } else {
            nextAlert = .normal
        }
        latestAlertLevel = nextAlert
        if isPopoverOpen && alertLevel != nextAlert {
            alertLevel = nextAlert
        }
        updateMenuBarState()
    }

    private func updateMenuBarState() {
        let cpu = Int(latestSystem.cpu.totalPct.rounded())
        let mem = Int(latestSystem.memory.usedPct.rounded())
        var parts = ["CPU \(cpu)%", "MEM \(mem)%"]

        if showTempInMenuBar, let temp = latestSystem.thermal.cpuPeakTempC ?? latestSystem.thermal.cpuTempC {
            parts.append("\(Int(temp.rounded()))°C")
        }
        if showFanInMenuBar, let fan = latestSystem.thermal.primaryFan, !fan.isStopped {
            parts.append(PulseFormat.compactRPM(fan.rpm))
        }
        var text = parts.joined(separator: " · ")
        if anomalyCount > 0 {
            text += " !\(anomalyCount)"
        }
        if menuBar.statusText != text {
            menuBar.statusText = text
        }
        if menuBar.alertLevel != latestAlertLevel {
            menuBar.alertLevel = latestAlertLevel
        }
    }

    private var canUseNotifications: Bool {
        Bundle.main.bundlePath.hasSuffix(".app")
    }

    private func requestNotificationPermissionIfNeeded() {
        guard canUseNotifications else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func maybeSendNotification() {
        guard enableNotifications, canUseNotifications, anomalyCount > 0 else { return }
        let now = Date()
        guard now.timeIntervalSince(lastNotificationTime) >= 900 else { return }
        lastNotificationTime = now

        let content = UNMutableNotificationContent()
        content.title = "MacPulse 检测到 \(anomalyCount) 个异常进程"
        let groupNames = latestAnomalies.map(\.kind.title).joined(separator: "、")
        content.body = "\(groupNames)（合计 CPU \(String(format: "%.0f%%", totalAnomalyCPU))），点击菜单栏图标可一键安全清理。"
        content.sound = .default

        let req = UNNotificationRequest(
            identifier: "local.macpulse.anomaly.\(Int(now.timeIntervalSince1970))",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
    }
}
