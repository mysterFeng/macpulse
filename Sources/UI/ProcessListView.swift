import SwiftUI

struct ProcessListView: View {
    @ObservedObject var store: PulseStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Top 8 耗能进程")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Picker("", selection: $store.sortMode) {
                    ForEach(ProcessSortMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 116)
                .controlSize(.small)
            }

            if store.topProcesses.isEmpty {
                Text("正在采样进程列表…")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 14)
            } else {
                VStack(spacing: 2) {
                    ForEach(store.topProcesses) { proc in
                        processRow(proc)
                    }
                }
            }
        }
    }

    private func processRow(_ proc: ProcessRecord) -> some View {
        let isConfirming = store.confirmingKillPID == proc.pid
        return HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(proc.displayName)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(proc.isProtected ? .secondary : .primary)
                        .lineLimit(1)
                    if proc.isProtected {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 8.5))
                            .foregroundStyle(.tertiary)
                    }
                }
                Text("PID \(String(proc.pid)) · \(PulseFormat.duration(proc.elapsedSec))")
                    .font(.system(size: 9.5).monospacedDigit())
                    .foregroundStyle(.tertiary)
            }

            Spacer(minLength: 4)

            Text(String(format: "%.1f%%", proc.cpuPct))
                .font(.system(size: 11, weight: store.sortMode == .cpu ? .semibold : .regular).monospacedDigit())
                .foregroundStyle(proc.cpuPct >= 50 ? Color.red : (proc.cpuPct >= 25 ? Color.orange : Color.primary))
                .frame(width: 48, alignment: .trailing)

            Text(proc.rssBytes > 0 ? PulseFormat.bytes(proc.rssBytes) : "—")
                .font(.system(size: 10.5, weight: store.sortMode == .memory ? .semibold : .regular).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 56, alignment: .trailing)

            if proc.isProtected {
                Text("保护")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)
                    .frame(width: 46, alignment: .center)
            } else {
                Button(action: { store.requestKill(for: proc) }) {
                    Text(isConfirming ? "确认?" : "结束")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(isConfirming ? Color.white : Color.primary)
                        .frame(width: 46, height: 20)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(isConfirming ? Color.red : Color.red.opacity(0.22))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .stroke(isConfirming ? Color.red : Color.red.opacity(0.55), lineWidth: 0.8)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isConfirming ? Color.red.opacity(0.08) : Color.primary.opacity(0.025))
        )
        .help(proc.isProtected ? "受保护进程（不可终止）：\(proc.protectedReason ?? "")" : proc.args)
    }
}
