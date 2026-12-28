import SwiftUI

struct PanelSettingsView: View {
    @ObservedObject var settings: PanelSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(AppStrings.t("Быстрая панель", "Quick Panel"))
                .font(JouleStyle.titleFont)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .trailing) {
                    Toggle(AppStrings.t("Быстрая панель", "Quick Panel"),
                           isOn: Binding(get: { settings.enabled }, set: settings.setEnabled))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .tint(JouleStyle.accentColor)
                }
                .padding(.bottom, 18)

            HStack {
                Text(AppStrings.t("Порядок кнопок", "Button order"))
                    .font(JouleStyle.sectionFont)
                Spacer()
                Button(action: settings.resetOrder) {
                    Label(AppStrings.t("Сбросить", "Reset"), systemImage: "arrow.counterclockwise")
                        .font(JouleStyle.metaFont)
                }
                .buttonStyle(.plain)
                .disabled(settings.order == QuickButton.allCases)
            }
            .frame(height: 20)
            .padding(.bottom, 8)

            QuickButtonReorderView(settings: settings)
            Divider().padding(.vertical, 15)

            Text(AppStrings.t("Сочетания клавиш", "Keyboard shortcuts"))
                .font(JouleStyle.titleFont)
                .padding(.bottom, 9)

            VStack(spacing: 0) {
                shortcutRow(.quickPanel, title: AppStrings.t("Быстрая панель", "Quick Panel"), symbol: "rectangle.split.3x1")
                Divider().padding(.leading, 34)
                shortcutRow(.clipboard, title: AppStrings.t("Буфер обмена", "Clipboard"), symbol: "doc.on.clipboard")
            }
            .padding(.horizontal, 10)
            .background(JouleStyle.wellFill, in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(JouleStyle.wellBorder, lineWidth: 0.6))

            Text(hint)
                .font(JouleStyle.metaFont)
                .foregroundStyle(settings.warning == nil ? Color.secondary : Color.orange)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 9)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, JouleStyle.contentInset)
        .onDisappear { settings.cancelRecording() }
    }

    private var hint: String {
        if let warning = settings.warning { return warning }
        if settings.recording != nil {
            return AppStrings.t("Нажмите сочетание с ⌘, ⌥ или ⌃. Esc для отмены.", "Press a shortcut with ⌘, ⌥ or ⌃. Esc to cancel.")
        }
        return settings.enabled
            ? AppStrings.t("Нажмите на сочетание, чтобы изменить его.", "Click a shortcut to change it.")
            : AppStrings.t("Панель выключена. Буфер доступен отдельно.", "Panel off. Clipboard is still available.")
    }

    private func shortcutRow(_ shortcut: PanelShortcut, title: String, symbol: String) -> some View {
        let recording = settings.recording == shortcut
        let current = settings.binding(shortcut)
        return HStack(spacing: 7) {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
                .frame(width: 20)
            Text(title).font(JouleStyle.rowRegularFont)
            Spacer(minLength: 2)
            Button { settings.toggleRecording(shortcut) } label: {
                Text(recording ? AppStrings.t("Нажмите…", "Press…") : current.displayText)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(minWidth: 60, minHeight: 25)
                    .padding(.horizontal, 6)
                    .background(recording ? JouleStyle.accentColor.opacity(0.26) : Color.primary.opacity(0.09),
                                in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(recording ? JouleStyle.accentColor : JouleStyle.wellBorder, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title + " " + current.displayText)
            Button { settings.assign(shortcut.original, to: shortcut) } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: 20, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(AppStrings.t("Вернуть \(shortcut.original.displayText)", "Restore \(shortcut.original.displayText)"))
            .disabled(current == shortcut.original)
        }
        .frame(height: 42)
    }
}

/// A click opens the tool, ⌘-drag changes the order, like the tabs of the main panel.
struct QuickButtonReorderView: View {
    private struct Press { var value: DragGesture.Value; var reorders: Bool }

    @ObservedObject var settings: PanelSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var press: Press?
    /// Whether ⌘ was down when the button was pressed. Releasing it later does not stop the drag.
    @State private var reorders: Bool?
    @State private var hovered: QuickButton?
    private static let step: CGFloat = 56
    private static let height: CGFloat = 60

    private func index(_ x: CGFloat) -> Int {
        min(settings.order.count - 1, max(0, Int(floor(x / Self.step))))
    }

    /// The button under a finished click, or nil if the pointer left it before the release.
    static func clicked(from start: CGPoint, to end: CGPoint, count: Int) -> Int? {
        let slot = Int(floor(start.x / step))
        guard (0..<count).contains(slot), slot == Int(floor(end.x / step)), (0...height).contains(end.y) else { return nil }
        return slot
    }

    private func offset(_ i: Int, _ drag: DragGesture.Value?) -> CGFloat {
        guard let drag else { return 0 }
        let start = index(drag.startLocation.x)
        let end = index(drag.location.x)
        if i == start {
            return max(-CGFloat(i) * Self.step, min(CGFloat(settings.order.count - 1 - i) * Self.step, drag.translation.width))
        }
        if start < i && i <= end { return -Self.step }
        if start > i && i >= end { return Self.step }
        return 0
    }

    var body: some View {
        let drag = press.flatMap { $0.reorders ? $0.value : nil }
        let pressed = press.flatMap {
            $0.reorders ? nil : Self.clicked(from: $0.value.startLocation, to: $0.value.location, count: settings.order.count)
        }
        let source = drag.map { index($0.startLocation.x) }
        let target = drag.map { index($0.location.x) }
        let active = source.map { settings.order[$0] } ?? hovered
        VStack(spacing: 8) {
            HStack(spacing: 0) {
                ForEach(settings.order) { button in
                    let i = settings.order.firstIndex(of: button) ?? 0
                    let lifted = i == source
                    Image(systemName: button.symbol)
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(button.accented ? Color.white : Color.primary)
                        .frame(width: 42, height: 42)
                        .background(button.accented ? JouleStyle.accentColor : Color.primary.opacity(0.13), in: Circle())
                        .overlay(Circle().strokeBorder(Color.primary.opacity(active == button ? 0.52 : 0), lineWidth: 1.5))
                        .opacity(i == pressed ? 0.7 : 1)
                        .scaleEffect(lifted ? 1.09 : (i == pressed ? 0.94 : 1))
                        .shadow(color: .black.opacity(lifted ? 0.24 : 0), radius: 4, y: 3)
                        .frame(width: Self.step, height: Self.height)
                        .onHover { over in
                            if over { hovered = button } else if hovered == button { hovered = nil }
                        }
                        .offset(x: offset(i, drag))
                        .zIndex(lifted ? 1 : 0)
                        .animation(reduceMotion || lifted ? nil : .easeOut(duration: 0.14), value: target)
                        .accessibilityLabel(button.title)
                        .accessibilityValue("\(i + 1) / \(settings.order.count)")
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { settings.run(button) }
                        .accessibilityAdjustableAction { direction in
                            settings.move(button, to: i + (direction == .increment ? 1 : -1))
                        }
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .updating($press) { value, state, _ in
                    state = Press(value: value, reorders: state?.reorders ?? NSEvent.modifierFlags.contains(.command))
                }
                .onChanged { _ in
                    if reorders == nil { reorders = NSEvent.modifierFlags.contains(.command) }
                }
                .onEnded(finish))
            .onChange(of: press == nil) { _, ended in
                if ended { reorders = nil }
            }
            .padding(.horizontal, 12)
            .background(JouleStyle.wellFill, in: Capsule())
            .overlay(Capsule().strokeBorder(JouleStyle.wellBorder, lineWidth: 0.6))

            Text(active?.title ?? AppStrings.t("Нажмите, чтобы открыть. С ⌘ можно перетащить.", "Click to open. Drag with ⌘ to reorder."))
                .font(JouleStyle.metaFont)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.9)
        }
    }

    private func finish(_ value: DragGesture.Value) {
        let moves = reorders ?? false
        reorders = nil
        if moves {
            settings.move(settings.order[index(value.startLocation.x)], to: index(value.location.x))
        } else if let slot = Self.clicked(from: value.startLocation, to: value.location, count: settings.order.count) {
            settings.run(settings.order[slot])
        }
    }
}
