import SwiftUI

public struct DiskTabView: View {
    @ObservedObject private var telemetry = TelemetryEngine.shared
    @ObservedObject private var cleaner = SystemCleanerService.shared
    @State private var selectedVolumeID: String = "/"
    @State private var showCleaner: Bool
    @State private var ejectingID: String?
    @State private var ejectFailedID: String?

    public init(initialShowCleaner: Bool = false) {
        self._showCleaner = State(initialValue: initialShowCleaner)
    }

    private var activeVolume: VolumeInfo? {
        telemetry.snapshot.volumes.first(where: { $0.id == selectedVolumeID }) ?? telemetry.snapshot.volumes.first
    }

    public var body: some View {
        ZStack(alignment: .top) {
            if showCleaner {
                diskCleanerView
                    .transition(
                        .asymmetric(
                            insertion: .opacity
                                .combined(with: .move(edge: .trailing))
                                .combined(with: .scale(scale: 0.985)),
                            removal: .opacity
                                .combined(with: .move(edge: .trailing))
                        )
                    )
            } else {
                diskOverviewView
                    .transition(
                        .asymmetric(
                            insertion: .opacity
                                .combined(with: .move(edge: .leading))
                                .combined(with: .scale(scale: 0.985)),
                            removal: .opacity
                                .combined(with: .move(edge: .leading))
                        )
                    )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipped()
        .animation(.spring(response: 0.30, dampingFraction: 0.88), value: showCleaner)
        .onAppear {
            if let first = telemetry.snapshot.volumes.first,
               !telemetry.snapshot.volumes.contains(where: { $0.id == selectedVolumeID }) {
                selectedVolumeID = first.id
            }
            if showCleaner && cleaner.phase == .idle {
                cleaner.scan()
            }
        }
        .onChange(of: cleaner.phase) { _, phase in
            if case .finished = phase {
                TelemetryEngine.shared.sampleNow(includeProcesses: false)
            }
            // The panel was closed and old results were dropped: start from the overview next time.
            if phase == .idle && showCleaner { showCleaner = false }
        }
    }

    // MARK: - Main Disk Overview + Full-Area Bottom Cleanup Button

    private var diskOverviewView: some View {
        let snap = telemetry.snapshot
        let hasExtraVolumes = snap.volumes.count > 1

        return VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack(alignment: .firstTextBaseline) {
                Text(activeVolume?.name ?? AppStrings.t("Диск", "Storage"))
                    .font(JouleStyle.titleFont)
                    .lineLimit(1)
                Spacer()
                if let vol = activeVolume {
                    Text(String(format: "%.0f%%", vol.usedFraction * 100.0))
                        .font(JouleStyle.headerValueFont)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, JouleStyle.contentInset)
            .padding(.bottom, 2)

            if let vol = activeVolume {
                HStack(spacing: 6) {
                    Text(AppStrings.t("Свободно: \(AppStrings.formatBytes(vol.availableBytes))", "Available: \(AppStrings.formatBytes(vol.availableBytes))"))
                        .font(JouleStyle.subtitleFont)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .layoutPriority(1)
                    if vol.purgeableBytes > 100_000_000 {
                        Text("(\(AppStrings.t("очищаемо", "purgeable")) \(AppStrings.formatBytes(vol.purgeableBytes)))")
                            .font(JouleStyle.metaFont)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, JouleStyle.contentInset)
                .padding(.bottom, 2)

                Text(ejectFailedID == vol.id
                    ? AppStrings.t("Диск занят другой программой, извлечь не удалось", "Another app is using this disk, couldn't eject")
                    : AppStrings.t("Занято \(AppStrings.formatBytes(vol.usedBytes)) из \(AppStrings.formatBytes(vol.totalBytes))",
                                   "Used \(AppStrings.formatBytes(vol.usedBytes)) of \(AppStrings.formatBytes(vol.totalBytes))") + " · \(vol.fileSystem)")
                    .font(JouleStyle.metaFont)
                    .foregroundStyle(ejectFailedID == vol.id ? AnyShapeStyle(Color(nsColor: .systemOrange)) : AnyShapeStyle(.tertiary))
                    .lineLimit(1)
                    .padding(.horizontal, JouleStyle.contentInset)
                    .padding(.bottom, 7)

                storageSegmentedBar(vol)
                    .padding(.trailing, vol.isEjectable ? 32 : 0)
                    .overlay(alignment: .trailing) {
                        if vol.isEjectable {
                            AccentCircleButton(
                                symbol: "eject.fill",
                                isActive: true,
                                size: 24,
                                iconSize: 10,
                                tooltip: AppStrings.t("Извлечь диск", "Eject Volume")
                            ) {
                                eject(vol)
                            }
                        }
                    }
                    .padding(.horizontal, JouleStyle.contentInset)
                    .padding(.bottom, 8)
            } else {
                // Reserve the two volume labels and usage bar while the first sample arrives.
                Text(AppStrings.t("Получаю данные…", "Reading storage…"))
                    .font(JouleStyle.subtitleFont)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, JouleStyle.contentInset)
                    .frame(height: 55, alignment: .top)
            }

            if hasExtraVolumes {
                let items = Array(snap.volumes.prefix(4)).map { vol in
                    CapsuleSegmentItem(
                        id: vol.id,
                        symbol: vol.isRoot ? "internaldrive" : "externaldrive",
                        label: vol.name
                    )
                }
                HStack {
                    Spacer(minLength: 0)
                    JouleCapsuleBar(items: items, selection: $selectedVolumeID, fillWidth: false, slotWidth: 52)
                    Spacer(minLength: 0)
                }
                .padding(.bottom, 7)
            }

            JouleDivider()
                .padding(.bottom, 7)

            // Live Disk Throughput
            Text(AppStrings.t("Активность диска", "Disk Activity"))
                .font(JouleStyle.sectionFont)
                .foregroundStyle(.secondary)
                .padding(.horizontal, JouleStyle.contentInset)
                .padding(.bottom, 5)

            HStack(spacing: 10) {
                throughputMetric(
                    label: AppStrings.t("Чтение", "Read"),
                    symbol: "arrow.down.circle.fill",
                    value: AppStrings.formatRate(snap.diskReadBytesPerSec),
                    tint: Color(nsColor: .systemBlue)
                )
                throughputMetric(
                    label: AppStrings.t("Запись", "Write"),
                    symbol: "arrow.up.circle.fill",
                    value: AppStrings.formatRate(snap.diskWriteBytesPerSec),
                    tint: Color(nsColor: .systemGreen)
                )
            }
            .padding(.horizontal, JouleStyle.contentInset)
            .padding(.bottom, 8)

            JouleDivider()
                .padding(.bottom, 7)

            // Always-populated Drive Hardware, Session I/O & SMART Health
            HStack {
                Text(AppStrings.t("Сведения о накопителе", "Drive Details"))
                    .font(JouleStyle.sectionFont)
                    .foregroundStyle(.secondary)
                Spacer()
                let healthy = snap.diskSMART?.isHealthy ?? ((snap.diskHardware?.ioErrors ?? 0) == 0)
                Text(healthy ? AppStrings.t("Исправен", "Healthy") : AppStrings.t("Внимание", "Warning"))
                    .font(.system(size: 10.0, weight: .semibold))
                    .foregroundStyle(healthy ? Color(nsColor: .systemGreen) : Color(nsColor: .systemOrange))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background((healthy ? Color(nsColor: .systemGreen) : Color(nsColor: .systemOrange)).opacity(0.16), in: Capsule())
                    .opacity(snap.diskHardware == nil && snap.diskSMART == nil ? 0 : 1)
            }
            .padding(.horizontal, JouleStyle.contentInset)
            .padding(.bottom, 5)

            let detailsContent = VStack(spacing: 3) {
                if let hw = snap.diskHardware {
                    infoRow(AppStrings.t("Накопитель", "Drive"), hw.modelName)
                    infoRow(
                        AppStrings.t("Тип и прошивка", "Type & Firmware"),
                        "\(hw.mediumType) · \(hw.firmwareRevision)"
                    )
                    infoRow(
                        AppStrings.t("Шифрование", "Encryption"),
                        hw.isEncrypted
                            ? AppStrings.t("Аппаратное (APFS)", "Hardware (APFS)")
                            : AppStrings.t("Отключено", "Off")
                    )
                }

                if let smart = snap.diskSMART {
                    infoRow(
                        AppStrings.t("Состояние SSD", "SSD Health"),
                        "\(smart.healthPercent)% · \(AppStrings.t("резерв", "spare")) \(smart.availableSparePercent)%"
                    )
                    if let temp = smart.temperatureC {
                        infoRow(AppStrings.t("Температура SSD", "SSD Temp"), "\(temp)°C")
                    }
                    infoRow(AppStrings.t("Всего записано", "Total Written"), AppStrings.formatBytes(smart.totalWrittenBytes))
                    infoRow(AppStrings.t("Всего прочитано", "Total Read"), AppStrings.formatBytes(smart.totalReadBytes))
                    infoRow(
                        AppStrings.t("Циклы / Наработка", "Cycles / Hours"),
                        "\(smart.powerCycles) · \(smart.powerOnHours) \(AppStrings.t("ч", "h"))"
                    )
                } else if let hw = snap.diskHardware {
                    // Always available directly from IOBlockStorageDriver without extra permissions
                    infoRow(AppStrings.t("Прочитано за сеанс", "Session Read"), AppStrings.formatBytes(hw.sessionReadBytes))
                    infoRow(AppStrings.t("Записано за сеанс", "Session Written"), AppStrings.formatBytes(hw.sessionWriteBytes))
                    infoRow(
                        AppStrings.t("Операции диска", "Disk Operations"),
                        "\(formatCompactCount(hw.readOperations)) ↓ · \(formatCompactCount(hw.writeOperations)) ↑"
                    )
                    infoRow(AppStrings.t("Ошибки чтения/записи", "I/O Errors"), "\(hw.ioErrors)")
                }
            }
            .padding(.horizontal, JouleStyle.contentInset)

            // Let details scroll on a short page (external volumes or additional SMART rows).
            // The cleanup action stays in the same place even before telemetry is ready.
            ViewThatFits(in: .vertical) {
                detailsContent.fixedSize(horizontal: false, vertical: true)
                NativeScrollView(topFade: 10, bottomFade: 14) { detailsContent }
            }
            .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)

            DiskCleanupActionCard(
                subtitle: cleanupButtonSubtitle,
                isScanning: cleaner.phase == .scanning || cleaner.phase == .cleaning
            ) {
                withAnimation(.spring(response: 0.30, dampingFraction: 0.88)) {
                    showCleaner = true
                }
                if cleaner.phase == .idle {
                    cleaner.scan()
                }
            }
            .frame(height: 42)
            .padding(.horizontal, JouleStyle.contentInset)
            .padding(.top, 9)
            .padding(.bottom, 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var cleanupButtonSubtitle: String {
        switch cleaner.phase {
        case .scanning:
            return AppStrings.t("Сканирование…", "Scanning…")
        case .cleaning:
            return AppStrings.t("Очистка…", "Cleaning…")
        case .ready where cleaner.selectedBytes > 0:
            return AppStrings.t(
                "Можно освободить \(AppStrings.formatBytes(cleaner.selectedBytes))",
                "\(AppStrings.formatBytes(cleaner.selectedBytes)) ready to clean"
            )
        case .finished(let freed, _) where freed > 0:
            return AppStrings.t(
                "Освобождено \(AppStrings.formatBytes(freed))",
                "Freed \(AppStrings.formatBytes(freed))"
            )
        default:
            return AppStrings.t("Кэш, логи и корзина", "Caches, logs & Trash")
        }
    }

    // MARK: - Inline Disk Cleaner Workspace (Mixer-Matched Cards & Soft Scroll Fade)

    private var diskCleanerView: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                AccentCircleButton(
                    symbol: "chevron.left",
                    isActive: false,
                    size: 26,
                    iconSize: 11,
                    tooltip: AppStrings.t("Назад к диску", "Back to Storage")
                ) {
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.88)) {
                        showCleaner = false
                    }
                }

                Text(AppStrings.t("Очистка диска", "Disk Cleanup"))
                    .font(JouleStyle.titleFont)

                Spacer(minLength: 4)

                if cleaner.phase != .scanning && cleaner.phase != .cleaning {
                    AccentCircleButton(
                        symbol: "arrow.clockwise",
                        isActive: false,
                        size: 26,
                        iconSize: 11,
                        tooltip: AppStrings.t("Сканировать снова", "Rescan")
                    ) {
                        cleaner.scan()
                    }
                }
            }
            .padding(.horizontal, JouleStyle.contentInset)
            .padding(.bottom, 8)

            JouleDivider()
                .padding(.bottom, 7)

            switch cleaner.phase {
            case .idle, .scanning:
                VStack(spacing: 10) {
                    Spacer(minLength: 0)
                    ProgressView()
                    Text(AppStrings.t("Сканирую кэш и временные файлы…", "Scanning caches and temporary files…"))
                        .font(JouleStyle.subtitleFont)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            case .cleaning:
                VStack(spacing: 10) {
                    Spacer(minLength: 0)
                    ProgressView()
                    Text(AppStrings.t("Очищаю выбранные категории…", "Cleaning selected categories…"))
                        .font(JouleStyle.subtitleFont)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            case .finished(let freedBytes, let count):
                VStack(spacing: 10) {
                    Spacer(minLength: 0)
                    ZStack {
                        Circle()
                            .fill(Color(nsColor: .systemGreen))
                            .frame(width: 42, height: 42)
                        Image(systemName: "checkmark")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(.white)
                    }
                    Text(AppStrings.t("Очистка завершена", "Cleanup Complete"))
                        .font(JouleStyle.titleFont)
                    Text(AppStrings.t(
                        "Освобождено \(AppStrings.formatBytes(freedBytes)) (\(AppStrings.items(count)))",
                        "Freed \(AppStrings.formatBytes(freedBytes)) (\(AppStrings.items(count)))"
                    ))
                    .font(JouleStyle.subtitleFont)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, JouleStyle.contentInset)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            case .ready:
                if cleaner.categories.isEmpty {
                    VStack(spacing: 8) {
                        Spacer(minLength: 0)
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 26))
                            .foregroundStyle(Color(nsColor: .systemGreen))
                        Text(AppStrings.t("Диск уже чистый", "Your disk is already clean"))
                            .font(JouleStyle.subtitleFont)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    NativeScrollView(topFade: 16, bottomFade: 20) {
                        VStack(spacing: 5) {
                            ForEach(cleaner.categories) { cat in
                                DiskCleanupCategoryCard(category: cat) {
                                    cleaner.toggleCategory(cat.id)
                                }
                            }
                        }
                        .padding(.vertical, 3)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    Button {
                        cleaner.cleanSelected()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 12, weight: .semibold))
                            Text(AppStrings.t(
                                "Очистить · \(AppStrings.formatBytes(cleaner.selectedBytes))",
                                "Clean · \(AppStrings.formatBytes(cleaner.selectedBytes))"
                            ))
                            .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .background(Color(nsColor: .controlAccentColor), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(cleaner.selectedBytes == 0)
                    .opacity(cleaner.selectedBytes == 0 ? 0.45 : 1.0)
                    .padding(.horizontal, JouleStyle.contentInset)
                    .padding(.top, 6)
                    .padding(.bottom, 2)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: - Helpers

    private func eject(_ vol: VolumeInfo) {
        guard ejectingID == nil else { return }
        ejectingID = vol.id
        ejectFailedID = nil
        telemetry.ejectVolume(vol) { ejected in
            ejectingID = nil
            guard !ejected else { return }
            ejectFailedID = vol.id
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                if ejectFailedID == vol.id { ejectFailedID = nil }
            }
        }
    }

    private func storageSegmentedBar(_ vol: VolumeInfo) -> some View {
        let total = max(1.0, Double(vol.totalBytes))
        let usedFrac = min(1.0, max(0.0, Double(vol.usedBytes) / total))
        let purgeFrac = min(1.0 - usedFrac, max(0.0, Double(vol.purgeableBytes) / total))
        let mainTint = usedFrac > 0.88 ? Color(nsColor: .systemRed) : Color(nsColor: .controlAccentColor)
        return JouleSegmentedBar(
            segments: [
                JouleBarSegment(fraction: usedFrac, tint: mainTint),
                JouleBarSegment(fraction: purgeFrac, tint: Color.primary.opacity(0.28))
            ],
            height: 6
        )
        .frame(height: 6)
    }

    private func throughputMetric(label: String, symbol: String, value: String, tint: Color) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.055))
        )
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 6)
            Text(value)
                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.vertical, 1)
    }

    private func formatCompactCount(_ count: UInt64) -> String {
        if count >= 1_000_000 {
            return String(format: "%.1fM", Double(count) / 1_000_000.0)
        } else if count >= 1_000 {
            return String(format: "%.1fK", Double(count) / 1_000.0)
        }
        return "\(count)"
    }
}

// MARK: - Full-Space Bottom Cleanup Button Card

private struct DiskCleanupActionCard: View {
    let subtitle: String
    let isScanning: Bool
    let action: () -> Void

    @State private var hovered = false
    @State private var pressed = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(Color(nsColor: .controlAccentColor).opacity(pressed ? 0.95 : 0.88))
                        .frame(width: 28, height: 28)
                    if isScanning {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: "sparkles")
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(AppStrings.t("Очистка диска", "Disk Cleanup"))
                        .font(.system(size: 13.0, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.system(size: 11.0, weight: .regular))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 40, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(cardFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(cardBorder, lineWidth: pressed ? 0.75 : 0.6)
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(PressTrackingPlainButtonStyle(isPressed: $pressed))
        .onHover { hovered = $0 }
    }

    private var cardFill: Color {
        if pressed {
            return Color(nsColor: .controlAccentColor).opacity(0.22)
        }
        return Color.primary.opacity(hovered ? 0.11 : 0.065)
    }

    private var cardBorder: Color {
        if pressed {
            return Color(nsColor: .controlAccentColor).opacity(0.36)
        }
        return Color.primary.opacity(hovered ? 0.19 : 0.11)
    }
}

// MARK: - Mixer-Matched Cleanup Category Card

private struct DiskCleanupCategoryCard: View {
    let category: CleanupCategory
    let onToggle: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 9) {
                Image(systemName: category.isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(category.isSelected ? Color(nsColor: .controlAccentColor) : .secondary)

                VStack(alignment: .leading, spacing: 1) {
                    Text(category.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(category.subtitle)
                        .font(.system(size: 11.0))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 6)

                Text(AppStrings.formatBytes(category.totalBytes))
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, JouleStyle.contentInset + 2)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(hovered ? 0.095 : 0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(hovered ? 0.18 : 0.11), lineWidth: 0.6)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if ScrollActivityCoordinator.shared.isScrolling {
                if hovered { hovered = false }
                return
            }
            hovered = inside
        }
    }
}
