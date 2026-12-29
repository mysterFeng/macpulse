import SwiftUI

struct ThermalDiskBarView: View {
    let thermal: ThermalSnapshot
    let disk: DiskSnapshot

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                tempChip(label: "SoC", value: thermal.cpuPeakTempC ?? thermal.cpuTempC, hotThreshold: 80)
                tempChip(label: "GPU", value: thermal.gpuTempC, hotThreshold: 80)
                tempChip(label: "电池", value: thermal.batteryTempC, hotThreshold: 45)
                Spacer(minLength: 4)
                fanBadge
            }

            if disk.totalBytes > 0 {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Label("磁盘空间", systemImage: "internaldrive")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("剩余 \(String(format: "%.0f", disk.availableGB)) GB / \(String(format: "%.0f", disk.totalGB)) GB")
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(disk.availableGB < 20 ? Color.orange : Color.secondary)
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.primary.opacity(0.08))
                            Capsule()
                                .fill(disk.availableGB < 20 ? Color.orange : Color.accentColor.opacity(0.75))
                                .frame(width: max(4, geo.size.width * disk.usedPct / 100.0))
                        }
                    }
                    .frame(height: 5)
                }
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func tempChip(label: String, value: Double?, hotThreshold: Double) -> some View {
        HStack(spacing: 3) {
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            if let v = value {
                Text("\(Int(v.rounded()))°C")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(v >= hotThreshold ? Color.orange : Color.primary)
            } else {
                Text("--")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
        }
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private var fanBadge: some View {
        if let fan = thermal.primaryFan {
            HStack(spacing: 4) {
                Image(systemName: "fan")
                    .font(.system(size: 10))
                    .foregroundStyle(fan.rpm >= 4500 ? Color.orange : Color.secondary)
                if fan.isStopped {
                    Text("静音停转")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                } else {
                    Text("\(Int(fan.rpm.rounded())) RPM")
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(fan.rpm >= 4500 ? Color.orange : Color.primary)
                }
            }
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.primary.opacity(0.06), in: Capsule())
        } else {
            Text(thermal.thermalLevel.label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(thermal.thermalLevel >= .serious ? Color.red : Color.secondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.primary.opacity(0.06), in: Capsule())
        }
    }
}
