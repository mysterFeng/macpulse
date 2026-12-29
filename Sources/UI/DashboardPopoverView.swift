import SwiftUI
import AppKit

struct DashboardPopoverView: View {
    @ObservedObject var store: PulseStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            metricsGrid
            ThermalDiskBarView(thermal: store.system.thermal, disk: store.system.disk)
            AnomalyCardView(store: store)
            ProcessListView(store: store)
            if let err = store.lastError {
                Text(err)
                    .font(.system(size: 10))
                    .foregroundStyle(.red)
            }
            Divider()
            footer
        }
        .padding(14)
        .frame(width: 384)
        .background(PopoverWindowObserver { visible in
            store.setPopoverOpen(visible)
        })
        .onDisappear { store.setPopoverOpen(false) }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(alertColor)
                .frame(width: 8, height: 8)
            Text("MacPulse")
                .font(.system(size: 14, weight: .semibold))
            Text(store.alertLevel.label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(alertColor)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(alertColor.opacity(0.14), in: Capsule())

            Spacer()

            Button(action: { store.manualRefresh() }) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12))
            }
            .buttonStyle(.borderless)
            .help("立即刷新")

            Menu {
                Toggle("菜单栏显示温度", isOn: $store.showTempInMenuBar)
                Toggle("菜单栏显示风扇 RPM", isOn: $store.showFanInMenuBar)
                Toggle("异常进程系统通知", isOn: $store.enableNotifications)
                Divider()
                Button(action: { store.toggleLaunchAtLogin() }) {
                    Label(
                        store.launchAtLogin ? "取消开机自启动" : "开启开机自启动",
                        systemImage: store.launchAtLogin ? "checkmark" : "power"
                    )
                }
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 12))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 20)
            .help("偏好设置")
        }
    }

    private var metricsGrid: some View {
        let cpuVal = store.system.cpu.totalPct
        let cpuValueColor: Color = cpuVal >= 80 ? .red : (cpuVal >= 60 ? .orange : .primary)
        let cpuChartColor: Color = cpuVal >= 80 ? .red : (cpuVal >= 60 ? .orange : Color(red: 0.35, green: 0.72, blue: 1.0))

        let memVal = store.system.memory.usedPct
        let memValueColor: Color = memVal >= 92 ? .red : (memVal >= 85 ? .orange : .primary)
        let memChartColor: Color = memVal >= 92 ? .red : (memVal >= 85 ? .orange : .teal)

        return HStack(spacing: 10) {
            metricCard(
                title: "CPU",
                value: String(format: "%.0f%%", cpuVal),
                detail: String(format: "用户 %.0f%% · 系统 %.0f%%", store.system.cpu.userPct, store.system.cpu.systemPct),
                valueColor: cpuValueColor,
                chartColor: cpuChartColor,
                samples: store.cpuHistory
            )
            metricCard(
                title: "内存 · \(store.system.memory.pressure.label)",
                value: String(format: "%.0f%%", memVal),
                detail: "压缩 \(PulseFormat.bytes(store.system.memory.compressedBytes)) · 联动 \(PulseFormat.bytes(store.system.memory.wiredBytes))",
                valueColor: memValueColor,
                chartColor: memChartColor,
                samples: store.memoryHistory
            )
        }
    }

    private func metricCard(
        title: String,
        value: String,
        detail: String,
        valueColor: Color,
        chartColor: Color,
        samples: [Double]
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(value)
                    .font(.system(size: 18, weight: .bold).monospacedDigit())
                    .foregroundStyle(valueColor)
            }
            SparklineView(samples: samples, color: chartColor)
                .frame(height: 28)
            Text(detail)
                .font(.system(size: 9.5).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var footer: some View {
        HStack {
            if let ts = store.lastUpdated {
                Text("采样于 \(Self.timeFormatter.string(from: ts)) · \(store.allProcesses.count) 进程")
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.tertiary)
            } else {
                Text("初始化中…")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
            Spacer()
            Button("退出") {
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.borderless)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
        }
    }

    private var alertColor: Color {
        switch store.alertLevel {
        case .normal: return .green
        case .warning: return .orange
        case .critical: return .red
        }
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
}

struct SparklineView: View {
    let samples: [Double]
    let color: Color

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let pts = normalizedPoints(width: w, height: h)

            ZStack {
                if pts.count >= 2 {
                    Path { path in
                        path.move(to: CGPoint(x: pts[0].x, y: h))
                        for p in pts {
                            path.addLine(to: p)
                        }
                        path.addLine(to: CGPoint(x: pts[pts.count - 1].x, y: h))
                        path.closeSubpath()
                    }
                    .fill(
                        LinearGradient(
                            colors: [color.opacity(0.28), color.opacity(0.02)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                    Path { path in
                        path.move(to: pts[0])
                        for p in pts.dropFirst() {
                            path.addLine(to: p)
                        }
                    }
                    .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                } else {
                    Path { path in
                        path.move(to: CGPoint(x: 0, y: h - 2))
                        path.addLine(to: CGPoint(x: w, y: h - 2))
                    }
                    .stroke(color.opacity(0.2), lineWidth: 1)
                }
            }
        }
    }

    private func normalizedPoints(width: CGFloat, height: CGFloat) -> [CGPoint] {
        guard samples.count >= 2, width > 0, height > 0 else { return [] }
        let stepX = width / CGFloat(samples.count - 1)
        let padY: CGFloat = 2
        let usableH = max(height - padY * 2, 1)
        return samples.enumerated().map { idx, val in
            let clamped = min(max(val, 0), 100) / 100.0
            return CGPoint(x: CGFloat(idx) * stepX, y: height - padY - CGFloat(clamped) * usableH)
        }
    }
}

private struct PopoverWindowObserver: NSViewRepresentable {
    let onVisibilityChange: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onVisibilityChange: onVisibilityChange)
    }

    func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.coordinator = context.coordinator
        return view
    }

    func updateNSView(_ nsView: ObserverView, context: Context) {
        context.coordinator.onVisibilityChange = onVisibilityChange
        context.coordinator.attach(to: nsView.window)
    }

    static func dismantleNSView(_ nsView: ObserverView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class ObserverView: NSView {
        weak var coordinator: Coordinator?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            coordinator?.attach(to: window)
        }
    }

    final class Coordinator {
        var onVisibilityChange: (Bool) -> Void
        private weak var observedWindow: NSWindow?
        private var windowTokens: [NSObjectProtocol] = []
        private var appToken: NSObjectProtocol?
        private var lastReported: Bool?

        init(onVisibilityChange: @escaping (Bool) -> Void) {
            self.onVisibilityChange = onVisibilityChange
        }

        deinit {
            detach()
        }

        func attach(to window: NSWindow?) {
            if observedWindow === window {
                sync()
                return
            }
            detach()
            guard let window else {
                report(false)
                return
            }
            observedWindow = window
            let nc = NotificationCenter.default

            windowTokens.append(nc.addObserver(
                forName: NSWindow.didBecomeKeyNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                self?.sync()
            })

            windowTokens.append(nc.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                self?.sync()
            })

            windowTokens.append(nc.addObserver(
                forName: NSWindow.didResignKeyNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                DispatchQueue.main.async {
                    self?.sync()
                }
            })

            windowTokens.append(nc.addObserver(
                forName: NSWindow.willCloseNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                self?.report(false)
            })

            appToken = nc.addObserver(
                forName: NSApplication.didResignActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                DispatchQueue.main.async {
                    self?.sync()
                }
            }

            sync()
        }

        func detach() {
            let nc = NotificationCenter.default
            for token in windowTokens {
                nc.removeObserver(token)
            }
            windowTokens.removeAll()
            if let appToken {
                nc.removeObserver(appToken)
                self.appToken = nil
            }
            observedWindow = nil
        }

        private func sync() {
            guard let window = observedWindow else {
                report(false)
                return
            }
            let visible = window.isVisible && window.occlusionState.contains(.visible)
            report(visible)
        }

        private func report(_ visible: Bool) {
            guard lastReported != visible else { return }
            lastReported = visible
            onVisibilityChange(visible)
        }
    }
}
