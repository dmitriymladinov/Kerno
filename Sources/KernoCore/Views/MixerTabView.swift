import CoreAudio
import SwiftUI

public struct MixerTabView: View {
    @ObservedObject private var audio = AudioEngine.shared

    public init() {}

    private var visibleOutputs: [AudioDeviceItem] {
        var shown = Array(audio.outputDevices.prefix(5))
        // With many devices the one in use must stay visible, or nothing looks selected.
        if let current = audio.currentOutputDevice, !shown.contains(where: { $0.id == current.id }), !shown.isEmpty {
            shown[shown.count - 1] = current
        }
        return shown
    }

    private var outputSelectionBinding: Binding<AudioDeviceID> {
        Binding(
            get: { audio.currentOutputID },
            set: { audio.selectOutputDevice($0) }
        )
    }

    private var hasModifiedAppVolume: Bool {
        audio.apps.contains { app in
            let pct = AudioGainMath.displayPercent(for: app.isMuted ? 0 : app.volume)
            return app.isMuted || pct != 100
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Top Joulelet-style capsule pill switcher for audio output devices
            outputDevicePillRow
                .padding(.horizontal, JouleStyle.contentInset)
                .padding(.bottom, 8)

            // Isolated master output section (slider + preset bar) so dragging never re-renders the app list
            MasterOutputSectionView(audio: audio)

            JouleDivider()
                .padding(.bottom, 7)

            // Isolated microphone section
            MasterInputSectionView(audio: audio)

            JouleDivider()
                .padding(.bottom, 7)

            // Per-app volume section (clean header without app count digit)
            HStack {
                Text(AppStrings.t("Громкость приложений", "App Volumes"))
                    .font(JouleStyle.sectionFont)
                    .foregroundStyle(.secondary)
                Spacer()
                if hasModifiedAppVolume {
                    Button(AppStrings.t("Сбросить все", "Reset all")) {
                        audio.resetAllAppVolumes()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color(nsColor: .controlAccentColor))
                }
            }
            .padding(.horizontal, JouleStyle.contentInset)
            .padding(.bottom, 5)

            if let err = audio.tapErrorMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                    Text(err)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                .padding(.horizontal, JouleStyle.contentInset)
                .padding(.bottom, 5)
            }

            if audio.apps.isEmpty {
                VStack(spacing: 4) {
                    Spacer(minLength: 0)
                    Image(systemName: "waveform")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(.tertiary)
                    Text(AppStrings.t("Нет активных источников звука", "No active audio apps"))
                        .font(JouleStyle.metaFont)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                NativeScrollView(topFade: 18, bottomFade: 22) {
                    VStack(spacing: 5) {
                        ForEach(audio.apps) { app in
                            MixerAppRow(app: app)
                        }
                    }
                    .padding(.vertical, 3)
                }
            }
        }
    }

    @ViewBuilder
    private var outputDevicePillRow: some View {
        let outputs = visibleOutputs
        if outputs.isEmpty {
            HStack {
                Spacer()
                Text(AppStrings.t("Нет аудиоустройств", "No audio outputs"))
                    .font(JouleStyle.metaFont)
                    .foregroundStyle(.tertiary)
                Spacer()
            }
            .frame(height: 30)
        } else {
            let items = outputs.map { dev in
                CapsuleSegmentItem(
                    id: dev.id,
                    symbol: dev.symbolName,
                    label: dev.name,
                    badge: outputs.count == 1 ? dev.shortLabel : nil
                )
            }
            HStack {
                Spacer(minLength: 0)
                JouleCapsuleBar(
                    items: items,
                    selection: outputSelectionBinding,
                    fillWidth: outputs.count >= 4,
                    slotWidth: outputs.count == 1 ? 132 : 52,
                    pillHeight: 24,
                    iconSize: 12.5
                )
                Spacer(minLength: 0)
            }
            .frame(height: 30)
        }
    }
}

private struct MasterOutputSectionView: View {
    @ObservedObject var audio: AudioEngine
    @State private var isDragging = false
    @State private var liveDragVolume: Double?

    private var displayedVolume: Double {
        liveDragVolume ?? (audio.outputMuted ? 0.0 : audio.outputVolume)
    }

    private var sliderBinding: Binding<Double> {
        Binding(
            get: { displayedVolume },
            set: { next in
                if isDragging {
                    liveDragVolume = next
                    audio.applyLiveMasterOutputVolume(next)
                } else {
                    audio.setMasterOutputVolume(next)
                }
            }
        )
    }

    var body: some View {
        let isMutedVisual = liveDragVolume == nil && audio.outputMuted
        let effectivePctVolume = liveDragVolume ?? audio.animatingTargetOutputVolume ?? (audio.outputMuted ? 0.0 : audio.outputVolume)
        let displayedPct = AudioGainMath.displayPercent(for: displayedVolume)

        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(audio.currentOutputDevice?.name ?? AppStrings.t("Выход звука", "Audio Output"))
                    .font(JouleStyle.titleFont)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Text(isMutedVisual ? AppStrings.t("Без звука", "Muted") : "\(displayedPct)%")
                    .font(JouleStyle.headerValueFont)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, JouleStyle.contentInset)
            .padding(.bottom, 6)

            HStack(spacing: 10) {
                AccentCircleButton(
                    symbol: isMutedVisual || displayedVolume <= 0.001 ? "speaker.slash.fill" : "speaker.wave.2.fill",
                    isActive: !isMutedVisual && displayedVolume > 0.001,
                    size: 28,
                    iconSize: 12,
                    tooltip: isMutedVisual
                        ? AppStrings.t("Включить звук", "Unmute")
                        : AppStrings.t("Выключить звук", "Mute")
                ) {
                    liveDragVolume = nil
                    isDragging = false
                    audio.setDraggingMasterOutput(false)
                    audio.toggleMasterOutputMute()
                }

                if audio.outputSupportsVolume {
                    ControlCenterSlider(
                        value: sliderBinding,
                        range: 0...1,
                        controlSize: .regular,
                        onEditingChanged: { editing in
                            isDragging = editing
                            audio.setDraggingMasterOutput(editing)
                            if !editing {
                                if let finalVal = liveDragVolume {
                                    audio.setMasterOutputVolume(finalVal)
                                }
                                liveDragVolume = nil
                            }
                        }
                    )
                } else {
                    Text(AppStrings.t("Громкость управляется устройством", "Volume controlled by device"))
                        .font(JouleStyle.metaFont)
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, JouleStyle.contentInset)
            .padding(.bottom, 7)

            if audio.outputSupportsVolume {
                VolumePresetCapsuleBar(
                    presets: [25, 50, 75, 100],
                    currentPercent: AudioGainMath.displayPercent(for: effectivePctVolume)
                ) { pct in
                    liveDragVolume = nil
                    isDragging = false
                    audio.setDraggingMasterOutput(false)
                    audio.animateMasterOutputVolume(to: Double(pct) / 100.0)
                }
                .padding(.horizontal, JouleStyle.contentInset)
                .padding(.bottom, 8)
            }
        }
        .onDisappear {
            if isDragging {
                if let finalVal = liveDragVolume {
                    audio.setMasterOutputVolume(finalVal)
                }
                isDragging = false
                liveDragVolume = nil
                audio.setDraggingMasterOutput(false)
            }
        }
    }
}

private struct MasterInputSectionView: View {
    @ObservedObject var audio: AudioEngine
    @State private var isDragging = false
    @State private var liveDragVolume: Double?

    private var displayedVolume: Double {
        liveDragVolume ?? (audio.inputMuted ? 0.0 : audio.inputVolume)
    }

    private var sliderBinding: Binding<Double> {
        Binding(
            get: { displayedVolume },
            set: { next in
                if isDragging {
                    liveDragVolume = next
                    audio.applyLiveMasterInputVolume(next)
                } else {
                    audio.setMasterInputVolume(next)
                }
            }
        )
    }

    var body: some View {
        let isMutedVisual = liveDragVolume == nil && audio.inputMuted
        let displayedPct = isMutedVisual ? 0 : AudioGainMath.displayPercent(for: displayedVolume)

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(AppStrings.t("Микрофон", "Microphone"))
                    .font(JouleStyle.sectionFont)
                    .foregroundStyle(.secondary)
                if audio.inputDevices.count > 1 {
                    Menu {
                        ForEach(audio.inputDevices) { dev in
                            Button {
                                audio.selectInputDevice(dev.id)
                            } label: {
                                if dev.id == audio.currentInputID {
                                    Label(dev.name, systemImage: "checkmark")
                                } else {
                                    Text(dev.name)
                                }
                            }
                        }
                    } label: {
                        Text(audio.currentInputDevice?.shortLabel ?? "")
                            .font(JouleStyle.metaFont)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
                Spacer(minLength: 4)
                Text("\(displayedPct)%")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, JouleStyle.contentInset)
            .padding(.bottom, 5)

            HStack(spacing: 10) {
                AccentCircleButton(
                    symbol: isMutedVisual || displayedVolume <= 0.001 ? "mic.slash.fill" : "mic.fill",
                    isActive: !isMutedVisual && displayedVolume > 0.001,
                    size: 28,
                    iconSize: 12,
                    tooltip: isMutedVisual
                        ? AppStrings.t("Включить микрофон", "Unmute Microphone")
                        : AppStrings.t("Выключить микрофон", "Mute Microphone")
                ) {
                    liveDragVolume = nil
                    isDragging = false
                    audio.setDraggingMasterInput(false)
                    audio.toggleMasterInputMute()
                }

                if audio.inputSupportsVolume {
                    ControlCenterSlider(
                        value: sliderBinding,
                        range: 0...1,
                        controlSize: .small,
                        onEditingChanged: { editing in
                            isDragging = editing
                            audio.setDraggingMasterInput(editing)
                            if !editing {
                                if let finalVal = liveDragVolume {
                                    audio.setMasterInputVolume(finalVal)
                                }
                                liveDragVolume = nil
                            }
                        }
                    )
                } else {
                    Text(audio.currentInputDevice?.name ?? "—")
                        .font(JouleStyle.metaFont)
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, JouleStyle.contentInset)
            .padding(.bottom, 8)
        }
        .onDisappear {
            if isDragging {
                if let finalVal = liveDragVolume {
                    audio.setMasterInputVolume(finalVal)
                }
                isDragging = false
                liveDragVolume = nil
                audio.setDraggingMasterInput(false)
            }
        }
    }
}

private struct MixerAppRow: View {
    let app: AudioAppItem
    @State private var isDragging = false
    @State private var liveDragVolume: Double?

    private var displayedVolume: Double {
        liveDragVolume ?? (app.isMuted ? 0.0 : app.volume)
    }

    private var sliderBinding: Binding<Double> {
        Binding(
            get: { displayedVolume },
            set: { next in
                if isDragging {
                    liveDragVolume = next
                    AudioEngine.shared.applyLiveAppVolume(next, for: app.id)
                } else {
                    AudioEngine.shared.setAppVolume(next, for: app.id)
                }
            }
        )
    }

    var body: some View {
        let isMutedVisual = (liveDragVolume == nil && app.isMuted) || displayedVolume <= 0.001
        let pct = AudioGainMath.displayPercent(for: isMutedVisual ? 0 : displayedVolume)
        let isModified = isMutedVisual || pct != 100

        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                if let icon = app.icon {
                    Image(nsImage: icon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 16, height: 16)
                } else {
                    Image(systemName: "app.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .frame(width: 16, height: 16)
                }

                Text(app.name)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)

                if app.isPlaying {
                    Circle()
                        .fill(Color(nsColor: .controlAccentColor))
                        .frame(width: 5.5, height: 5.5)
                }

                Spacer(minLength: 4)

                Text("\(pct)%")
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 7) {
                AccentCircleButton(
                    symbol: isMutedVisual ? "speaker.slash.fill" : "speaker.wave.2.fill",
                    isActive: !isMutedVisual,
                    size: 25,
                    iconSize: 10.5,
                    tooltip: isMutedVisual
                        ? AppStrings.t("Включить звук", "Unmute")
                        : AppStrings.t("Выключить звук", "Mute")
                ) {
                    liveDragVolume = nil
                    isDragging = false
                    AudioEngine.shared.setDraggingApp(app.id, dragging: false)
                    AudioEngine.shared.toggleAppMute(for: app.id)
                }

                ControlCenterSlider(
                    value: sliderBinding,
                    range: 0...AudioGainMath.maxVolume,
                    controlSize: .small,
                    onEditingChanged: { editing in
                        isDragging = editing
                        AudioEngine.shared.setDraggingApp(app.id, dragging: editing)
                        if !editing {
                            if let finalVal = liveDragVolume {
                                AudioEngine.shared.setAppVolume(finalVal, for: app.id)
                            }
                            liveDragVolume = nil
                        }
                    }
                )

                AccentCircleButton(
                    symbol: "arrow.counterclockwise",
                    isActive: isModified,
                    size: 25,
                    iconSize: 10.5,
                    tooltip: AppStrings.t("Сбросить на 100%", "Reset to 100%")
                ) {
                    liveDragVolume = nil
                    isDragging = false
                    AudioEngine.shared.setDraggingApp(app.id, dragging: false)
                    AudioEngine.shared.resetAppVolume(for: app.id)
                }
                .opacity(isModified ? 1.0 : 0.45)
                .disabled(!isModified)
            }
        }
        .padding(.horizontal, JouleStyle.contentInset)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.11), lineWidth: 0.6)
        )
        .onDisappear {
            if isDragging {
                if let finalVal = liveDragVolume {
                    AudioEngine.shared.setAppVolume(finalVal, for: app.id)
                }
                isDragging = false
                liveDragVolume = nil
                AudioEngine.shared.setDraggingApp(app.id, dragging: false)
            }
        }
    }
}

// MARK: - Sliding Glass Capsule Volume Preset Switcher

private struct SlidingPresetPillShape: Shape {
    var activeIndex: CGFloat
    let count: Int
    let spacing: CGFloat

    var animatableData: CGFloat {
        get { activeIndex }
        set { activeIndex = newValue }
    }

    func path(in rect: CGRect) -> Path {
        guard count > 0, rect.width > 0, rect.height > 0 else { return Path() }
        let totalSpacing = spacing * CGFloat(max(0, count - 1))
        let slotWidth = max(0, (rect.width - totalSpacing) / CGFloat(count))
        let clamped = min(max(activeIndex, 0), CGFloat(max(0, count - 1)))
        let x = clamped * (slotWidth + spacing)
        return Capsule(style: .continuous).path(in: CGRect(x: x, y: 0, width: slotWidth, height: rect.height))
    }
}

private struct VolumePresetCapsuleBar: View {
    let presets: [Int]
    let currentPercent: Int
    let onSelect: (Int) -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var animatedIndex: CGFloat = 0
    @State private var initialized = false
    @State private var hoveredPreset: Int?

    /// Step-bucket mapping:
    /// 0% -> nil (fade out ONLY at 0%)
    /// 1...49% -> 25% (index 0)
    /// 50...74% -> 50% (index 1)
    /// 75...99% -> 75% (index 2)
    /// 100% -> 100% (index 3)
    private var matchedIndex: Int? {
        guard currentPercent > 0 else { return nil }
        if currentPercent >= 100 { return min(3, presets.count - 1) }
        if currentPercent >= 75 { return min(2, presets.count - 1) }
        if currentPercent >= 50 { return min(1, presets.count - 1) }
        return 0
    }

    var body: some View {
        let spacing: CGFloat = 2
        let slotWidth: CGFloat = 65
        let pillHeight: CGFloat = 22
        let compactWidth = CGFloat(max(1, presets.count)) * slotWidth + CGFloat(max(0, presets.count - 1)) * spacing
        let activeFill = (scheme == .dark ? Color.white : Color.black).opacity(scheme == .dark ? 0.18 : 0.11)
        let isVisible = matchedIndex != nil

        HStack {
            Spacer(minLength: 0)
            ZStack {
                SlidingPresetPillShape(
                    activeIndex: animatedIndex,
                    count: max(1, presets.count),
                    spacing: spacing
                )
                .fill(activeFill)
                .frame(height: pillHeight)
                .opacity(isVisible ? 1.0 : 0.0)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: isVisible)
                .allowsHitTesting(false)

                HStack(spacing: spacing) {
                    ForEach(presets.indices, id: \.self) { idx in
                        let pct = presets[idx]
                        let isSelected = matchedIndex == idx
                        let isHovered = hoveredPreset == pct
                        Button {
                            onSelect(pct)
                        } label: {
                            Text("\(pct)%")
                                .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium).monospacedDigit())
                                .foregroundStyle(.primary.opacity(isSelected ? 1.0 : (isHovered ? 0.92 : 0.62)))
                                .shadow(color: Color.accentColor.opacity(isSelected ? 0.22 : 0), radius: 2)
                                .frame(width: slotWidth, height: pillHeight)
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: isSelected)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovered)
                        .onHover { inside in
                            if inside {
                                hoveredPreset = pct
                            } else if hoveredPreset == pct {
                                hoveredPreset = nil
                            }
                        }
                    }
                }
            }
            .frame(width: compactWidth)
            .padding(3)
            .background(Color.primary.opacity(0.08), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5))
            .geometryGroup()
            Spacer(minLength: 0)
        }
        .onAppear {
            if let idx = matchedIndex {
                animatedIndex = CGFloat(idx)
            }
            initialized = true
        }
        .onChange(of: matchedIndex) { _, newIndex in
            guard let idx = newIndex else { return }
            if !initialized || reduceMotion {
                animatedIndex = CGFloat(idx)
            } else {
                withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                    animatedIndex = CGFloat(idx)
                }
            }
        }
    }
}
