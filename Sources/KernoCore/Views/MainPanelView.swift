import SwiftUI

public enum MainPanelTab: String, CaseIterable, Identifiable {
    case mixer
    case system
    case disk
    case translator
    case settings

    public var id: String { rawValue }

    public var symbolName: String {
        switch self {
        case .mixer: return "speaker.wave.2"
        case .system: return "cpu"
        case .disk: return "internaldrive"
        case .translator: return "translate"
        case .settings: return "gearshape"
        }
    }

    public var title: String {
        switch self {
        case .mixer: return AppStrings.t("Микшер", "Mixer")
        case .system: return AppStrings.t("Система", "System")
        case .disk: return AppStrings.t("Диск", "Disk")
        case .translator: return AppStrings.t("Переводчик", "Translator")
        case .settings: return AppStrings.t("Настройки", "Settings")
        }
    }
}

public struct MainPanelActions {
    public var activateApp: (NSRunningApplication) -> Void
    public var toggleLaunchAtLogin: () -> Bool
    public var readLaunchAtLogin: () -> Bool
    public var quitApp: () -> Void

    public init(
        activateApp: @escaping (NSRunningApplication) -> Void,
        toggleLaunchAtLogin: @escaping () -> Bool,
        readLaunchAtLogin: @escaping () -> Bool,
        quitApp: @escaping () -> Void
    ) {
        self.activateApp = activateApp
        self.toggleLaunchAtLogin = toggleLaunchAtLogin
        self.readLaunchAtLogin = readLaunchAtLogin
        self.quitApp = quitApp
    }
}

@MainActor
public final class MainPanelNavigationState: ObservableObject {
    public static let tabOrderDefaultsKey = "mainPanel.tabOrder"

    @Published public var tabOrder: [MainPanelTab]
    @Published public var selectedTab: MainPanelTab
    @Published public var launchAtLoginOn: Bool = false

    public var firstTab: MainPanelTab {
        tabOrder.first ?? .mixer
    }

    /// Ensures saved order always contains every tab exactly once without duplicates or dropped cases.
    public static func normalizedOrder(_ rawValues: [String]?) -> [MainPanelTab] {
        var result: [MainPanelTab] = []
        var seen: Set<MainPanelTab> = []
        if let rawValues {
            for raw in rawValues {
                if let tab = MainPanelTab(rawValue: raw), seen.insert(tab).inserted {
                    result.append(tab)
                }
            }
        }
        for tab in MainPanelTab.allCases where seen.insert(tab).inserted {
            result.append(tab)
        }
        return result
    }

    public init(initialTab: MainPanelTab? = nil, tabOrder: [MainPanelTab]? = nil) {
        let resolvedOrder: [MainPanelTab]
        if let tabOrder {
            resolvedOrder = Self.normalizedOrder(tabOrder.map(\.rawValue))
        } else {
            resolvedOrder = Self.normalizedOrder(UserDefaults.standard.stringArray(forKey: Self.tabOrderDefaultsKey))
        }
        self.tabOrder = resolvedOrder
        self.selectedTab = initialTab ?? resolvedOrder.first ?? .mixer
    }

    public func moveTab(from sourceIndex: Int, to destinationIndex: Int) {
        guard tabOrder.indices.contains(sourceIndex),
              tabOrder.indices.contains(destinationIndex),
              sourceIndex != destinationIndex else {
            return
        }
        var updated = tabOrder
        let moved = updated.remove(at: sourceIndex)
        updated.insert(moved, at: destinationIndex)
        tabOrder = updated
        UserDefaults.standard.set(updated.map(\.rawValue), forKey: Self.tabOrderDefaultsKey)
    }
}

public struct MainPanelView: View {
    static let tabSlotWidth: CGFloat = 56

    @ObservedObject public var navigation: MainPanelNavigationState
    @ObservedObject private var stayAwake = PowerStayAwakeService.shared
    public let actions: MainPanelActions

    public init(navigation: MainPanelNavigationState, actions: MainPanelActions) {
        self.navigation = navigation
        self.actions = actions
    }

    private var tabItems: [CapsuleSegmentItem<MainPanelTab>] {
        navigation.tabOrder.map { tab in
            CapsuleSegmentItem(
                id: tab,
                symbol: tab.symbolName,
                label: "\(tab.title) (\(AppStrings.t("⌘ — перетащить", "⌘-drag to reorder")))"
            )
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            JouleCapsuleBar(
                items: tabItems,
                selection: $navigation.selectedTab,
                fillWidth: false,
                slotWidth: Self.tabSlotWidth,
                pillHeight: 24,
                iconSize: 12.0,
                onReorder: { from, to in
                    navigation.moveTab(from: from, to: to)
                }
            )
            .frame(maxWidth: .infinity)
            .padding(.horizontal, JouleStyle.contentInset)
            .padding(.bottom, 10)

            // Only the space between the tab strip and footer participates in page layout.
            // A page's minimum size must never move the surrounding controls.
            GeometryReader { area in
                tabContent
                    .frame(width: area.size.width, height: area.size.height, alignment: .top)
            }

            // Symmetrical Joulelet footer:
            // Left: Keep Awake + Closed-Lid Mode (icon-only circles)
            // Right: Launch at Login + Quit (icon-only circles)
            JouleDivider()
                .padding(.top, 6)
                .padding(.bottom, 8)

            HStack(spacing: 8) {
                AccentCircleButton(
                    symbol: "cup.and.saucer.fill",
                    isActive: stayAwake.keepAwakeActive,
                    size: 28,
                    width: 56,
                    iconSize: 12.5,
                    tooltip: AppStrings.t("Бессонный режим", "Keep Awake")
                ) {
                    stayAwake.toggleKeepAwake()
                }

                AccentCircleButton(
                    symbol: "macbook",
                    isActive: stayAwake.closedLidActive,
                    size: 28,
                    width: 56,
                    iconSize: 12.5,
                    tooltip: AppStrings.t("Работа с закрытой крышкой", "Closed-Lid Mode")
                ) {
                    stayAwake.toggleClosedLid()
                }
                .opacity(stayAwake.closedLidBusy ? 0.55 : 1.0)

                Spacer(minLength: 0)

                JouleLaunchAtLoginButton(
                    isOn: navigation.launchAtLoginOn,
                    tooltip: AppStrings.t("Открывать при входе", "Launch at Login")
                ) {
                    navigation.launchAtLoginOn = actions.toggleLaunchAtLogin()
                }

                JoulePowerQuitButton(
                    tooltip: AppStrings.t("Завершить Kerno", "Quit Kerno")
                ) {
                    actions.quitApp()
                }
            }
            .padding(.horizontal, JouleStyle.contentInset)
        }
        .padding(.horizontal, JouleStyle.outerPadding)
        .padding(.top, JouleStyle.topPadding)
        .padding(.bottom, JouleStyle.bottomPadding)
        .frame(width: JouleStyle.panelWidth, height: JouleStyle.panelHeight)
    }

    @ViewBuilder
    private var tabContent: some View {
        switch navigation.selectedTab {
        case .mixer:
            MixerTabView()
        case .system:
            SystemTabView(onActivateApp: actions.activateApp)
        case .disk:
            DiskTabView()
        case .translator:
            TranslatorTabView()
        case .settings:
            PanelSettingsView(settings: .shared)
        }
    }
}
