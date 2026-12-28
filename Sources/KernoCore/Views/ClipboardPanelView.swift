import AppKit
import SwiftUI

// MARK: - Hold-Space Photo Quick Look & Search Coordination State

@MainActor
public final class ClipboardPreviewController: ObservableObject {
    @Published public private(set) var previewingEntry: ClipboardEntry?
    @Published public private(set) var previewImage: NSImage?
    @Published public private(set) var previewImageEntryID: UUID?
    /// Two-phase choreography: `backdropVisible` turns on immediately (frame 0) so the window
    /// always darkens FIRST; `photoVisible` turns on 40ms later so EVERY photo — including brand-new
    /// unmounted images — reliably fades in strictly AFTER the dark backdrop.
    @Published public private(set) var backdropVisible: Bool = false
    @Published public private(set) var photoVisible: Bool = false
    /// Inline search in header — inactive until explicitly clicked or triggered via ⌘F.
    @Published public var isSearchOpen: Bool = false

    private var preloadWork: DispatchWorkItem?
    private var revealPhotoWork: DispatchWorkItem?
    private var clearAfterFadeWork: DispatchWorkItem?
    let hover = ClipboardHover()
    let sharing = ClipboardSharing()
    var searchHasFocus = false
    fileprivate weak var searchField: NSTextField?
    var onRowDuringTranslation: (() -> Void)?
    private var hoveredPinnedEntry: ClipboardEntry?
    private var hoveredListEntry: ClipboardEntry?

    public var isActivelyTypingInSearch: Bool { searchHasFocus }

    /// The field takes the keyboard by itself when it appears; an open, inactive one gets it here.
    public func openSearch() {
        if !isSearchOpen { isSearchOpen = true }
        guard !searchHasFocus, let searchField, let window = searchField.window else { return }
        window.makeFirstResponder(searchField)
        searchField.currentEditor()?.selectedRange = NSRange(location: searchField.stringValue.utf16.count, length: 0)
    }

    /// A click on an empty place. Typed text keeps filtering; an empty line turns back into the title.
    func leaveSearch() {
        if searchHasFocus { searchField?.window?.makeFirstResponder(nil) }
    }

    public func closeSearch() {
        if isSearchOpen {
            isSearchOpen = false
        }
        searchHasFocus = false
    }

    /// Coordinates hover across both the top pinned mini-tiles strip and the main list without exit-order races.
    public func setHoveredEntry(_ entry: ClipboardEntry?, fromPinned: Bool) {
        guard sharing.menu == nil else { return }
        if entry != nil { onRowDuringTranslation?() }
        if fromPinned {
            hoveredPinnedEntry = entry
            if entry != nil { hoveredListEntry = nil }
        } else {
            hoveredListEntry = entry
            if entry != nil { hoveredPinnedEntry = nil }
        }
        let active = hoveredPinnedEntry ?? hoveredListEntry
        hover.point(at: active?.id)
        hoveredImageEntry = active?.hasImagePreview == true ? active : nil
    }

    public var hoveredImageEntry: ClipboardEntry? {
        didSet {
            guard hoveredImageEntry?.id != oldValue?.id else { return }
            preloadWork?.cancel()
            preloadWork = nil
            guard let entry = hoveredImageEntry, entry.hasImagePreview else { return }
            if previewingEntry != nil {
                loadPreview(for: entry, isSwitchingWhileHeld: true)
                return
            }
            // Passing over a row while scrolling shouldn't decode a 1280px image.
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.hoveredImageEntry?.id == entry.id, !self.isPreviewing else { return }
                ClipboardThumbnailCache.shared.preloadFullPreview(
                    for: entry, imageURL: ClipboardVault.shared.imageURL(for: entry)
                )
            }
            preloadWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
        }
    }

    public var isPreviewing: Bool { previewingEntry != nil }

    public init() {}

    @discardableResult
    public func beginSpacePreview() -> Bool {
        if previewingEntry != nil { return true }
        guard let entry = hoveredImageEntry, entry.hasImagePreview else { return false }
        loadPreview(for: entry, isSwitchingWhileHeld: false)
        return true
    }

    private func loadPreview(for entry: ClipboardEntry, isSwitchingWhileHeld: Bool) {
        let wasFadingOut = clearAfterFadeWork != nil
        clearAfterFadeWork?.cancel()
        clearAfterFadeWork = nil
        revealPhotoWork?.cancel()
        revealPhotoWork = nil

        previewingEntry = entry
        let key = entry.id.uuidString
        let targetID = entry.id

        // Phase 1: darken the full window immediately while keeping the photo container hidden
        backdropVisible = true
        if !isSwitchingWhileHeld || !photoVisible {
            photoVisible = false
            if wasFadingOut && previewImageEntryID != targetID {
                // Prevent a different photo from flashing into a half-faded-out container on rapid re-press
                previewImage = nil
                previewImageEntryID = nil
            }
            let reveal = DispatchWorkItem { [weak self] in
                guard let self, self.previewingEntry?.id == targetID else { return }
                self.photoVisible = true
            }
            revealPhotoWork = reveal
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04, execute: reveal)
        }

        // Never retain a previous screenshot's image when opening a different entry
        if let full = ClipboardThumbnailCache.shared.cachedFullPreview(for: key) {
            previewImage = full
            previewImageEntryID = targetID
            return
        }

        if let thumb = ClipboardThumbnailCache.shared.cachedImage(for: key) {
            previewImage = thumb
            previewImageEntryID = targetID
        } else {
            previewImage = nil
            previewImageEntryID = targetID
        }

        let imageURL = ClipboardVault.shared.imageURL(for: entry)
        ClipboardThumbnailCache.shared.loadFullPreview(for: entry, imageURL: imageURL) { [weak self] full in
            guard let self, self.previewingEntry?.id == targetID else { return }
            if let full {
                self.previewImage = full
                self.previewImageEntryID = targetID
            } else if self.previewImage == nil {
                // Source file was moved/deleted on disk: close cleanly instead of spinning forever
                self.endSpacePreview()
            }
        }
    }

    public func endSpacePreview() {
        guard isPreviewing else { return }
        revealPhotoWork?.cancel()
        revealPhotoWork = nil
        previewingEntry = nil
        photoVisible = false
        backdropVisible = false

        clearAfterFadeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.previewingEntry == nil else { return }
            self.previewImage = nil
            self.previewImageEntryID = nil
        }
        clearAfterFadeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.13, execute: work)
    }

    public func reset() {
        revealPhotoWork?.cancel()
        revealPhotoWork = nil
        clearAfterFadeWork?.cancel()
        clearAfterFadeWork = nil
        searchHasFocus = false
        isSearchOpen = false
        hover.reset()
        sharing.close()
        hoveredPinnedEntry = nil
        hoveredListEntry = nil
        hoveredImageEntry = nil
        previewingEntry = nil
        backdropVisible = false
        photoVisible = false
        previewImage = nil
        previewImageEntryID = nil
    }
}

// MARK: - Shared selection for the pinned strip and history

private struct ClipboardInteraction {
    let selected: Set<UUID>
    let click: (UUID, NSEvent) -> Void
    let drag: (UUID, NSView, NSEvent, NSEvent) -> Void
    let clickEmpty: () -> Void

    static func shouldDrag(from down: NSEvent, to event: NSEvent) -> Bool {
        let a = down.locationInWindow
        let b = event.locationInWindow
        return hypot(b.x - a.x, b.y - a.y) >= 4
    }

    static func highlight(_ layer: CALayer?, pressed: Bool) {
        let selection = NSColor.controlAccentColor.withAlphaComponent(pressed ? 0.32 : 0.20)
        layer?.backgroundColor = selection.cgColor
        layer?.borderColor = nil
        layer?.borderWidth = 0
    }
}

enum ClipboardWidth: Int, CaseIterable {
    case compact = 740, balanced = 800, wide = 880

    var size: CGSize { CGSize(width: rawValue, height: 550) }
    static let initial: Self = .wide
    static let detailInset: CGFloat = 20
    var detailWidth: CGFloat { size.width / 2 - 2 * Self.detailInset }

    var title: String {
        switch self {
        case .compact: return AppStrings.t("Компактное", "Compact")
        case .balanced: return AppStrings.t("Среднее", "Medium")
        case .wide: return AppStrings.t("Широкое", "Wide")
        }
    }

    static let key = "clipboardWindowWidth"
    static func preferred(in defaults: UserDefaults = .standard, available: CGFloat) -> Self {
        let saved = Self(rawValue: defaults.integer(forKey: key)) ?? .initial
        return allCases.last { $0.size.width <= min(available, saved.size.width) } ?? .compact
    }
}

public struct ClipboardPanelView: View {
    public static let panelSize = ClipboardWidth.initial.size
    public static let cornerRadius: CGFloat = 26.0

    @ObservedObject private var vault = ClipboardVault.shared
    /// Held as a plain reference (NOT @ObservedObject) so Hold-Space preview animations
    /// NEVER trigger re-evaluation of the entry list or `NSTableView.updateNSView`.
    private let previewController: ClipboardPreviewController
    private let entriesOverride: [ClipboardEntry]?
    public var onDismiss: () -> Void
    var onTranslateText: (String, CGRect) -> Void
    @State private var layout: ClipboardWidth
    var availableWidth: CGFloat = .infinity
    var onResize: ((ClipboardWidth) -> Void)?

    private struct SearchRequest: Equatable {
        let query: String
        let ids: [UUID]
    }

    @State private var searchText = ""
    @State private var matches: Set<UUID>?
    @State private var completedSearch: SearchRequest?
    @State private var selection = ClipboardSelection()
    @State private var unavailableCount = 0
    @State private var accessRequired = false
    var pasteOverride: (([ClipboardEntry]) -> Void)?

    @MainActor
    public init(
        previewController: ClipboardPreviewController? = nil,
        entriesOverride: [ClipboardEntry]? = nil,
        onDismiss: @escaping () -> Void,
        onTranslateText: @escaping (String) -> Void
    ) {
        self.init(previewController: previewController, entriesOverride: entriesOverride, layout: .initial,
                  onDismiss: onDismiss, translateAt: { text, _ in onTranslateText(text) })
    }

    @MainActor
    init(previewController: ClipboardPreviewController? = nil, entriesOverride: [ClipboardEntry]? = nil,
         layout: ClipboardWidth, onDismiss: @escaping () -> Void, translateAt: @escaping (String, CGRect) -> Void) {
        _layout = State(initialValue: layout)
        self.previewController = previewController ?? ClipboardPreviewController()
        self.entriesOverride = entriesOverride
        self.onDismiss = onDismiss
        self.onTranslateText = translateAt
    }

    private var sourceEntries: [ClipboardEntry] {
        entriesOverride ?? vault.entries
    }

    private func paste(_ entries: [ClipboardEntry]) {
        guard let first = entries.first else { return }
        guard previewController.sharing.menu == nil else { return }
        if let pasteOverride { pasteOverride(entries); return }
        guard AXIsProcessTrusted() else {
            accessRequired = true
            return
        }
        accessRequired = false
        previewController.endSpacePreview()
        if entries.count == 1 && first.kind == .image {
            // The picture itself is pasted, so no plain file is needed.
            let stored = vault.imageURL(for: first).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
            unavailableCount = stored ? 0 : 1
            if stored { vault.restore(first, autoPaste: true, dismissPanel: onDismiss) }
            return
        }
        let transfer = ClipboardTransfer(entries: entries, imageURL: vault.exportImage)
        unavailableCount = transfer.missing
        let writers = transfer.writers
        guard !writers.isEmpty else { return }
        vault.restore(writers, autoPaste: true, dismissPanel: onDismiss)
    }

    private func interaction(for entries: [ClipboardEntry], order: [UUID]) -> ClipboardInteraction {
        ClipboardInteraction(selected: selection.ids, click: { id, down in
            guard let entry = entries.first(where: { $0.id == id }) else { return }
            unavailableCount = 0
            let flags = down.modifierFlags
            if flags.intersection([.command, .shift]).isEmpty {
                let ids = selection.ids
                paste(ids.contains(id) ? entries.filter { ids.contains($0.id) } : [entry])
                return
            }
            selection.select(id, in: order, modifiers: flags)
        }, drag: { id, view, down, event in
            previewController.endSpacePreview()
            var dragging = selection
            dragging.prepareDrag(id, in: order, modifiers: down.modifierFlags)
            let ids = dragging.ids
            let selected = entries.filter { ids.contains($0.id) }
            let transfer = ClipboardTransfer(entries: selected, imageURL: vault.exportImage)
            unavailableCount = transfer.missing
            let items = transfer.draggingItems(at: view.convert(down.locationInWindow, from: nil))
            guard !items.isEmpty else { return }
            let session = view.beginDraggingSession(with: items, event: event, source: ClipboardDragSource.shared)
            session.draggingFormation = .pile
        }, clickEmpty: previewController.leaveSearch)
    }

    public var body: some View {
        let base = sourceEntries
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let request = SearchRequest(query: query, ids: query.isEmpty ? [] : base.map(\.id))
        let items: [ClipboardEntry] = if !query.isEmpty, let matches {
            base.filter { matches.contains($0.id) }
        } else {
            base
        }
        let pinnedItems = items.filter(\.pinned)
        let regularItems = items.filter { !$0.pinned }
        let ordered = pinnedItems + regularItems
        let order = ordered.map(\.id)
        let actions = interaction(for: ordered, order: order)
        let selectedIDs = selection.ids
        let selected = selectedIDs.isEmpty ? [] : ordered.filter { selectedIDs.contains($0.id) }
        let ready = query.isEmpty || completedSearch == request
        let hover = previewController.hover
        let leaveSearch = previewController.leaveSearch

        ZStack {
            VStack(spacing: 0) {
                ClipboardHeaderBar(
                    previewController: previewController,
                    searchText: $searchText,
                    layout: layout, availableWidth: availableWidth,
                    resize: { choice in
                        guard choice != layout else { return }
                        layout = choice
                        onResize?(choice)
                    },
                    onSubmit: {
                        if ready { paste(hover.targets(entries: ordered, selected: selected)) }
                    },
                    accessRequired: accessRequired,
                    unavailableCount: unavailableCount,
                    canClearUnpinned: base.contains { !$0.pinned },
                    onClearUnpinned: { vault.clearUnpinned() }
                )
                Divider()
                if !ordered.isEmpty {
                    HStack(spacing: 0) {
                        VStack(spacing: 0) {
                            if !pinnedItems.isEmpty {
                                PinnedClipboardStrip(
                                    entries: pinnedItems,
                                    imageURLProvider: { vault.imageURL(for: $0) },
                                    onHoverChanged: { previewController.setHoveredEntry($0, fromPinned: true) },
                                    interaction: actions,
                                    onUnpin: { vault.togglePin($0) }
                                )
                                .frame(height: 66)
                                Divider()
                            }
                            if regularItems.isEmpty {
                                Text(AppStrings.t("Нет незакреплённых записей", "No unpinned items"))
                                    .font(.system(size: 13)).foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .onEmptyClick(leaveSearch)
                            } else {
                                NativeClipboardTableView(
                                    entries: regularItems,
                                    imageURLProvider: { vault.imageURL(for: $0) },
                                    onHoverChanged: { previewController.setHoveredEntry($0, fromPinned: false) },
                                    interaction: actions
                                )
                                .padding(.vertical, 9)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background { Color.clear.onEmptyClick(leaveSearch) }
                        ClipboardHoverDetail(
                            hover: hover, sharing: previewController.sharing, contentWidth: layout.detailWidth,
                            entries: ordered, selected: selected, imageURL: vault.imageURL,
                            paste: paste, pin: vault.togglePin, delete: vault.delete,
                            translate: onTranslateText,
                            clear: { selection = ClipboardSelection(); unavailableCount = 0 }
                        )
                        .onEmptyClick(leaveSearch)
                    }
                    .overlay {
                        // Draw the separator over the seam so neither pane loses a point.
                        Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1)
                            .allowsHitTesting(false)
                    }
                    .disabled(!ready)
                    .allowsHitTesting(ready)
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 28, weight: .light))
                        Text(query.isEmpty
                             ? AppStrings.t("История буфера пуста", "Clipboard history is empty")
                             : AppStrings.t("Ничего не найдено", "No matching items"))
                            .font(.system(size: 14, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onEmptyClick(leaveSearch)
                }
            }
            // Isolated overlay subview observes previewController without touching the list below
            ClipboardSpacePreviewOverlay(previewController: previewController)
            ClipboardShareOverlay(sharing: previewController.sharing, detailWidth: layout.detailWidth)
        }
        .frame(width: layout.size.width, height: layout.size.height)
        .task(id: request) {
            guard !query.isEmpty else {
                if matches != nil { matches = nil; completedSearch = nil }
                return
            }
            do {
                try await Task.sleep(for: .milliseconds(55))
                let result = try await ClipboardEntry.matchingIDs(in: base, query: query)
                try Task.checkCancellation()
                matches = result
                completedSearch = request
            } catch { /* The next keystroke or a new copy superseded this search. */ }
        }
        .onChange(of: order) { _, visible in
            if let id = hover.id, !visible.contains(id) { hover.reset() }
            previewController.sharing.close()
            if !selection.ids.isEmpty { selection.retainVisible(visible) }
            if unavailableCount != 0 { unavailableCount = 0 }
        }
    }
}

private extension View {
    /// Not for a parent of the list or the pinned strip: it would also catch the clicks on their rows.
    func onEmptyClick(_ action: @escaping () -> Void) -> some View {
        contentShape(Rectangle()).onTapGesture(perform: action)
    }
}

// MARK: - Search and history controls

private struct ClipboardHeaderBar: View {
    @ObservedObject var previewController: ClipboardPreviewController
    @Binding var searchText: String
    let layout: ClipboardWidth
    let availableWidth: CGFloat
    let resize: (ClipboardWidth) -> Void
    let onSubmit: () -> Void
    let accessRequired: Bool
    let unavailableCount: Int
    let canClearUnpinned: Bool
    let onClearUnpinned: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "doc.on.doc").font(.system(size: 19, weight: .regular))
            if previewController.isSearchOpen || !searchText.isEmpty {
                ClipboardSearchField(text: $searchText, controller: previewController, onSubmit: onSubmit)
                Button { previewController.closeSearch() } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 15)).foregroundStyle(.secondary)
                }.buttonStyle(.plain).help(AppStrings.t("Закрыть поиск", "Close search"))
            } else {
                Button { previewController.openSearch() } label: {
                    Text(AppStrings.t("Буфер обмена", "Clipboard"))
                        .font(.system(size: 20, weight: .semibold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(AppStrings.t("Поиск (⌘F) · Правый клик для выбора ширины", "Search (⌘F) · Right-click to change width"))
                .contextMenu {
                    Section(AppStrings.t("Ширина окна", "Window width")) {
                        ForEach(ClipboardWidth.allCases, id: \.rawValue) { choice in
                            Button { resize(choice) } label: {
                                let title = "\(choice.title) · \(choice.rawValue)"
                                if choice == layout { Label(title, systemImage: "checkmark") }
                                else { Text(title) }
                            }
                            .disabled(choice.size.width > availableWidth)
                        }
                    }
                }
            }
            if accessRequired {
                Button {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Label(AppStrings.t("Разрешите вставку в «Универсальном доступе»", "Allow paste in Accessibility"),
                          systemImage: "exclamationmark.triangle")
                    .font(JouleStyle.metaFont)
                }.buttonStyle(.plain).foregroundStyle(.orange)
            }
            if unavailableCount > 0 {
                Label(AppStrings.t("Недоступно \(unavailableCount)", "\(unavailableCount) unavailable"), systemImage: "exclamationmark.triangle")
                    .font(JouleStyle.metaFont).foregroundStyle(.orange)
            }
            ClipboardTrashButton(canClearUnpinned: canClearUnpinned, action: onClearUnpinned)
        }
        .padding(.horizontal, 20).frame(height: 57)
        .contentShape(Rectangle())
        .onTapGesture { previewController.openSearch() }
        .onChange(of: previewController.isSearchOpen) { _, open in
            if !open { searchText = "" }
        }
    }
}

/// An AppKit field, because SwiftUI may hand the keyboard to the list or the preview
/// instead of a text field that appears on a key press or a click.
private struct ClipboardSearchField: NSViewRepresentable {
    @Binding var text: String
    let controller: ClipboardPreviewController
    let onSubmit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.controller = controller
        field.delegate = context.coordinator
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 20, weight: .medium)
        field.placeholderString = AppStrings.t("Буфер обмена", "Clipboard")
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.stringValue = text
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        controller.searchField = field
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: ClipboardSearchField

        init(parent: ClipboardSearchField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
            parent.onSubmit()
            return true
        }
    }

    final class Field: NSTextField {
        weak var controller: ClipboardPreviewController?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.makeFirstResponder(self)
        }

        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            controller?.searchHasFocus = true
            return true
        }

        override func textDidEndEditing(_ notification: Notification) {
            super.textDidEndEditing(notification)
            controller?.searchHasFocus = false
            if stringValue.isEmpty { controller?.closeSearch() }
        }
    }
}

// MARK: - Classic Circular Trash Button (Lights Up with System Accent Only on Press)

private struct ClipboardTrashButton: View {
    let canClearUnpinned: Bool
    let action: () -> Void

    @State private var hovered = false
    @State private var pressed = false
    @State private var pressFlash = false

    var body: some View {
        let isLit = canClearUnpinned && (pressed || pressFlash)
        Button {
            guard canClearUnpinned else { return }
            pressFlash = true
            action()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                pressFlash = false
            }
        } label: {
            ZStack {
                Circle()
                    .fill(circleFill(isLit: isLit))
                Image(systemName: "trash")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(glyphColor(isLit: isLit))
            }
            .frame(width: 28, height: 28)
            .contentShape(Circle())
            .animation(.easeOut(duration: 0.12), value: isLit)
        }
        .buttonStyle(PressTrackingPlainButtonStyle(isPressed: $pressed))
        .disabled(!canClearUnpinned)
        .onHover { inside in hovered = inside }
        .help(AppStrings.t("Очистить незакреплённые", "Clear Unpinned"))
        .accessibilityLabel(AppStrings.t("Очистить незакреплённые", "Clear Unpinned"))
    }

    private func circleFill(isLit: Bool) -> Color {
        if !canClearUnpinned {
            return Color(nsColor: .labelColor).opacity(0.07)
        }
        if isLit {
            return Color(nsColor: .controlAccentColor)
        }
        return Color(nsColor: .labelColor).opacity(hovered ? 0.19 : 0.11)
    }

    private func glyphColor(isLit: Bool) -> Color {
        if !canClearUnpinned {
            return Color(nsColor: .labelColor).opacity(0.32)
        }
        if isLit {
            return .white
        }
        return Color(nsColor: .labelColor).opacity(hovered ? 0.96 : 0.80)
    }
}

// MARK: - Isolated Hold-Space Photo Preview Overlay (Zero List Re-Renders)

private struct ClipboardSpacePreviewOverlay: View {
    @ObservedObject var previewController: ClipboardPreviewController

    var body: some View {
        let isPreviewing = previewController.previewingEntry != nil
        let backdropVisible = previewController.backdropVisible
        let photoVisible = previewController.photoVisible

        ZStack {
            // Phase 1: permanently mounted full-window dimming backdrop (always darkens FIRST, never scales)
            Color.black
                .opacity(backdropVisible ? 0.58 : 0.0)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .animation(
                    backdropVisible ? .easeOut(duration: 0.065) : .easeOut(duration: 0.11),
                    value: backdropVisible
                )

            // Phase 2: permanently mounted container so newly inserted images ALWAYS start at opacity 0
            // and snappily bloom in right AFTER the dark backdrop leads in.
            ZStack {
                if let img = previewController.previewImage,
                   let imgID = previewController.previewImageEntryID,
                   !isPreviewing || previewController.previewingEntry?.id == imgID {
                    Image(nsImage: img)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .shadow(color: Color.black.opacity(0.45), radius: 20, y: 8)
                        .frame(maxWidth: 616, maxHeight: 472)
                        .padding(24)
                        .id(imgID)
                        .transition(.identity)
                } else if photoVisible {
                    ProgressView()
                        .controlSize(.regular)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .scaleEffect(photoVisible ? 1.0 : 0.94)
            .opacity(photoVisible ? 1.0 : 0.0)
            .allowsHitTesting(false)
            .animation(
                photoVisible
                    ? .spring(response: 0.17, dampingFraction: 0.88)
                    : .easeIn(duration: 0.09),
                value: photoVisible
            )
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Horizontally Scrollable Pinned Mini-Tiles Strip (120Hz AppKit, Soft Horizontal Edge Fade)

private struct PinnedClipboardStrip: NSViewRepresentable {
    let entries: [ClipboardEntry]
    let imageURLProvider: (ClipboardEntry) -> URL?
    let onHoverChanged: (ClipboardEntry?) -> Void
    let interaction: ClipboardInteraction
    let onUnpin: (ClipboardEntry) -> Void

    func makeNSView(context: Context) -> HorizontalPinnedStripContainer {
        let view = HorizontalPinnedStripContainer()
        view.update(
            entries: entries,
            imageURLProvider: imageURLProvider,
            onHoverChanged: onHoverChanged,
            interaction: interaction,
            onUnpin: onUnpin
        )
        return view
    }

    func updateNSView(_ nsView: HorizontalPinnedStripContainer, context: Context) {
        nsView.update(
            entries: entries,
            imageURLProvider: imageURLProvider,
            onHoverChanged: onHoverChanged,
            interaction: interaction,
            onUnpin: onUnpin
        )
    }

    static func dismantleNSView(_ nsView: HorizontalPinnedStripContainer, coordinator: ()) {
        nsView.clearHoverOnTeardown()
    }
}

private final class HorizontalTileScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        let dx = abs(event.scrollingDeltaX)
        let dy = abs(event.scrollingDeltaY)
        // Let native trackpad horizontal gestures handle themselves at 120Hz;
        // translate vertical mouse-wheel scrolling into smooth horizontal movement over the pinned strip.
        if dx >= dy || dy < 0.01 {
            super.scrollWheel(with: event)
            return
        }
        guard let doc = documentView else {
            super.scrollWheel(with: event)
            return
        }
        let maxX = max(0, doc.bounds.width - contentView.bounds.width)
        guard maxX > 0.5 else {
            super.scrollWheel(with: event)
            return
        }
        let step = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 14.0
        let currentX = contentView.bounds.origin.x
        let nextX = min(max(0, currentX - step), maxX)
        contentView.scroll(to: NSPoint(x: nextX, y: 0))
        reflectScrolledClipView(contentView)
    }
}

private final class HorizontalPinnedStripContainer: NSView {
    private static let tileWidth: CGFloat = 142
    private static let tileHeight: CGFloat = 48
    private static let tileSpacing: CGFloat = 8
    private static let horizontalInset: CGFloat = 11
    private static let verticalInset: CGFloat = 9
    private static let leftFadeWidth: CGFloat = 18
    private static let rightFadeWidth: CGFloat = 22

    private let scrollView = HorizontalTileScrollView()
    private let documentContainer = NSView()
    private let fadeMaskLayer = CAGradientLayer()
    private nonisolated(unsafe) var observers: [NSObjectProtocol] = []

    private var entries: [ClipboardEntry] = []
    private var tileViews: [UUID: PinnedClipboardTileView] = [:]
    private var interaction: ClipboardInteraction?
    private var imageURLProvider: ((ClipboardEntry) -> URL?)?
    private var renderedRange = 0..<0
    private var adjustingDocument = false
    private var onHoverChanged: ((ClipboardEntry?) -> Void)?
    private var onUnpin: ((ClipboardEntry) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true

        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.horizontalScrollElasticity = .none
        scrollView.verticalScrollElasticity = .none
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.wantsLayer = true
        scrollView.contentView.drawsBackground = false
        scrollView.contentView.wantsLayer = true
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        documentContainer.wantsLayer = true
        scrollView.documentView = documentContainer

        addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        fadeMaskLayer.startPoint = CGPoint(x: 0, y: 0.5)
        fadeMaskLayer.endPoint = CGPoint(x: 1, y: 0.5)
        layer?.mask = fadeMaskLayer

        let nc = NotificationCenter.default
        observers.append(
            nc.addObserver(forName: NSView.boundsDidChangeNotification, object: scrollView.contentView, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.adjustingDocument else { return }
                    self.updateTiles()
                    self.updateHorizontalFade()
                    self.syncHoverWithCurrentPointer()
                }
            }
        )
        observers.append(
            nc.addObserver(forName: NSScrollView.willStartLiveScrollNotification, object: scrollView, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    for tile in self.tileViews.values { tile.clearPressState() }
                }
            }
        )
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        for obs in observers {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    override func mouseDown(with event: NSEvent) { interaction?.clickEmpty() }

    func clearHoverOnTeardown() {
        onHoverChanged?(nil)
    }

    override func layout() {
        super.layout()
        updateTiles()
        updateHorizontalFade()
    }

    func update(
        entries: [ClipboardEntry],
        imageURLProvider: @escaping (ClipboardEntry) -> URL?,
        onHoverChanged: @escaping (ClipboardEntry?) -> Void,
        interaction: ClipboardInteraction,
        onUnpin: @escaping (ClipboardEntry) -> Void
    ) {
        self.onHoverChanged = onHoverChanged
        self.onUnpin = onUnpin
        self.imageURLProvider = imageURLProvider
        self.interaction = interaction
        if self.entries.elementsEqual(entries, by: { $0.id == $1.id }) {
            for tile in tileViews.values { tile.interaction = interaction }
            return
        }

        self.entries = entries
        renderedRange = 0..<0
        let x = scrollView.contentView.bounds.minX
        let width = Self.horizontalInset * 2 + CGFloat(entries.count) * Self.tileWidth
            + CGFloat(max(0, entries.count - 1)) * Self.tileSpacing
        adjustingDocument = true
        documentContainer.setFrameSize(NSSize(width: width, height: Self.tileHeight + Self.verticalInset * 2))
        let clamped = max(0, min(x, width - scrollView.contentView.bounds.width))
        scrollView.contentView.scroll(to: NSPoint(x: clamped, y: 0))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        adjustingDocument = false
        updateTiles(force: true)
        updateHorizontalFade()
        DispatchQueue.main.async { [weak self] in self?.syncHoverWithCurrentPointer() }
    }

    // Keep a one-tile buffer on either side. Only entering tiles need icons or layout.
    private var activeTile: UUID?

    private func updateTiles(force: Bool = false) {
        guard !adjustingDocument, !entries.isEmpty else { return }
        let clip = scrollView.contentView.bounds
        let step = Self.tileWidth + Self.tileSpacing
        let first = max(0, min(entries.count, Int(floor((clip.minX - Self.horizontalInset) / step)) - 1))
        let end = min(entries.count, max(first, Int(ceil((clip.maxX - Self.horizontalInset) / step)) + 1))
        let range = first..<end
        guard force || range != renderedRange else { return }
        renderedRange = range
        var previous = tileViews
        tileViews.removeAll(keepingCapacity: true)
        for index in range {
            let entry = entries[index]
            let x = Self.horizontalInset + CGFloat(index) * step
            let frame = NSRect(x: x, y: Self.verticalInset, width: Self.tileWidth, height: Self.tileHeight)
            let tile: PinnedClipboardTileView
            if let existing = previous.removeValue(forKey: entry.id) {
                tile = existing
                if tile.frame != frame { tile.frame = frame }
            } else {
                tile = PinnedClipboardTileView(frame: frame)
                tile.configure(
                    entry: entry, imageURL: imageURLProvider?(entry),
                    onHoverChanged: { [weak self] hovered in
                        guard let self, hovered || self.activeTile == entry.id else { return }
                        self.activeTile = hovered ? entry.id : nil
                        self.onHoverChanged?(hovered ? entry : nil)
                    },
                    onUnpin: { [weak self] in self?.onUnpin?(entry) }
                )
                documentContainer.addSubview(tile)
            }
            tile.interaction = interaction
            tileViews[entry.id] = tile
        }
        for tile in previous.values { tile.removeFromSuperview() }
    }

    private func syncHoverWithCurrentPointer() {
        guard let window, window.isVisible else { return }
        let pt = window.mouseLocationOutsideOfEventStream
        let clip = scrollView.contentView
        let insideStrip = clip.bounds.contains(clip.convert(pt, from: nil))
        let docPoint = documentContainer.convert(pt, from: nil)
        var active: ClipboardEntry?
        for index in renderedRange {
            let entry = entries[index]
            guard let tile = tileViews[entry.id] else { continue }
            let inside = insideStrip && tile.frame.contains(docPoint)
            tile.syncHoverState(inside, windowPoint: pt)
            if inside { active = entry }
        }
        activeTile = active?.id
        onHoverChanged?(active)
    }

    private func updateHorizontalFade() {
        let w = bounds.width
        let h = bounds.height
        guard w > 4, h > 4 else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fadeMaskLayer.frame = bounds

        let docW = documentContainer.bounds.width
        let clipBounds = scrollView.contentView.bounds
        let maxScrollX = max(0, docW - clipBounds.width)
        let currentX = max(0, min(clipBounds.origin.x, maxScrollX))

        let leftFade = min(1.0, max(0.0, currentX / 12.0))
        let rightFade = min(1.0, max(0.0, (maxScrollX - currentX) / 12.0))

        let leftStop = min(0.42, (Self.leftFadeWidth / w) * leftFade)
        let rightStop = max(0.58, 1.0 - (Self.rightFadeWidth / w) * rightFade)

        let clear = NSColor.black.withAlphaComponent(0).cgColor
        let opaque = NSColor.black.cgColor
        let leftEdgeColor = leftFade > 0.01 ? clear : opaque
        let rightEdgeColor = rightFade > 0.01 ? clear : opaque

        fadeMaskLayer.colors = [leftEdgeColor, opaque, opaque, rightEdgeColor]
        fadeMaskLayer.locations = [
            0.0,
            NSNumber(value: Double(leftStop)),
            NSNumber(value: Double(rightStop)),
            1.0
        ]
        CATransaction.commit()
    }
}

private final class PinnedClipboardTileView: NSView {
    private static let titleFont = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
    private static let subtitleFont = NSFont.systemFont(ofSize: 10.5, weight: .regular)
    private static let pinBadgeIcon = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 8.5, weight: .semibold))
    private static let fallbackPhotoIcon = NSImage(systemSymbolName: "photo", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
    private static let fallbackVideoIcon = NSImage(systemSymbolName: "film", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
    private static let fallbackFileIcon = NSImage(systemSymbolName: "doc.fill", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
    private static let badgeShadowPath = CGPath(
        roundedRect: CGRect(x: 0, y: 0, width: 13, height: 13),
        cornerWidth: 3.5,
        cornerHeight: 3.5,
        transform: nil
    )

    private let previewCluster = NSView()
    private let thumbClipView = NSView()
    private let thumbView = NSImageView()
    private let appBadgeView = NSImageView()

    private let textStack = NSStackView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")

    private let pinGlyph = NSImageView()
    private let unpinBtn = CellPillButton(
        symbol: "pin.slash.fill",
        size: 18,
        iconSize: 8.5,
        accent: false,
        tooltip: AppStrings.t("Открепить", "Unpin")
    )

    private var thumbWidthConstraint: NSLayoutConstraint!
    private var thumbHeightConstraint: NSLayoutConstraint!
    private var trackingArea: NSTrackingArea?

    private var representedEntryID: UUID?
    private var isHovered = false
    private var isPressed = false
    private var press: NSEvent?
    var interaction: ClipboardInteraction? {
        didSet {
            guard let id = representedEntryID,
                  oldValue?.selected.contains(id) != interaction?.selected.contains(id) else { return }
            updateVisualState()
        }
    }
    private var onHoverChanged: ((Bool) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        NotificationCenter.default.addObserver(self, selector: #selector(systemColorsChanged(_:)),
                                               name: NSColor.systemColorsDidChangeNotification, object: nil)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous

        previewCluster.translatesAutoresizingMaskIntoConstraints = false
        previewCluster.wantsLayer = true
        previewCluster.layer?.masksToBounds = false

        thumbClipView.translatesAutoresizingMaskIntoConstraints = false
        thumbClipView.wantsLayer = true
        thumbClipView.layer?.cornerRadius = 4.5
        thumbClipView.layer?.cornerCurve = .continuous
        thumbClipView.layer?.masksToBounds = true

        thumbView.translatesAutoresizingMaskIntoConstraints = false
        thumbView.imageScaling = .scaleProportionallyUpOrDown
        thumbClipView.addSubview(thumbView)

        appBadgeView.translatesAutoresizingMaskIntoConstraints = false
        appBadgeView.imageScaling = .scaleProportionallyUpOrDown
        appBadgeView.wantsLayer = true
        appBadgeView.layer?.shadowColor = NSColor.black.cgColor
        appBadgeView.layer?.shadowOpacity = 0.35
        appBadgeView.layer?.shadowRadius = 1.5
        appBadgeView.layer?.shadowOffset = CGSize(width: 0, height: -0.8)
        appBadgeView.layer?.shadowPath = Self.badgeShadowPath

        previewCluster.addSubview(thumbClipView)
        previewCluster.addSubview(appBadgeView)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = Self.titleFont
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.usesSingleLineMode = true
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.font = Self.subtitleFont
        subtitleLabel.textColor = NSColor.labelColor.withAlphaComponent(0.55)
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.maximumNumberOfLines = 1
        subtitleLabel.usesSingleLineMode = true
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 1
        textStack.addArrangedSubview(titleLabel)
        textStack.addArrangedSubview(subtitleLabel)

        pinGlyph.translatesAutoresizingMaskIntoConstraints = false
        pinGlyph.image = Self.pinBadgeIcon

        unpinBtn.isHidden = true

        addSubview(previewCluster)
        addSubview(textStack)
        addSubview(pinGlyph)
        addSubview(unpinBtn)

        thumbWidthConstraint = thumbClipView.widthAnchor.constraint(equalToConstant: 28)
        thumbHeightConstraint = thumbClipView.heightAnchor.constraint(equalToConstant: 24)

        NSLayoutConstraint.activate([
            previewCluster.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            previewCluster.centerYAnchor.constraint(equalTo: centerYAnchor),
            previewCluster.widthAnchor.constraint(equalToConstant: 30),
            previewCluster.heightAnchor.constraint(equalToConstant: 28),

            thumbClipView.centerXAnchor.constraint(equalTo: previewCluster.centerXAnchor, constant: -1),
            thumbClipView.centerYAnchor.constraint(equalTo: previewCluster.centerYAnchor),
            thumbWidthConstraint,
            thumbHeightConstraint,

            thumbView.leadingAnchor.constraint(equalTo: thumbClipView.leadingAnchor),
            thumbView.trailingAnchor.constraint(equalTo: thumbClipView.trailingAnchor),
            thumbView.topAnchor.constraint(equalTo: thumbClipView.topAnchor),
            thumbView.bottomAnchor.constraint(equalTo: thumbClipView.bottomAnchor),

            appBadgeView.widthAnchor.constraint(equalToConstant: 13),
            appBadgeView.heightAnchor.constraint(equalToConstant: 13),
            appBadgeView.trailingAnchor.constraint(equalTo: previewCluster.trailingAnchor, constant: 2),
            appBadgeView.bottomAnchor.constraint(equalTo: previewCluster.bottomAnchor, constant: 1.5),

            textStack.leadingAnchor.constraint(equalTo: previewCluster.trailingAnchor, constant: 8),
            textStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            textStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24),
            subtitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10),

            pinGlyph.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            pinGlyph.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),

            unpinBtn.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            unpinBtn.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5)
        ])

        updateVisualState()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let ta = trackingArea { removeTrackingArea(ta) }
        trackingArea = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        if let ta = trackingArea { addTrackingArea(ta) }
    }

    // CALayer stores a resolved CGColor, so refresh it even if light/dark mode stays the same.
    @objc private func systemColorsChanged(_ notification: Notification) {
        updateVisualState()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateVisualState()
    }

    func configure(
        entry: ClipboardEntry,
        imageURL: URL?,
        onHoverChanged: @escaping (Bool) -> Void,
        onUnpin: @escaping () -> Void
    ) {
        representedEntryID = entry.id
        self.onHoverChanged = onHoverChanged
        unpinBtn.onClick = onUnpin

        titleLabel.stringValue = entry.spotlightTitle
        subtitleLabel.stringValue = ClipboardThumbnailCache.shared.typeLabel(for: entry) { [weak self, id = entry.id] in
            guard let self, self.representedEntryID == id else { return }
            self.subtitleLabel.stringValue = AppStrings.t("Папка", "Folder")
        }
        toolTip = titleLabel.stringValue

        let expectedID = entry.id

        if let cachedBadge = ClipboardThumbnailCache.shared.cachedSourceAppIcon(for: entry.sourceBundleID) {
            appBadgeView.image = cachedBadge
            appBadgeView.isHidden = false
        } else {
            appBadgeView.image = nil
            appBadgeView.isHidden = true
            if let bid = entry.sourceBundleID, !bid.isEmpty {
                ClipboardThumbnailCache.shared.loadSourceAppIcon(for: bid) { [weak self] badge in
                    guard let self, self.representedEntryID == expectedID, let badge else { return }
                    self.appBadgeView.image = badge
                    self.appBadgeView.isHidden = false
                }
            }
        }

        if entry.kind == .text {
            thumbWidthConstraint.constant = 20
            thumbHeightConstraint.constant = 24
            thumbClipView.layer?.cornerRadius = 0
            thumbClipView.layer?.masksToBounds = false
            thumbView.image = ClipboardThumbnailCache.shared.textDocumentIcon
        } else {
            let isMedia = entry.hasImagePreview || entry.hasVideoPreview
            thumbWidthConstraint.constant = isMedia ? 28 : 24
            thumbHeightConstraint.constant = 24
            thumbClipView.layer?.cornerRadius = isMedia ? 4.5 : 0
            thumbClipView.layer?.masksToBounds = isMedia

            if let cached = ClipboardThumbnailCache.shared.cachedImage(for: entry.id.uuidString) {
                thumbView.image = cached
            } else {
                thumbView.image = entry.hasVideoPreview
                    ? Self.fallbackVideoIcon
                    : (entry.hasImagePreview ? Self.fallbackPhotoIcon : Self.fallbackFileIcon)
                ClipboardThumbnailCache.shared.loadThumbnail(for: entry, imageURL: imageURL) { [weak self] img in
                    guard let self, self.representedEntryID == expectedID, let img else { return }
                    self.thumbView.image = img
                }
            }
        }

        updateVisualState()
    }

    func clearPressState() {
        press = nil
        if isPressed {
            isPressed = false
            updateVisualState()
        }
    }

    /// Re-syncs tile & unpin button hover immediately after tiles shift under a stationary pointer.
    func syncHoverState(_ hovered: Bool, windowPoint: NSPoint) {
        guard hovered || isHovered || isPressed else { return }
        isHovered = hovered
        if !hovered && press == nil {
            isPressed = false
        }
        updateVisualState()
        layoutSubtreeIfNeeded()
        unpinBtn.syncHoverWithPointer(windowPoint: hovered ? windowPoint : nil)
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateVisualState()
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        if press == nil {
            isPressed = false
        }
        updateVisualState()
        onHoverChanged?(false)
    }

    override func mouseDown(with event: NSEvent) {
        press = event
        isPressed = true
        updateVisualState()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let down = press, let id = representedEntryID,
              ClipboardInteraction.shouldDrag(from: down, to: event) else { return }
        clearPressState()
        interaction?.drag(id, self, down, event)
    }

    override func mouseUp(with event: NSEvent) {
        guard let down = press else { return }
        clearPressState()
        if let id = representedEntryID, bounds.contains(convert(event.locationInWindow, from: nil)) {
            interaction?.click(id, down)
        }
    }

    private func updateVisualState() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let selected = representedEntryID.flatMap { interaction?.selected.contains($0) } ?? false
            let lit = isPressed || selected
            pinGlyph.contentTintColor = .controlAccentColor
            pinGlyph.image = selected ? NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil) : Self.pinBadgeIcon
            titleLabel.textColor = .labelColor
            subtitleLabel.textColor = NSColor.labelColor.withAlphaComponent(0.7)
            if lit {
                ClipboardInteraction.highlight(layer, pressed: isPressed)
            } else if isHovered {
                layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.145).cgColor
                layer?.borderColor = nil
                layer?.borderWidth = 0
            } else {
                layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.075).cgColor
                layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.11).cgColor
                layer?.borderWidth = 0.5
            }
        }
        CATransaction.commit()

        unpinBtn.isHidden = !isHovered
        pinGlyph.isHidden = isHovered
    }
}

// MARK: - 120Hz Native AppKit NSTableView for Spotlight Clipboard Rows

private struct NativeClipboardTableView: NSViewRepresentable {
    let entries: [ClipboardEntry]
    let imageURLProvider: (ClipboardEntry) -> URL?
    let onHoverChanged: (ClipboardEntry?) -> Void
    let interaction: ClipboardInteraction

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> SoftEdgeScrollContainer {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.verticalScrollElasticity = .none
        scroll.horizontalScrollElasticity = .none
        scroll.usesPredominantAxisScrolling = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.wantsLayer = true
        scroll.contentView.drawsBackground = false
        scroll.contentView.wantsLayer = true

        let table = HoverClipboardTableView()
        table.headerView = nil
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .none
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.rowHeight = 56
        table.usesAutomaticRowHeights = false
        table.style = .plain
        table.allowsEmptySelection = true
        table.wantsLayer = true

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("ClipboardCol"))
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)

        let coord = context.coordinator
        table.dataSource = coord
        table.delegate = coord
        table.onHoverRowChanged = { [weak coord] row in
            coord?.updateHoveredRow(row)
        }
        table.onPressedRowChanged = { [weak coord] row in
            coord?.updatePressedRow(row)
        }
        table.onRowClicked = { [weak coord] row, down in
            guard let coord, coord.items.indices.contains(row) else { return }
            coord.parent.interaction.click(coord.items[row].id, down)
        }
        table.onEmptyClicked = { [weak coord] in coord?.parent.interaction.clickEmpty() }
        table.onRowDragged = { [weak coord] row, view, down, event in
            guard let coord, coord.items.indices.contains(row) else { return }
            coord.parent.interaction.drag(coord.items[row].id, view, down, event)
        }

        scroll.documentView = table
        coord.tableView = table
        coord.scrollView = scroll
        coord.observeLiveScroll(of: scroll)
        coord.updateEntries(entries)

        DispatchQueue.main.async { [weak coord] in coord?.syncHoverWithCurrentPointer() }
        let container = SoftEdgeScrollContainer(scrollView: scroll, topFadeHeight: 14, bottomFadeHeight: 20)
        container.observeDocument(table)
        return container
    }

    func updateNSView(_ container: SoftEdgeScrollContainer, context: Context) {
        let changed = context.coordinator.parent.interaction.selected != interaction.selected
        context.coordinator.parent = self
        if context.coordinator.updateEntries(entries) {
            container.updateEdgeFade()
        } else {
            if changed { context.coordinator.refreshSelection() }
            context.coordinator.refreshVisibleTimestampsIfNeeded()
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var parent: NativeClipboardTableView
        weak var tableView: HoverClipboardTableView?
        weak var scrollView: NSScrollView?

        private(set) var items: [ClipboardEntry] = []
        private var hoveredRow: Int = -1
        private var pressedRow: Int = -1
        private var isLiveScrolling = false
        private var lastTimestampRefresh = Date()
        private nonisolated(unsafe) var scrollObservers: [NSObjectProtocol] = []

        init(parent: NativeClipboardTableView) {
            self.parent = parent
        }

        deinit {
            for obs in scrollObservers {
                NotificationCenter.default.removeObserver(obs)
            }
        }

        func observeLiveScroll(of scroll: NSScrollView) {
            let nc = NotificationCenter.default
            // Wheel mice and scroll bars need not send the two live-scroll notifications.
            scroll.contentView.postsBoundsChangedNotifications = true
            scrollObservers.append(
                nc.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.syncHoverWithCurrentPointer() }
                }
            )
            scrollObservers.append(
                nc.addObserver(forName: NSScrollView.willStartLiveScrollNotification, object: scroll, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.isLiveScrolling = true
                        self?.updateHoveredRow(-1)
                        self?.tableView?.clearPressState()
                        self?.updatePressedRow(-1)
                    }
                }
            )
            scrollObservers.append(
                nc.addObserver(forName: NSScrollView.didEndLiveScrollNotification, object: scroll, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.isLiveScrolling = false
                        self?.syncHoverWithCurrentPointer()
                    }
                }
            )
        }

        /// Fast O(N) identity + pin-state comparison avoids deep-comparing multi-KB text payloads.
        private static func matchesSnapshot(_ a: [ClipboardEntry], _ b: [ClipboardEntry]) -> Bool {
            guard a.count == b.count else { return false }
            for i in a.indices {
                if a[i].id != b[i].id || a[i].pinned != b[i].pinned {
                    return false
                }
            }
            return true
        }

        @discardableResult
        func updateEntries(_ next: [ClipboardEntry]) -> Bool {
            guard !Self.matchesSnapshot(next, items) else { return false }
            items = next
            lastTimestampRefresh = Date()
            let hadHover = (hoveredRow != -1)
            pressedRow = -1
            hoveredRow = -1
            tableView?.clearPressState()
            tableView?.reloadData()
            tableView?.layoutSubtreeIfNeeded()
            syncHoverWithCurrentPointer()
            if hadHover && hoveredRow == -1 {
                parent.onHoverChanged(nil)
            }
            // Re-sync after SwiftUI finishes any sibling height transition (e.g. pinned strip appearing/disappearing)
            DispatchQueue.main.async { [weak self] in
                self?.syncHoverWithCurrentPointer()
            }
            return true
        }

        /// Keeps the next row active immediately under a stationary pointer
        /// after pinning or deleting an item, without requiring the user to wiggle the mouse.
        func syncHoverWithCurrentPointer() {
            guard !isLiveScrolling,
                  let tableView,
                  let window = tableView.window, window.isVisible else {
                return
            }
            let ptInWindow = window.mouseLocationOutsideOfEventStream
            let ptInTable = tableView.convert(ptInWindow, from: nil)
            guard tableView.visibleRect.contains(ptInTable) else {
                updateHoveredRow(-1)
                return
            }
            let r = tableView.row(at: ptInTable)
            updateHoveredRow(r)
        }

        func refreshVisibleTimestampsIfNeeded() {
            let now = Date()
            guard now.timeIntervalSince(lastTimestampRefresh) >= 15, let tableView else { return }
            lastTimestampRefresh = now
            let visible = tableView.rows(in: tableView.visibleRect)
            guard visible.location != NSNotFound, visible.length > 0 else { return }
            for row in visible.location..<(visible.location + visible.length) {
                guard items.indices.contains(row),
                      let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? ClipboardRowCellView else {
                    continue
                }
                cell.updateTimeText(ClipboardEntry.shortRelativeTime(for: items[row].copiedAt, now: now))
            }
        }

        func updateHoveredRow(_ nextRow: Int) {
            let clamped = isLiveScrolling ? -1 : nextRow
            guard clamped != hoveredRow else { return }
            let old = hoveredRow
            hoveredRow = clamped
            if old >= 0, let cell = tableView?.view(atColumn: 0, row: old, makeIfNecessary: false) as? ClipboardRowCellView {
                cell.setHovered(false)
            }
            if clamped >= 0, let cell = tableView?.view(atColumn: 0, row: clamped, makeIfNecessary: false) as? ClipboardRowCellView {
                cell.setHovered(true)
            }
            let hoveredEntry: ClipboardEntry? = items.indices.contains(clamped) ? items[clamped] : nil
            parent.onHoverChanged(hoveredEntry)
        }

        func updatePressedRow(_ nextRow: Int) {
            guard nextRow != pressedRow else { return }
            let old = pressedRow
            pressedRow = nextRow
            if old >= 0, let cell = tableView?.view(atColumn: 0, row: old, makeIfNecessary: false) as? ClipboardRowCellView {
                cell.setPressed(false)
            }
            if nextRow >= 0, let cell = tableView?.view(atColumn: 0, row: nextRow, makeIfNecessary: false) as? ClipboardRowCellView {
                cell.setPressed(true)
            }
        }

        func refreshSelection() {
            guard let tableView else { return }
            let rows = tableView.rows(in: tableView.visibleRect)
            guard rows.location != NSNotFound else { return }
            for row in rows.location..<NSMaxRange(rows) where items.indices.contains(row) {
                let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? ClipboardRowCellView
                cell?.setSelected(parent.interaction.selected.contains(items[row].id))
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int {
            items.count
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard items.indices.contains(row) else { return nil }
            let entry = items[row]
            let cellID = NSUserInterfaceItemIdentifier("SpotlightClipboardRowCell")
            let cell = (tableView.makeView(withIdentifier: cellID, owner: self) as? ClipboardRowCellView)
                ?? ClipboardRowCellView(identifier: cellID)

            let timeText = ClipboardEntry.shortRelativeTime(for: entry.copiedAt)
            let imageURL = parent.imageURLProvider(entry)

            cell.configure(
                entry: entry,
                timeText: timeText,
                imageURL: imageURL,
                isHovered: row == hoveredRow,
                isPressed: row == pressedRow,
                isSelected: parent.interaction.selected.contains(entry.id)
            )
            return cell
        }
    }
}

private final class HoverClipboardTableView: NSTableView {
    private var trackingArea: NSTrackingArea?
    private var trackingPressRow: Int = -1
    private var press: NSEvent?

    var onHoverRowChanged: ((Int) -> Void)?
    var onPressedRowChanged: ((Int) -> Void)?
    var onRowClicked: ((Int, NSEvent) -> Void)?
    var onEmptyClicked: (() -> Void)?
    var onRowDragged: ((Int, NSView, NSEvent, NSEvent) -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// Rows work with the mouse alone, so the search keeps the keyboard.
    override var acceptsFirstResponder: Bool { false }

    func clearPressState() {
        trackingPressRow = -1
        press = nil
        onPressedRowChanged?(-1)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let ta = trackingArea { removeTrackingArea(ta) }
        trackingArea = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        if let ta = trackingArea { addTrackingArea(ta) }
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        onHoverRowChanged?(row(at: pt))
    }

    override func mouseExited(with event: NSEvent) {
        onHoverRowChanged?(-1)
    }

    override func mouseDown(with event: NSEvent) {
        let r = row(at: convert(event.locationInWindow, from: nil))
        guard r >= 0 else { onEmptyClicked?(); return }
        onHoverRowChanged?(r)
        trackingPressRow = r
        press = event
        onPressedRowChanged?(r)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let down = press, ClipboardInteraction.shouldDrag(from: down, to: event) else { return }
        let target = trackingPressRow
        clearPressState()
        onRowDragged?(target, self, down, event)
    }

    override func mouseUp(with event: NSEvent) {
        guard let down = press else { return }
        let target = trackingPressRow
        clearPressState()
        if row(at: convert(event.locationInWindow, from: nil)) == target {
            onRowClicked?(target, down)
        }
    }
}

// MARK: - Compact history rows. Actions live in the detail pane, so hovering never shifts the title.

private final class ClipboardRowCellView: NSTableCellView {
    private let bgLayer = CALayer()
    private let tile = NSView()
    private let thumb = NSImageView()
    private let check = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let subtitle = NSTextField(labelWithString: "")
    private var representedID: UUID?
    private var source = ""
    private var time = ""
    private var hovered = false
    private var pressed = false
    private var selected = false
    private var tone = NSColor.labelColor

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        wantsLayer = true
        bgLayer.cornerRadius = 13
        bgLayer.cornerCurve = .continuous
        layer?.addSublayer(bgLayer)
        tile.wantsLayer = true
        tile.layer?.masksToBounds = true
        tile.layer?.cornerRadius = 9
        tile.layer?.cornerCurve = .continuous
        tile.addSubview(thumb)
        thumb.imageScaling = .scaleProportionallyUpOrDown
        check.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 18, weight: .regular))
        title.font = .systemFont(ofSize: 13.5, weight: .semibold)
        subtitle.font = .systemFont(ofSize: 12, weight: .medium)
        for label in [title, subtitle] {
            label.maximumNumberOfLines = 1
            label.usesSingleLineMode = true
            label.lineBreakMode = .byTruncatingTail
        }
        for view in [tile, title, subtitle, check] { addSubview(view) }
        NotificationCenter.default.addObserver(self, selector: #selector(updateColors),
                                               name: NSColor.systemColorsDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bgLayer.frame = bounds.insetBy(dx: 11, dy: 0.5)
        let mid = bounds.midY
        tile.frame = NSRect(x: 21, y: mid - 17, width: 34, height: 34)
        check.frame = NSRect(x: bounds.width - 43, y: mid - 11, width: 22, height: 22)
        let width = max(0, bounds.width - (selected ? 116 : 87))
        title.frame = NSRect(x: 65, y: mid + (isFlipped ? -18 : 0), width: width, height: 18)
        subtitle.frame = NSRect(x: 65, y: mid + (isFlipped ? 2 : -18), width: width, height: 16)
        CATransaction.commit()
    }

    func configure(entry: ClipboardEntry, timeText: String, imageURL: URL?, isHovered: Bool,
                   isPressed: Bool, isSelected: Bool) {
        hovered = isHovered
        pressed = isPressed
        selected = isSelected
        needsLayout = true
        defer { updateColors() }
        if representedID == entry.id { updateTimeText(timeText); return }
        representedID = entry.id
        title.stringValue = entry.historyTitle
        title.lineBreakMode = entry.kind == .files ? .byTruncatingMiddle : .byTruncatingTail
        let cache = ClipboardThumbnailCache.shared
        source = cache.sourceName(entry.sourceBundleID) { [weak self, id = entry.id] name in
            guard let self, self.representedID == id else { return }
            self.source = name
            self.updateTimeText(self.time)
        } ?? entry.compactType
        updateTimeText(timeText)
        let symbol: String
        if entry.kind == .text {
            symbol = entry.isWebLink ? "link" : "text.alignleft"
            tone = entry.isWebLink ? .systemCyan : .labelColor
        } else if entry.hasImagePreview || entry.hasVideoPreview {
            symbol = entry.hasVideoPreview ? "film" : "photo"
            tone = .systemBlue
        } else if entry.filePaths?.first?.lowercased().hasSuffix(".pdf") == true {
            symbol = "doc.richtext"
            tone = .systemRed
        } else {
            symbol = "doc"
            tone = .systemBlue
        }
        thumb.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 16, weight: .medium))
        thumb.contentTintColor = tone
        thumb.frame = NSRect(x: 7, y: 7, width: 20, height: 20)
        guard entry.kind != .text, symbol != "doc.richtext" else { return }
        if let hit = cache.cachedImage(for: entry.id.uuidString) {
            show(hit, media: entry.hasImagePreview || entry.hasVideoPreview)
        } else {
            cache.loadThumbnail(for: entry, imageURL: imageURL) { [weak self, id = entry.id] image in
                guard let self, self.representedID == id, let image else { return }
                self.show(image, media: entry.hasImagePreview || entry.hasVideoPreview)
            }
        }
    }

    private func show(_ image: NSImage, media: Bool) {
        let size = image.size
        let scale = 34 / max(1, min(size.width, size.height))
        thumb.contentTintColor = nil
        thumb.image = image
        thumb.frame = media ? NSRect(x: 17 - size.width * scale / 2, y: 17 - size.height * scale / 2,
                                      width: size.width * scale, height: size.height * scale)
                             : NSRect(x: 3, y: 3, width: 28, height: 28)
    }

    func updateTimeText(_ value: String) {
        time = value
        var display = value
        if AppStrings.isRussian, let suffix = value.last, let number = Int(value.dropLast()) {
            display = "\(number) " + (suffix == "м" ? "мин" : String(suffix))
        }
        subtitle.stringValue = "\(source)  ·  \(display)"
    }

    func setHovered(_ value: Bool) { hovered = value; updateColors() }
    func setPressed(_ value: Bool) { pressed = value; updateColors() }
    func setSelected(_ value: Bool) {
        guard value != selected else { return }
        selected = value
        needsLayout = true
        updateColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    @objc private func updateColors() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            check.isHidden = !selected
            check.contentTintColor = .controlAccentColor
            subtitle.textColor = NSColor.labelColor.withAlphaComponent(0.68)
            tile.layer?.backgroundColor = tone.withAlphaComponent(0.105).cgColor
            if pressed || selected {
                ClipboardInteraction.highlight(bgLayer, pressed: pressed)
            } else {
                bgLayer.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(hovered ? 0.145 : 0).cgColor
            }
        }
        CATransaction.commit()
    }
}

private final class CellPillButton: NSView {
    private static let symbolCache = NSCache<NSString, NSImage>()

    private let symbolName: String
    private let iconSize: CGFloat
    private let isAccentActive: Bool
    private var isHovered = false
    private let iconView = NSImageView()
    private var trackingArea: NSTrackingArea?
    var onClick: (() -> Void)?

    init(symbol: String, size: CGFloat, iconSize: CGFloat, accent: Bool, tooltip: String) {
        self.symbolName = symbol
        self.iconSize = iconSize
        self.isAccentActive = accent
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        NotificationCenter.default.addObserver(self, selector: #selector(systemColorsChanged(_:)),
                                               name: NSColor.systemColorsDidChangeNotification, object: nil)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = size / 2.0
        toolTip = tooltip

        iconView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconView)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size),
            heightAnchor.constraint(equalToConstant: size),
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        refreshAppearance(forceImage: true)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let ta = trackingArea { removeTrackingArea(ta) }
        trackingArea = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        if let ta = trackingArea { addTrackingArea(ta) }
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        refreshAppearance(forceImage: false)
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        refreshAppearance(forceImage: false)
    }

    func syncHoverWithPointer(windowPoint: NSPoint?) {
        let nextHovered: Bool
        if let windowPoint, !isHidden {
            let local = convert(windowPoint, from: nil)
            nextHovered = bounds.contains(local)
        } else {
            nextHovered = false
        }
        if nextHovered != isHovered {
            isHovered = nextHovered
            refreshAppearance(forceImage: false)
        }
    }

    // CALayer stores a resolved CGColor, so refresh it even if light/dark mode stays the same.
    @objc private func systemColorsChanged(_ notification: Notification) {
        refreshAppearance(forceImage: false)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance(forceImage: false)
    }

    private func refreshAppearance(forceImage: Bool) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let bgAlpha: CGFloat = isHovered ? 0.24 : 0.14
            layer?.backgroundColor = (isAccentActive
                ? NSColor.controlAccentColor.withAlphaComponent(isHovered ? 0.88 : 1.0)
                : NSColor.labelColor.withAlphaComponent(bgAlpha)).cgColor
        }
        if forceImage {
            let cacheKey = "\(symbolName)@\(iconSize)" as NSString
            if let hit = Self.symbolCache.object(forKey: cacheKey) {
                iconView.image = hit
            } else if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: toolTip)?
                .withSymbolConfiguration(.init(pointSize: iconSize, weight: .semibold)) {
                Self.symbolCache.setObject(img, forKey: cacheKey)
                iconView.image = img
            }
        }
        iconView.contentTintColor = isAccentActive
            ? .white
            : NSColor.labelColor.withAlphaComponent(isHovered ? 1.0 : 0.86)
    }

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }
}
