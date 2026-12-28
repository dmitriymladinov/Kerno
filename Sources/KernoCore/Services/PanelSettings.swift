import AppKit
import Combine

enum QuickButton: String, CaseIterable, Identifiable {
    case keyboard, cleaner, uninstaller, clipboard, translator
    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .keyboard: return "keyboard"
        case .cleaner: return "sparkles"
        case .uninstaller: return "trash"
        case .clipboard: return "doc.on.clipboard"
        case .translator: return "translate"
        }
    }

    var title: String {
        switch self {
        case .keyboard: return AppStrings.t("Очистка клавиатуры и экрана", "Keyboard & Screen Cleaning")
        case .cleaner: return AppStrings.t("Очистка Mac", "System Cleaner")
        case .uninstaller: return AppStrings.t("Удаление программ", "App Uninstaller")
        case .clipboard: return AppStrings.t("Буфер обмена", "Clipboard History")
        case .translator: return AppStrings.t("Переводчик", "Translator")
        }
    }

    var accented: Bool { self != .translator && self != .clipboard }
}

enum PanelShortcut: UInt32, CaseIterable {
    case clipboard = 1, quickPanel = 2, translate = 3

    var key: String {
        switch self {
        case .clipboard: return "clipboard.shortcut"
        case .quickPanel: return "quickPanel.shortcut"
        case .translate: return "selectionTranslateShortcut"
        }
    }

    var original: ShortcutBinding {
        switch self {
        case .clipboard: return .defaultClipboard
        case .quickPanel: return .defaultQuickPanel
        case .translate: return .defaultSelectionTranslate
        }
    }
}

@MainActor
final class PanelSettings: ObservableObject {
    static let shared = PanelSettings()
    static let orderKey = "quickPanel.buttonOrder"
    static let enabledKey = "quickPanel.enabled"

    /// Set by the coordinator: the buttons in Settings open the same tools as the quick panel.
    var run: (QuickButton) -> Void = { _ in }

    private let defaults: UserDefaults
    private var install: ((PanelShortcut, ShortcutBinding?) -> Bool)?
    @Published private(set) var enabled: Bool
    @Published private(set) var order: [QuickButton]
    @Published private var bindings: [PanelShortcut: ShortcutBinding] = [:]
    @Published private(set) var recording: PanelShortcut?
    @Published private(set) var warning: String?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.enabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        let saved = defaults.stringArray(forKey: Self.orderKey) ?? []
        var seen = Set<QuickButton>()
        self.order = (saved.compactMap(QuickButton.init(rawValue:)) + QuickButton.allCases)
            .filter { seen.insert($0).inserted }
        for shortcut in PanelShortcut.allCases {
            bindings[shortcut] = .parse(defaults.string(forKey: shortcut.key), fallback: shortcut.original)
        }
    }

    func binding(_ shortcut: PanelShortcut) -> ShortcutBinding {
        bindings[shortcut] ?? shortcut.original
    }

    // A nil binding releases only the quick-panel shortcut, leaving the other two active.
    func connect(_ install: @escaping (PanelShortcut, ShortcutBinding?) -> Bool) {
        self.install = install
        for shortcut in PanelShortcut.allCases where enabled || shortcut != .quickPanel {
            if !install(shortcut, binding(shortcut)) {
                warning = AppStrings.t("Не удалось назначить \(binding(shortcut).displayText)", "Could not register \(binding(shortcut).displayText)")
            }
        }
    }

    func setEnabled(_ value: Bool) {
        cancelRecording()
        guard value != enabled else { return }
        if install?(.quickPanel, value ? binding(.quickPanel) : nil) == false {
            warning = AppStrings.t("Выберите другое сочетание для панели", "Choose another panel shortcut")
            return
        }
        enabled = value
        defaults.set(value, forKey: Self.enabledKey)
    }

    func move(_ button: QuickButton, to index: Int) {
        guard let from = order.firstIndex(of: button), order.indices.contains(index), from != index else { return }
        var next = order
        next.insert(next.remove(at: from), at: index)
        order = next
        defaults.set(next.map(\.rawValue), forKey: Self.orderKey)
    }

    func resetOrder() {
        order = QuickButton.allCases
        defaults.removeObject(forKey: Self.orderKey)
    }

    func toggleRecording(_ shortcut: PanelShortcut) {
        warning = nil
        recording = recording == shortcut ? nil : shortcut
    }

    func cancelRecording() {
        recording = nil
        warning = nil
    }

    func capture(_ event: NSEvent) {
        guard let target = recording, !event.isARepeat else { return }
        if event.keyCode == 53 { cancelRecording(); return }
        guard let candidate = ShortcutBinding.captured(code: event.keyCode, modifiers: event.modifierFlags) else {
            warning = AppStrings.t("Удерживайте ⌘, ⌥ или ⌃ и нажмите клавишу", "Hold ⌘, ⌥ or ⌃ and press a key")
            return
        }
        assign(candidate, to: target)
    }

    func assign(_ candidate: ShortcutBinding, to target: PanelShortcut) {
        if PanelShortcut.allCases.contains(where: { $0 != target && binding($0) == candidate }) {
            warning = AppStrings.t("Это сочетание уже занято в Kerno", "Already used in Kerno")
            return
        }
        if ["⌘C", "⌘V", "⌘X"].contains(candidate.displayText) {
            warning = AppStrings.t("Сочетание нужно для работы буфера", "Required for clipboard operations")
            return
        }
        if (target != .quickPanel || enabled), install?(target, candidate) == false {
            warning = AppStrings.t("Сочетание недоступно. Выберите другое", "Shortcut unavailable. Try another")
            return
        }
        bindings[target] = candidate
        defaults.set(candidate.encoded, forKey: target.key)
        cancelRecording()
    }
}
