import SwiftUI

struct AnomalyCardView: View {
    @ObservedObject var store: PulseStore
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let outcome = store.lastCleanOutcome {
                outcomeBanner(outcome)
            }

            if store.anomalies.isEmpty {
                healthyRow
            } else {
                alertCard
            }
        }
    }

    private var healthyRow: some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark.shield.fill")
                .font(.system(size: 12))
                .foregroundStyle(.green)
            Text("未检测到孤儿或失控异常进程")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
            Spacer()
            Text("4 条规则监控中")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var alertCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .font(.system(size: 13))
                VStack(alignment: .leading, spacing: 1) {
                    Text("发现 \(store.anomalyCount) 个可安全清理异常进程")
                        .font(.system(size: 12, weight: .semibold))
                    Text("合计 CPU \(String(format: "%.1f%%", store.totalAnomalyCPU)) · 内存 \(PulseFormat.bytes(store.totalAnomalyRSSBytes))")
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(action: { store.cleanAllAnomalies() }) {
                    if store.isCleaning {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("一键清理")
                            .font(.system(size: 11, weight: .semibold))
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.small)
                .disabled(store.isCleaning)
            }

            Button(action: { withAnimation(.easeInOut(duration: 0.16)) { expanded.toggle() } }) {
                HStack(spacing: 4) {
                    Text(expanded ? "收起分组明细" : "查看分组明细（\(store.anomalies.count) 类）")
                        .font(.system(size: 10.5))
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9))
                }
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)

            if expanded {
                VStack(spacing: 6) {
                    ForEach(store.anomalies) { group in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("\(group.kind.title)（\(group.count)）")
                                    .font(.system(size: 11, weight: .medium))
                                Text("CPU \(String(format: "%.1f%%", group.totalCPUPct)) · \(String(format: "%.0f MB", group.totalRSSMB)) · \(group.kind.subtitle)")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button("清理") {
                                store.cleanGroup(group)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .disabled(store.isCleaning)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                }
            }
        }
        .padding(10)
        .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.red.opacity(0.28), lineWidth: 1)
        )
    }

    private func outcomeBanner(_ outcome: CleanOutcome) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: outcome.permissionDenied.isEmpty ? "checkmark.circle.fill" : "lock.shield")
                    .font(.system(size: 11.5))
                    .foregroundStyle(outcome.permissionDenied.isEmpty ? Color.green : Color.orange)
                Text(outcome.summaryText)
                    .font(.system(size: 11, weight: .medium))
                Spacer()
                Button(action: { store.dismissOutcome() }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            if let hint = outcome.sudoHint {
                HStack(spacing: 6) {
                    Text(hint)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button("复制命令") {
                        store.copySudoCommand(hint)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}
