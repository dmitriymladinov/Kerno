import SwiftUI

public enum QuickToolMode: Equatable {
    case cleaner
    case uninstaller
}

@MainActor
public final class QuickPanelNavigationState: ObservableObject {
    @Published public var activeTool: QuickToolMode?
    public init(activeTool: QuickToolMode? = nil) {
        self.activeTool = activeTool
    }
}

public struct QuickPanelView: View {
    /// Horizontal icon-only dock bar size (no text labels!)
    public static let barSize = NSSize(width: 344, height: 78)
    /// Expanded workspace size when Cleaner or Uninstaller is open
    public static let toolSize = NSSize(width: 368, height: 436)

    @ObservedObject private var settings = PanelSettings.shared
    @ObservedObject public var nav: QuickPanelNavigationState
    public var onDismiss: () -> Void
    public var onModeChanged: (QuickToolMode?) -> Void
    public var onStartKeyboardCleaning: () -> Void
    public var onOpenClipboard: () -> Void
    public var onOpenTranslator: () -> Void

    public init(
        nav: QuickPanelNavigationState,
        onDismiss: @escaping () -> Void,
        onModeChanged: @escaping (QuickToolMode?) -> Void = { _ in },
        onStartKeyboardCleaning: @escaping () -> Void,
        onOpenClipboard: @escaping () -> Void,
        onOpenTranslator: @escaping () -> Void
    ) {
        self.nav = nav
        self.onDismiss = onDismiss
        self.onModeChanged = onModeChanged
        self.onStartKeyboardCleaning = onStartKeyboardCleaning
        self.onOpenClipboard = onOpenClipboard
        self.onOpenTranslator = onOpenTranslator
    }

    public var body: some View {
        Group {
            if let active = nav.activeTool {
                expandedWorkspace(active)
            } else {
                horizontalIconBar
            }
        }
    }

    // MARK: - Horizontal Icon-Only Bar (No Text)

    private var horizontalIconBar: some View {
        HStack(spacing: 14) {
            ForEach(settings.order) { button in
                AccentCircleButton(
                    symbol: button.symbol,
                    isActive: button.accented,
                    size: 50,
                    iconSize: button == .keyboard || button == .cleaner ? 21 : 20,
                    tooltip: button.title
                ) {
                    run(button)
                }
                .accessibilityLabel(button.title)
            }
        }
        .padding(.horizontal, 18)
        .frame(width: Self.barSize.width, height: Self.barSize.height)
    }

    func run(_ button: QuickButton) {
        switch button {
        case .keyboard:
            let startCleaning = onStartKeyboardCleaning
            onDismiss()
            DispatchQueue.main.async {
                startCleaning()
            }
        case .cleaner, .uninstaller:
            let tool: QuickToolMode = button == .cleaner ? .cleaner : .uninstaller
            nav.activeTool = tool
            onModeChanged(tool)
        case .clipboard:
            onDismiss()
            onOpenClipboard()
        case .translator:
            onDismiss()
            onOpenTranslator()
        }
    }

    // MARK: - Inline Cleaner / Uninstaller Workspace

    private func expandedWorkspace(_ active: QuickToolMode) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                AccentCircleButton(
                    symbol: "chevron.left",
                    isActive: false,
                    size: 26,
                    iconSize: 11,
                    tooltip: AppStrings.t("Назад", "Back")
                ) {
                    nav.activeTool = nil
                    onModeChanged(nil)
                }

                Text(active == .cleaner
                     ? AppStrings.t("Очистка Mac", "System Cleaner")
                     : AppStrings.t("Удаление программ", "App Uninstaller"))
                    .font(JouleStyle.titleFont)

                Spacer()

                AccentCircleButton(
                    symbol: "xmark",
                    isActive: false,
                    size: 26,
                    iconSize: 10.5,
                    tooltip: AppStrings.t("Закрыть", "Close")
                ) {
                    onDismiss()
                }
            }
            .padding(.horizontal, JouleStyle.contentInset)

            JouleDivider()

            Group {
                switch active {
                case .cleaner:
                    InlineCleanerView()
                case .uninstaller:
                    InlineUninstallerView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .padding(.horizontal, JouleStyle.outerPadding)
        .padding(.top, JouleStyle.topPadding)
        .padding(.bottom, JouleStyle.bottomPadding)
        .frame(width: Self.toolSize.width, height: Self.toolSize.height)
    }
}

// MARK: - Inline Cleaner Workspace

private struct InlineCleanerView: View {
    @ObservedObject private var cleaner = SystemCleanerService.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch cleaner.phase {
            case .idle, .scanning:
                VStack(spacing: 10) {
                    Spacer()
                    ProgressView()
                    Text(AppStrings.t("Сканирую кэш и временные файлы…", "Scanning caches and temporary files…"))
                        .font(JouleStyle.subtitleFont)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            case .cleaning:
                VStack(spacing: 10) {
                    Spacer()
                    ProgressView()
                    Text(AppStrings.t("Очищаю выбранные категории…", "Cleaning selected categories…"))
                        .font(JouleStyle.subtitleFont)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            case .finished(let freedBytes, let count):
                VStack(spacing: 12) {
                    Spacer()
                    ZStack {
                        Circle()
                            .fill(Color(nsColor: .systemGreen))
                            .frame(width: 44, height: 44)
                        Image(systemName: "checkmark")
                            .font(.system(size: 20, weight: .bold))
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

                    Button(AppStrings.t("Проверить снова", "Scan Again")) {
                        cleaner.scan()
                    }
                    .buttonStyle(.bordered)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            case .ready:
                if cleaner.categories.isEmpty {
                    VStack(spacing: 8) {
                        Spacer()
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 26))
                            .foregroundStyle(Color(nsColor: .systemGreen))
                        Text(AppStrings.t("Система уже чистая", "Your Mac is already clean"))
                            .font(JouleStyle.subtitleFont)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    NativeScrollView {
                        VStack(spacing: 4) {
                            ForEach(cleaner.categories) { cat in
                                JouleHoverRow(cornerRadius: 10, minHeight: 42) {
                                    cleaner.toggleCategory(cat.id)
                                } content: {
                                    HStack(spacing: 9) {
                                        Image(systemName: cat.isSelected ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 16, weight: .semibold))
                                            .foregroundStyle(cat.isSelected ? Color(nsColor: .controlAccentColor) : .secondary)

                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(cat.title)
                                                .font(JouleStyle.rowTitleFont)
                                            Text(cat.subtitle)
                                                .font(JouleStyle.metaFont)
                                                .foregroundStyle(.secondary)
                                        }

                                        Spacer(minLength: 6)

                                        Text(AppStrings.formatBytes(cat.totalBytes))
                                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(.vertical, 4)
                                }
                            }
                        }
                    }

                    HStack(spacing: 8) {
                        Button {
                            cleaner.scan()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 12, weight: .semibold))
                                .frame(width: 32, height: 32)
                                .background(Color.primary.opacity(0.08), in: Circle())
                        }
                        .buttonStyle(.plain)

                        Button {
                            cleaner.cleanSelected()
                        } label: {
                            Text(AppStrings.t(
                                "Очистить · \(AppStrings.formatBytes(cleaner.selectedBytes))",
                                "Clean · \(AppStrings.formatBytes(cleaner.selectedBytes))"
                            ))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 32)
                            .background(Color(nsColor: .controlAccentColor), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(cleaner.selectedBytes == 0)
                        .opacity(cleaner.selectedBytes == 0 ? 0.45 : 1.0)
                    }
                    .padding(.horizontal, JouleStyle.contentInset)
                    .padding(.top, 4)
                }
            }
        }
        .onAppear {
            if cleaner.phase == .idle || cleaner.phase == .scanning { cleaner.scan() }
        }
    }
}

// MARK: - Inline App Uninstaller Workspace

private struct InlineUninstallerView: View {
    @ObservedObject private var uninstaller = AppUninstallerService.shared
    @State private var search = ""

    private var filteredApps: [InstalledAppRecord] {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return uninstaller.apps }
        return uninstaller.apps.filter { $0.name.lowercased().contains(q) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let summary = uninstaller.lastRemovedSummary {
                HStack(spacing: 6) {
                    Image(systemName: uninstaller.lastRemovalFailed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(Color(nsColor: uninstaller.lastRemovalFailed ? .systemOrange : .systemGreen))
                    Text(summary)
                        .font(JouleStyle.metaFont)
                        .lineLimit(2)
                }
                .padding(.horizontal, JouleStyle.contentInset)
            }

            if let app = uninstaller.selectedApp {
                selectedAppDetail(app)
            } else {
                appListView
            }
        }
        .onAppear {
            if uninstaller.apps.isEmpty { uninstaller.loadApps() }
        }
    }

    private var appListView: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                TextField(AppStrings.t("Поиск программы…", "Search apps…"), text: $search)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(JouleStyle.wellFill, in: Capsule())
            .overlay(Capsule().strokeBorder(JouleStyle.wellBorder, lineWidth: 0.6))
            .padding(.horizontal, JouleStyle.contentInset)

            if uninstaller.isLoadingApps {
                Spacer()
                ProgressView()
                Spacer()
            } else {
                NativeScrollView {
                    VStack(spacing: 2) {
                        ForEach(filteredApps) { app in
                            JouleHoverRow(cornerRadius: 9, minHeight: 34) {
                                uninstaller.inspectApp(app)
                            } content: {
                                HStack(spacing: 8) {
                                    Image(nsImage: app.icon)
                                        .resizable()
                                        .scaledToFit()
                                        .frame(width: 20, height: 20)
                                    Text(app.name)
                                        .font(.system(size: 13, weight: .medium))
                                        .lineLimit(1)
                                    Spacer(minLength: 4)
                                    Text(AppStrings.formatBytes(app.sizeBytes))
                                        .font(.system(size: 11.5).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func selectedAppDetail(_ app: InstalledAppRecord) -> some View {
        let totalBytes = app.sizeBytes + uninstaller.leftovers.filter(\.isSelected).reduce(0) { $0 + $1.sizeBytes }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(nsImage: app.icon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 32, height: 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text(app.name)
                        .font(JouleStyle.titleFont)
                    Text("\(app.bundleID) · \(AppStrings.formatBytes(app.sizeBytes))")
                        .font(JouleStyle.metaFont)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Button(AppStrings.t("Список", "List")) {
                    uninstaller.selectedApp = nil
                }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color(nsColor: .controlAccentColor))
            }
            .padding(.horizontal, JouleStyle.contentInset)

            if uninstaller.isScanningLeftovers {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(AppStrings.t("Ищу связанные файлы…", "Scanning leftover files…"))
                        .font(JouleStyle.metaFont)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, JouleStyle.contentInset)
                Spacer()
            } else {
                Text(AppStrings.t("Связанные файлы (\(uninstaller.leftovers.count))", "Leftover Files (\(uninstaller.leftovers.count))"))
                    .font(JouleStyle.sectionFont)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, JouleStyle.contentInset)

                NativeScrollView {
                    VStack(spacing: 2) {
                        if uninstaller.leftovers.isEmpty {
                            Text(AppStrings.t("Связанных файлов в Library не найдено.", "No leftover files found in Library."))
                                .font(JouleStyle.metaFont)
                                .foregroundStyle(.tertiary)
                                .padding(.horizontal, JouleStyle.contentInset)
                                .padding(.vertical, 6)
                        } else {
                            ForEach(uninstaller.leftovers) { item in
                                JouleHoverRow(cornerRadius: 8, minHeight: 28) {
                                    uninstaller.toggleLeftover(item.id)
                                } content: {
                                    HStack(spacing: 7) {
                                        Image(systemName: item.isSelected ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 13))
                                            .foregroundStyle(item.isSelected ? Color(nsColor: .controlAccentColor) : .secondary)
                                        Text(item.label)
                                            .font(.system(size: 11.5))
                                            .lineLimit(1)
                                        Spacer(minLength: 4)
                                        Text(AppStrings.formatBytes(item.sizeBytes))
                                            .font(.system(size: 11).monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
            }

            Button {
                uninstaller.uninstallSelectedApp()
            } label: {
                HStack(spacing: 6) {
                    if uninstaller.isUninstalling {
                        ProgressView().controlSize(.small)
                    }
                    Text(uninstaller.isUninstalling
                         ? AppStrings.t("Удаляю…", "Removing…")
                         : AppStrings.t(
                            "Переместить в Корзину · \(AppStrings.formatBytes(totalBytes))",
                            "Move to Trash · \(AppStrings.formatBytes(totalBytes))"
                         ))
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 32)
                .background(Color(nsColor: .systemRed), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(uninstaller.isUninstalling)
            .opacity(uninstaller.isUninstalling ? 0.65 : 1.0)
            .padding(.horizontal, JouleStyle.contentInset)
        }
    }
}
