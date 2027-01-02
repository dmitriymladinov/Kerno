import AppKit
import SwiftUI

public struct TranslatorTabView: View {
    @ObservedObject private var translator = TranslatorEngine.shared
    @FocusState private var inputFocused: Bool
    @State private var showHistory: Bool

    public init(initialShowHistory: Bool = false) {
        self._showHistory = State(initialValue: initialShowHistory)
    }

    private var sourceLabel: String {
        if translator.sourceLanguage == .auto,
           let det = translator.detectedLanguageCode,
           let lang = TranslationLanguage.find(code: det) {
            return "\(TranslationLanguage.auto.displayName) · \(lang.shortCode)"
        }
        return translator.sourceLanguage.displayName
    }

    private var targetLabel: String {
        if let effective = TranslationLanguage.find(code: translator.effectiveTargetCode),
           translator.sourceLanguage == .auto,
           effective.code != translator.targetLanguage.code {
            return "\(effective.displayName) ⇄"
        }
        return translator.targetLanguage.displayName
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Smoothly animated upper area: switches between compact Translator boxes and Mixer-styled History
            ZStack(alignment: .top) {
                if showHistory {
                    historyContentView
                        .transition(
                            .asymmetric(
                                insertion: .opacity
                                    .combined(with: .move(edge: .trailing))
                                    .combined(with: .scale(scale: 0.985)),
                                removal: .opacity
                                    .combined(with: .move(edge: .trailing))
                            )
                        )
                    } else if !translator.isOfflineInstalled {
                        offlineSetupCardView
                            .transition(.opacity)
                    } else {
                        editorContentView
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
            .animation(.spring(response: 0.30, dampingFraction: 0.88), value: showHistory)

            // Anchored bottom bar: Selection Translate language pill sized cleanly to its label + icon-only History button above Quit
            JouleDivider()
                .padding(.top, 6)
                .padding(.bottom, 7)

            HStack(alignment: .bottom, spacing: 8) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(AppStrings.t("Перевод выделения · ⌃⌘T", "Selection Translate · ⌃⌘T"))
                        .font(JouleStyle.sectionFont)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)

                    SelectionLanguagePillButton(
                        selected: translator.selectionTargetLanguage
                    ) { lang in
                        translator.selectionTargetLanguage = lang
                    }
                }
                .fixedSize(horizontal: true, vertical: false)

                Spacer(minLength: 0)

                // Icon-only History button aligned flush-right directly above the Quit (⏻) button
                AccentCircleButton(
                    symbol: "clock.arrow.circlepath",
                    isActive: showHistory,
                    size: 28,
                    iconSize: 12.0,
                    tooltip: showHistory
                        ? AppStrings.t("Вернуться к переводчику", "Back to Translator")
                        : AppStrings.t("История переводов", "Translation History")
                ) {
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.88)) {
                        showHistory.toggle()
                    }
                }
            }
            .padding(.horizontal, JouleStyle.contentInset)
            .padding(.bottom, 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            // The model itself is loaded by the coordinator, only while the panel is on screen.
            translator.refreshOfflineStatus()
            if !showHistory && translator.isOfflineInstalled {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    inputFocused = true
                }
            }
        }
        .onChange(of: showHistory) { _, isHistory in
            if isHistory {
                inputFocused = false
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                    inputFocused = true
                }
            }
        }
    }

    // MARK: - One-Click Local Offline Translator Setup Card (Clean Mac First Launch)

    private var offlineSetupCardView: some View {
        let languageCount = TranslationLanguage.targets.count
        return VStack(spacing: 12) {
            Spacer(minLength: 0)

            ZStack {
                Circle()
                    .fill(Color(nsColor: .controlAccentColor).opacity(0.16))
                    .frame(width: 44, height: 44)
                Image(systemName: translator.isInstallingOffline ? "arrow.down.circle" : "lock.shield.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Color(nsColor: .controlAccentColor))
            }

            VStack(spacing: 5) {
                Text(AppStrings.t("Локальный переводчик", "Offline Translator"))
                    .font(JouleStyle.titleFont)

                Text(translator.isInstallingOffline ? AppStrings.t(
                    "Окно можно закрыть, загрузка продолжится. Не выходите из Kerno.",
                    "You can close this window, the download continues. Just keep Kerno running."
                ) : AppStrings.t(
                    "Скачайте \(languageCount) \(languageCount % 10 == 1 && languageCount % 100 != 11 ? "язык" : "языков") один раз (~2,2 ГБ), после чего перевод работает полностью без интернета.",
                    "Download \(languageCount) languages once (~2.2 GB), then translate completely without internet."
                ))
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 14)

            if translator.isInstallingOffline {
                VStack(spacing: 8) {
                    if let progress = translator.installProgress {
                        downloadProgressView(progress)
                    } else {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(translator.installStageText.isEmpty
                         ? AppStrings.t("Установка…", "Installing…")
                         : translator.installStageText)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.top, 4)
            } else {
                if let err = translator.installError {
                    Text(err)
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .padding(.horizontal, 12)
                }

                Button {
                    translator.installOfflineModels()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 12.5, weight: .semibold))
                        Text(AppStrings.t("Установить модель", "Install Model"))
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .frame(height: 30)
                    .background(Color(nsColor: .controlAccentColor), in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
            }

            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(JouleStyle.wellFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(JouleStyle.wellBorder, lineWidth: 0.6)
        )
        .padding(.horizontal, JouleStyle.contentInset)
    }

    private func downloadProgressView(_ progress: ModelDownloadProgress) -> some View {
        VStack(spacing: 6) {
            Text(verbatim: "\(progress.percent)%")
                .font(.system(size: 20, weight: .semibold))
                .monospacedDigit()
            JouleProgressBar(fraction: progress.fraction, height: 6)
                .frame(height: 6)
            VStack(spacing: 2) {
                Text(progress.sizeText)
                Text(progress.timeText)
            }
            .font(.system(size: 11.5))
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Compact Translator Editor View

    private var editorContentView: some View {
        VStack(alignment: .leading, spacing: 7) {
            // Language Bar: 100% centered words in capsules (NO arrows), clickable to open native menu
            HStack(spacing: 6) {
                CenteredLanguagePill(
                    title: sourceLabel,
                    items: TranslationLanguage.sources,
                    selected: translator.sourceLanguage
                ) {
                    translator.sourceLanguage = $0
                }

                AccentCircleButton(
                    symbol: "arrow.left.arrow.right",
                    isActive: translator.canSwapLanguages,
                    size: 28,
                    iconSize: 11.5,
                    tooltip: AppStrings.t("Поменять языки местами", "Swap Languages")
                ) {
                    translator.swapLanguages()
                }
                .disabled(!translator.canSwapLanguages)

                CenteredLanguagePill(
                    title: targetLabel,
                    items: TranslationLanguage.targets,
                    selected: translator.targetLanguage
                ) {
                    translator.targetLanguage = $0
                }
            }
            .padding(.horizontal, JouleStyle.contentInset)

            // Align the first insertion point and the placeholder on the same line.
            let inputTop: CGFloat = 8
            VStack(spacing: 0) {
                ZStack(alignment: .topLeading) {
                    if translator.sourceText.isEmpty {
                        Text(AppStrings.t("Введите или вставьте текст…", "Type or paste text…"))
                            .font(.system(size: 13.0))
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 10)
                            .padding(.top, inputTop)
                            .allowsHitTesting(false)
                    }
                    TextEditor(text: $translator.sourceText)
                        .font(.system(size: 13.0))
                        .scrollContentBackground(.hidden)
                        .focused($inputFocused)
                        .padding(.horizontal, 5)
                        .padding(.top, inputTop)
                        .padding(.bottom, 4)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                HStack(spacing: 8) {
                    Button {
                        translator.pasteFromClipboard()
                    } label: {
                        Label(AppStrings.t("Вставить", "Paste"), systemImage: "doc.on.clipboard")
                            .font(.system(size: 11.0, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    if !translator.sourceText.isEmpty {
                        Text("\(translator.sourceText.count)")
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(.tertiary)

                        Button {
                            translator.clear()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                        .help(AppStrings.t("Очистить", "Clear"))
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 6)
            }
            .frame(height: 116)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(JouleStyle.wellFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(JouleStyle.wellBorder, lineWidth: 0.6)
            )
            .padding(.horizontal, JouleStyle.contentInset)

            // Compact Translated Result Box
            VStack(alignment: .leading, spacing: 0) {
                NativeScrollView(topFade: 10, bottomFade: 12) {
                    Group {
                        if let error = translator.errorMessage {
                            Text(error)
                                .font(.system(size: 12.5))
                                .foregroundStyle(.orange)
                        } else if translator.translatedText.isEmpty {
                            Text(translator.isTranslating
                                 ? AppStrings.t("Перевожу…", "Translating…")
                                 : AppStrings.t("Перевод появится здесь", "Translation will appear here"))
                                .font(.system(size: 13.0))
                                .foregroundStyle(.tertiary)
                        } else {
                            Text(translator.translatedText)
                                .font(.system(size: 13.5))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .readingDirection(of: translator.effectiveTargetCode)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                HStack(spacing: 8) {
                    if translator.isTranslating {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Label(AppStrings.t("Локально", "Offline"), systemImage: "lock.shield")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.tertiary)
                    }

                    Spacer()

                    if !translator.translatedText.isEmpty {
                        if translator.canSpeakTranslation {
                            AccentCircleButton(
                                symbol: "speaker.wave.2.fill",
                                isActive: false,
                                size: 25,
                                iconSize: 10.5,
                                tooltip: AppStrings.t("Озвучить", "Speak")
                            ) {
                                translator.speakTranslation()
                            }
                        }

                        AccentCircleButton(
                            symbol: translator.copiedFeedback ? "checkmark" : "doc.on.doc",
                            isActive: true,
                            size: 25,
                            iconSize: 10.5,
                            customActiveColor: translator.copiedFeedback ? Color(nsColor: .systemGreen) : nil,
                            tooltip: AppStrings.t("Скопировать перевод", "Copy Translation")
                        ) {
                            translator.copyTranslation()
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 6)
            }
            .frame(height: 124)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(JouleStyle.wellFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(
                        translator.translatedText.isEmpty
                            ? JouleStyle.wellBorder
                            : Color(nsColor: .controlAccentColor).opacity(0.32),
                        lineWidth: 0.7
                    )
            )
            .padding(.horizontal, JouleStyle.contentInset)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: - Mixer-Matched Translation History View (Same Card Border + Soft Scroll Fade)

    private var historyContentView: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(AppStrings.t("История переводов", "Translation History"))
                    .font(JouleStyle.sectionFont)
                    .foregroundStyle(.secondary)
                Spacer()
                if !translator.recentHistory.isEmpty {
                    Button(AppStrings.t("Очистить все", "Clear all")) {
                        translator.clearHistory()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color(nsColor: .controlAccentColor))
                }
            }
            .padding(.horizontal, JouleStyle.contentInset)
            .padding(.bottom, 6)

            if translator.recentHistory.isEmpty {
                VStack(spacing: 6) {
                    Spacer(minLength: 0)
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(.tertiary)
                    Text(AppStrings.t("История переводов пуста", "No translations yet"))
                        .font(JouleStyle.metaFont)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                NativeScrollView(topFade: 18, bottomFade: 22) {
                    VStack(spacing: 5) {
                        ForEach(translator.recentHistory) { item in
                            TranslationHistoryCard(
                                item: item,
                                onRestore: {
                                    translator.restoreHistory(item)
                                    withAnimation(.spring(response: 0.30, dampingFraction: 0.88)) {
                                        showHistory = false
                                    }
                                },
                                onCopy: {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(item.translatedText, forType: .string)
                                },
                                onDelete: {
                                    translator.deleteHistory(item)
                                }
                            )
                        }
                    }
                    .padding(.vertical, 3)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

extension View {
    /// Starts the lines on the right for Arabic, Hebrew, Persian and Urdu.
    func readingDirection(of code: String) -> some View {
        environment(\.layoutDirection, TranslationLanguage.isRightToLeft(code) ? .rightToLeft : .leftToRight)
    }
}

// MARK: - Mixer-Matched Translation History Card

private struct TranslationHistoryCard: View {
    let item: TranslationHistoryEntry
    let onRestore: () -> Void
    let onCopy: () -> Void
    let onDelete: () -> Void

    @State private var hovered = false
    @State private var copied = false

    private var directionLabel: String {
        let src = TranslationLanguage.find(code: item.sourceCode)?.shortCode ?? item.sourceCode.uppercased()
        let dst = TranslationLanguage.find(code: item.targetCode)?.shortCode ?? item.targetCode.uppercased()
        return "\(src) → \(dst)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(directionLabel)
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Color(nsColor: .controlAccentColor).opacity(0.90))

                Spacer(minLength: 4)

                if hovered {
                    HStack(spacing: 5) {
                        AccentCircleButton(
                            symbol: copied ? "checkmark" : "doc.on.doc",
                            isActive: copied,
                            size: 20,
                            iconSize: 8.5,
                            customActiveColor: copied ? Color(nsColor: .systemGreen) : nil,
                            tooltip: AppStrings.t("Скопировать перевод", "Copy Translation")
                        ) {
                            onCopy()
                            copied = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                                copied = false
                            }
                        }

                        AccentCircleButton(
                            symbol: "xmark",
                            isActive: false,
                            size: 20,
                            iconSize: 8.5,
                            tooltip: AppStrings.t("Удалить", "Delete")
                        ) {
                            onDelete()
                        }
                    }
                } else {
                    Text(ClipboardEntry.shortRelativeTime(for: item.timestamp))
                        .font(.system(size: 10.5, weight: .regular).monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(height: 20)

            Text(item.sourceText)
                .font(.system(size: 11.5, weight: .regular))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .readingDirection(of: item.sourceCode)

            Text(item.translatedText)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .readingDirection(of: item.targetCode)
        }
        .padding(.horizontal, JouleStyle.contentInset + 2)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(hovered ? 0.095 : 0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(hovered ? 0.18 : 0.11), lineWidth: 0.6)
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onTapGesture {
            onRestore()
        }
        .onHover { inside in
            if ScrollActivityCoordinator.shared.isScrolling {
                if hovered { hovered = false }
                return
            }
            hovered = inside
        }
    }
}

// MARK: - Selection-Translate Target Language Pill Button

private struct SelectionLanguagePillButton: View {
    let selected: TranslationLanguage
    let onSelect: (TranslationLanguage) -> Void

    @State private var hovered = false

    var body: some View {
        ZStack {
            HStack(spacing: 6) {
                Image(systemName: "character.cursor.ibeam")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color(nsColor: .controlAccentColor))
                Text(selected.displayName)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal, 12)
            .allowsHitTesting(false)

            NativeMenuClickTrigger(
                items: TranslationLanguage.targets,
                selected: selected,
                onSelect: onSelect
            )
        }
        .frame(maxWidth: .infinity)
        .frame(height: 28)
        .background(Color.primary.opacity(hovered ? 0.13 : 0.08), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5))
        .onHover { hovered = $0 }
        .help(AppStrings.t("Язык перевода выделенного текста (⌃⌘T)", "Target language for highlighted text (⌃⌘T)"))
    }
}

// MARK: - Bulletproof Pixel-Centered Clickable Language Pill (Native NSMenu on Tap, Zero Arrow)

private struct CenteredLanguagePill: View {
    let title: String
    let items: [TranslationLanguage]
    let selected: TranslationLanguage
    let onSelect: (TranslationLanguage) -> Void

    @State private var hovered = false

    var body: some View {
        ZStack {
            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.horizontal, 10)
                .allowsHitTesting(false)

            NativeMenuClickTrigger(items: items, selected: selected, onSelect: onSelect)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 28)
        .background(Color.primary.opacity(hovered ? 0.13 : 0.08), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5))
        .onHover { hovered = $0 }
    }
}

private struct NativeMenuClickTrigger: NSViewRepresentable {
    let items: [TranslationLanguage]
    let selected: TranslationLanguage
    let onSelect: (TranslationLanguage) -> Void

    func makeNSView(context: Context) -> TriggerView {
        let view = TriggerView()
        view.update(items: items, selected: selected, onSelect: onSelect)
        return view
    }

    func updateNSView(_ nsView: TriggerView, context: Context) {
        nsView.update(items: items, selected: selected, onSelect: onSelect)
    }

    final class TriggerView: NSView {
        private var items: [TranslationLanguage] = []
        private var selected: TranslationLanguage = .russian
        private var onSelect: ((TranslationLanguage) -> Void)?

        func update(items: [TranslationLanguage], selected: TranslationLanguage, onSelect: @escaping (TranslationLanguage) -> Void) {
            self.items = items
            self.selected = selected
            self.onSelect = onSelect
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            let menu = NSMenu()
            func add(_ lang: TranslationLanguage, to menu: NSMenu) {
                guard let idx = items.firstIndex(of: lang) else { return }
                let item = NSMenuItem(title: lang.displayName, action: #selector(handlePick(_:)), keyEquivalent: "")
                item.target = self
                item.tag = idx
                item.state = (lang == selected) ? .on : .off
                menu.addItem(item)
            }
            let others = TranslationLanguage.others(in: items)
            for lang in items where !others.contains(lang) { add(lang, to: menu) }
            if !others.isEmpty {
                menu.addItem(.separator())
                // The chosen language stays in sight.
                if others.contains(selected) { add(selected, to: menu) }
                let more = NSMenuItem(title: AppStrings.t("Другие языки", "Other languages"), action: nil, keyEquivalent: "")
                let submenu = NSMenu()
                for lang in others { add(lang, to: submenu) }
                more.submenu = submenu
                menu.addItem(more)
            }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: self)
        }

        @objc private func handlePick(_ sender: NSMenuItem) {
            guard items.indices.contains(sender.tag) else { return }
            onSelect?(items[sender.tag])
        }
    }
}
