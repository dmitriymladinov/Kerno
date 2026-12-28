import AppKit
import SwiftUI

public struct SystemTabView: View {
    public var onActivateApp: (NSRunningApplication) -> Void

    public init(onActivateApp: @escaping (NSRunningApplication) -> Void) {
        self.onActivateApp = onActivateApp
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SystemHeaderMetricsView()

            JouleDivider()
                .padding(.bottom, 6)

            SystemMetricsBodyView(onActivateApp: onActivateApp)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }
}

private struct SystemHeaderMetricsView: View {
    @ObservedObject private var telemetry = TelemetryEngine.shared
    @State private var titleHovered = false

    var body: some View {
        let snap = telemetry.snapshot
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Button {
                    let url = URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app")
                    let cfg = NSWorkspace.OpenConfiguration()
                    cfg.activates = true
                    NSWorkspace.shared.openApplication(at: url, configuration: cfg, completionHandler: nil)
                } label: {
                    HStack(spacing: 4) {
                        Text(AppStrings.t("Система", "System"))
                            .font(JouleStyle.titleFont)
                            .foregroundStyle(.primary)
                        Image(systemName: "arrow.up.forward")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.tertiary)
                            .opacity(titleHovered ? 0.9 : 0.0)
                    }
                    .opacity(titleHovered ? 0.78 : 1.0)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { titleHovered = $0 }
                .help(AppStrings.t("Открыть Мониторинг системы", "Open Activity Monitor"))

                Spacer()
                if let temp = snap.socTempC {
                    Text(String(format: "%.0f°C", temp))
                        .font(JouleStyle.headerValueFont)
                        .foregroundStyle(.secondary)
                        .help(AppStrings.t("Средняя температура кристалла SoC", "Average SoC die temperature"))
                }
            }
            .padding(.horizontal, JouleStyle.contentInset)
            .padding(.bottom, 2)

            HStack(spacing: 6) {
                Text(snap.cpuModel)
                    .font(JouleStyle.subtitleFont)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text("·")
                    .foregroundStyle(.tertiary)
                Text(AppStrings.t("Работает \(AppStrings.formatUptime(snap.uptimeSeconds))", "Running \(AppStrings.formatUptime(snap.uptimeSeconds))"))
                    .font(JouleStyle.metaFont)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            .padding(.horizontal, JouleStyle.contentInset)
            .padding(.bottom, 7)
        }
    }
}

private struct SystemMetricsBodyView: View {
    @ObservedObject private var telemetry = TelemetryEngine.shared
    let onActivateApp: (NSRunningApplication) -> Void

    var body: some View {
        let snap = telemetry.snapshot

        VStack(alignment: .leading, spacing: 0) {
            // CPU + Top 2 CPU Apps
            VStack(alignment: .leading, spacing: 5) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("CPU")
                            .font(JouleStyle.rowTitleFont)
                        Spacer()
                        Text(String(format: "%.0f%%", snap.cpuTotalPercent))
                            .font(JouleStyle.headerValueFont)
                            .foregroundStyle(.secondary)
                    }
                    JouleProgressBar(fraction: snap.cpuTotalPercent / 100.0, height: 5)
                        .frame(height: 5)
                    if !snap.coreLoads.isEmpty {
                        JouleCoreLoadsStrip(coreLoads: snap.coreLoads)
                            .frame(height: 3.5)
                    }
                }
                .padding(.horizontal, JouleStyle.contentInset)

                topAppRows(snap.topCPUApps, limit: 2, valueFormatter: { proc in
                    proc.cpuPercent >= 10
                        ? String(format: "%.0f%%", proc.cpuPercent)
                        : String(format: "%.1f%%", proc.cpuPercent)
                })
            }

            Spacer(minLength: 4)

            // GPU + Top 2 GPU Apps
            VStack(alignment: .leading, spacing: 5) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("GPU")
                            .font(JouleStyle.rowTitleFont)
                        Spacer()
                        if let gpuMem = snap.gpuMemoryBytes, gpuMem > 0 {
                            Text(AppStrings.formatMemoryBytes(gpuMem))
                                .font(JouleStyle.metaFont.monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                        Text(snap.gpuPercent.map { String(format: "%.0f%%", $0) } ?? "—")
                            .font(JouleStyle.headerValueFont)
                            .foregroundStyle(.secondary)
                    }
                    JouleProgressBar(fraction: (snap.gpuPercent ?? 0) / 100.0, tint: Color(nsColor: .systemBlue), height: 5)
                        .frame(height: 5)
                }
                .padding(.horizontal, JouleStyle.contentInset)

                topAppRows(snap.topGPUApps, limit: 2, valueFormatter: { proc in
                    proc.gpuPercent >= 10
                        ? String(format: "%.0f%%", proc.gpuPercent)
                        : String(format: "%.1f%%", proc.gpuPercent)
                })
            }

            Spacer(minLength: 4)

            JouleDivider()

            Spacer(minLength: 5)

            // Compact Memory Block (2×2 + Swap) + Top 2 Memory Apps
            VStack(alignment: .leading, spacing: 5) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(AppStrings.t("Память", "Memory"))
                            .font(JouleStyle.rowTitleFont)
                        pressureBadge(snap.memoryPressure)
                        Spacer(minLength: 4)
                        Text("\(AppStrings.formatMemoryBytes(snap.memoryUsedBytes)) / \(AppStrings.formatMemoryBytes(snap.memoryTotalBytes))")
                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    memorySegmentedBar(snap)

                    VStack(spacing: 4) {
                        HStack(spacing: 12) {
                            compactMemoryCell(
                                label: AppStrings.t("Приложения", "App"),
                                value: AppStrings.formatMemoryBytes(snap.memoryAppBytes),
                                dotColor: Color(nsColor: .systemGreen)
                            )
                            compactMemoryCell(
                                label: AppStrings.t("Система", "Wired"),
                                value: AppStrings.formatMemoryBytes(snap.memoryWiredBytes),
                                dotColor: Color(nsColor: .systemOrange)
                            )
                        }
                        HStack(spacing: 12) {
                            compactMemoryCell(
                                label: AppStrings.t("Сжато", "Compressed"),
                                value: AppStrings.formatMemoryBytes(snap.memoryCompressedBytes),
                                dotColor: Color(nsColor: .systemBlue)
                            )
                            compactMemoryCell(
                                label: AppStrings.t("Кэш", "Cached"),
                                value: AppStrings.formatMemoryBytes(snap.memoryCachedBytes),
                                dotColor: Color.primary.opacity(0.32)
                            )
                        }
                        compactMemoryCell(
                            label: AppStrings.t("Файл подкачки", "Swap Used"),
                            value: snap.memorySwapTotalBytes > 0
                                ? "\(AppStrings.formatMemoryBytes(snap.memorySwapUsedBytes)) / \(AppStrings.formatMemoryBytes(snap.memorySwapTotalBytes))"
                                : AppStrings.formatMemoryBytes(snap.memorySwapUsedBytes),
                            dotColor: snap.memorySwapUsedBytes > 0 ? Color(nsColor: .systemPurple) : Color.primary.opacity(0.22)
                        )
                    }
                    .padding(.top, 2)
                }
                .padding(.horizontal, JouleStyle.contentInset)

                topAppRows(snap.topMemoryApps, limit: 2, valueFormatter: { proc in
                    AppStrings.formatMemoryBytes(proc.memoryBytes)
                })
            }

            if !snap.bluetoothDevices.isEmpty {
                Spacer(minLength: 3)
                HStack(spacing: 10) {
                    ForEach(Array(snap.bluetoothDevices.prefix(2))) { dev in
                        HStack(spacing: 4) {
                            Image(systemName: dev.symbolName)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.secondary)
                            Text(dev.name)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Text("\(dev.batteryPercent)%")
                                .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(dev.batteryPercent <= 20 ? Color(nsColor: .systemRed) : Color(nsColor: .secondaryLabelColor))
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, JouleStyle.contentInset)
            }
        }
        .padding(.bottom, 2)
    }

    @ViewBuilder
    private func topAppRows(_ list: [TopProcessSample], limit: Int = 2, valueFormatter: @escaping (TopProcessSample) -> String) -> some View {
        let items = Array(list.prefix(limit))
        if !items.isEmpty {
            VStack(spacing: 1) {
                ForEach(items) { proc in
                    JouleHoverRow(cornerRadius: 6, minHeight: 21) {
                        if let app = proc.runningApp, !app.isTerminated {
                            onActivateApp(app)
                        }
                    } content: {
                        HStack(spacing: 6) {
                            if let icon = proc.icon {
                                Image(nsImage: icon)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: 14, height: 14)
                            } else {
                                Image(systemName: proc.name == "WindowServer" ? "macwindow.on.rectangle" : "app.fill")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 14, height: 14)
                            }
                            Text(proc.name)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text(valueFormatter(proc))
                                .font(.system(size: 11.0, weight: .medium).monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }
        }
    }

    private func pressureBadge(_ level: MemoryStrain) -> some View {
        let color: Color = {
            switch level {
            case .normal: return Color(nsColor: .systemGreen)
            case .warning: return Color(nsColor: .systemOrange)
            case .critical: return Color(nsColor: .systemRed)
            }
        }()
        return Text(level.label)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(color.opacity(0.16), in: Capsule())
    }

    private func memorySegmentedBar(_ snap: SystemSnapshot) -> some View {
        let total = max(1.0, Double(snap.memoryTotalBytes))
        let appFrac = min(1.0, max(0.0, Double(snap.memoryAppBytes) / total))
        let wiredFrac = min(1.0 - appFrac, max(0.0, Double(snap.memoryWiredBytes) / total))
        let compFrac = min(1.0 - appFrac - wiredFrac, max(0.0, Double(snap.memoryCompressedBytes) / total))
        let usedFrac = min(1.0, max(0.0, Double(snap.memoryUsedBytes) / total))
        let otherUsedFrac = max(0.0, min(1.0 - appFrac - wiredFrac - compFrac, usedFrac - appFrac - wiredFrac - compFrac))
        let otherBytes = max(0, snap.memoryUsedBytes - snap.memoryAppBytes - snap.memoryWiredBytes - snap.memoryCompressedBytes)
        let swapLabel = snap.memorySwapTotalBytes > 0
            ? "\(AppStrings.formatMemoryBytes(snap.memorySwapUsedBytes)) / \(AppStrings.formatMemoryBytes(snap.memorySwapTotalBytes))"
            : AppStrings.formatMemoryBytes(snap.memorySwapUsedBytes)
        let breakdownTip = AppStrings.t(
            "Приложения: \(AppStrings.formatMemoryBytes(snap.memoryAppBytes)) · Система: \(AppStrings.formatMemoryBytes(snap.memoryWiredBytes)) · Сжато: \(AppStrings.formatMemoryBytes(snap.memoryCompressedBytes)) · Резерв SoC/GPU: \(AppStrings.formatMemoryBytes(otherBytes)) · Своп: \(swapLabel)",
            "App: \(AppStrings.formatMemoryBytes(snap.memoryAppBytes)) · Wired: \(AppStrings.formatMemoryBytes(snap.memoryWiredBytes)) · Compressed: \(AppStrings.formatMemoryBytes(snap.memoryCompressedBytes)) · SoC/GPU Reserve: \(AppStrings.formatMemoryBytes(otherBytes)) · Swap: \(swapLabel)"
        )
        return JouleSegmentedBar(
            segments: [
                JouleBarSegment(fraction: appFrac, tint: Color(nsColor: .systemGreen)),
                JouleBarSegment(fraction: wiredFrac, tint: Color(nsColor: .systemOrange)),
                JouleBarSegment(fraction: compFrac, tint: Color(nsColor: .systemBlue)),
                JouleBarSegment(fraction: otherUsedFrac, tint: Color.primary.opacity(0.26))
            ],
            height: 5.5
        )
        .frame(height: 5.5)
        .help(breakdownTip)
    }

    private func compactMemoryCell(label: String, value: String, dotColor: Color) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(dotColor)
                .frame(width: 5, height: 5)
            Text(label)
                .font(.system(size: 11.0))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 2)
            Text(value)
                .font(.system(size: 11.0, weight: .semibold).monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }
}
