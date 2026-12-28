import AppKit
import SwiftUI

// MARK: - Joulelet-Exact Design System Tokens

public enum JouleStyle {
    /// Unified fixed size for ALL tabs of the main panel so height NEVER changes on tab switch.
    public static let panelWidth: CGFloat = 336
    public static let panelHeight: CGFloat = 472
    public static let panelCornerRadius: CGFloat = 16

    /// Outer padding matches Joulelet's 10pt stack margin + 6pt inner inset (= 16pt visual margin).
    public static let outerPadding: CGFloat = 10
    public static let contentInset: CGFloat = 6
    public static let topPadding: CGFloat = 14
    public static let bottomPadding: CGFloat = 11

    public static let titleFont = Font.system(size: 14.0, weight: .bold)
    public static let headerValueFont = Font.system(size: 13.5, weight: .semibold).monospacedDigit()
    public static let sectionFont = Font.system(size: 12.5, weight: .semibold)
    public static let rowTitleFont = Font.system(size: 13.5, weight: .medium)
    public static let rowRegularFont = Font.system(size: 13.5, weight: .regular)
    public static let subtitleFont = Font.system(size: 12.5, weight: .regular)
    public static let metaFont = Font.system(size: 11.5, weight: .regular)
    public static let badgeFont = Font.system(size: 11.0, weight: .semibold).monospacedDigit()

    public static var dividerColor: Color {
        Color(nsColor: .labelColor).opacity(0.16)
    }

    public static var wellFill: Color {
        Color.primary.opacity(0.065)
    }

    public static var wellBorder: Color {
        Color.primary.opacity(0.10)
    }

    public static var accentColor: Color {
        Color(nsColor: .controlAccentColor)
    }
}

// MARK: - Hairline Divider

public struct JouleDivider: View {
    public init() {}

    public var body: some View {
        Rectangle()
            .fill(JouleStyle.dividerColor)
            .frame(height: 1.0)
            .padding(.horizontal, JouleStyle.contentInset)
    }
}

// MARK: - Joulelet Hover Row

public struct JouleHoverRow<Content: View>: View {
    public let cornerRadius: CGFloat
    public let minHeight: CGFloat
    public let action: (() -> Void)?
    @ViewBuilder public let content: () -> Content

    @State private var hovered = false
    @State private var pressed = false

    public init(
        cornerRadius: CGFloat = 9,
        minHeight: CGFloat = 28,
        action: (() -> Void)? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.cornerRadius = cornerRadius
        self.minHeight = minHeight
        self.action = action
        self.content = content
    }

    public var body: some View {
        let bgAlpha: Double = pressed ? 0.15 : (hovered ? 0.09 : 0.0)
        Group {
            if let action {
                Button(action: action) {
                    rowBody(bgAlpha: bgAlpha)
                }
                .buttonStyle(PressTrackingPlainButtonStyle(isPressed: $pressed))
            } else {
                rowBody(bgAlpha: bgAlpha)
            }
        }
        .onHover { inside in
            if ScrollActivityCoordinator.shared.isScrolling {
                if hovered { hovered = false }
                return
            }
            hovered = inside
        }
    }

    private func rowBody(bgAlpha: Double) -> some View {
        content()
            .padding(.horizontal, JouleStyle.contentInset)
            .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color(nsColor: .labelColor).opacity(bgAlpha))
            )
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

public struct PressTrackingPlainButtonStyle: ButtonStyle {
    @Binding var isPressed: Bool

    public init(isPressed: Binding<Bool>) {
        self._isPressed = isPressed
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onChange(of: configuration.isPressed) { _, newValue in
                isPressed = newValue
            }
    }
}

// MARK: - Sliding Capsule Segmented Bar (Top Tab Bar & Mixer Output Switcher)

public struct CapsuleSegmentItem<ID: Hashable>: Identifiable {
    public let id: ID
    public let symbol: String
    public let label: String
    public let badge: String?

    public init(id: ID, symbol: String, label: String, badge: String? = nil) {
        self.id = id
        self.symbol = symbol
        self.label = label
        self.badge = badge
    }
}

private struct SlidingCapsuleShape: Shape {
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

/// Translucent Control Center / Joulelet capsule switcher (with optional macOS-style ⌘-drag tab reordering).
public struct JouleCapsuleBar<ID: Hashable>: View {
    public let items: [CapsuleSegmentItem<ID>]
    @Binding public var selection: ID
    public var fillWidth: Bool
    public var slotWidth: CGFloat
    public var pillHeight: CGFloat
    public var iconSize: CGFloat
    public var onReorder: ((Int, Int) -> Void)?

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredID: ID?
    @State private var draggingID: ID?
    @State private var dragVisualOffsetX: CGFloat = 0
    @State private var grabDeltaX: CGFloat = 0
    @State private var gestureStarted = false
    @State private var startedWithCommand = false

    public init(
        items: [CapsuleSegmentItem<ID>],
        selection: Binding<ID>,
        fillWidth: Bool = true,
        slotWidth: CGFloat = 52,
        pillHeight: CGFloat = 24,
        iconSize: CGFloat = 12.5,
        onReorder: ((Int, Int) -> Void)? = nil
    ) {
        self.items = items
        self._selection = selection
        self.fillWidth = fillWidth
        self.slotWidth = slotWidth
        self.pillHeight = pillHeight
        self.iconSize = iconSize
        self.onReorder = onReorder
    }

    public var body: some View {
        let spacing: CGFloat = 2
        let count = max(1, items.count)
        let activeIdx = CGFloat(items.firstIndex(where: { $0.id == selection }) ?? 0)
        let activeFill = (scheme == .dark ? Color.white : Color.black).opacity(scheme == .dark ? 0.18 : 0.11)
        let compactWidth = CGFloat(count) * slotWidth + CGFloat(max(0, items.count - 1)) * spacing

        GeometryReader { geo in
            let totalSpacing = spacing * CGFloat(max(0, items.count - 1))
            let actualSlotWidth = max(1, (geo.size.width - totalSpacing) / CGFloat(count))
            let step = actualSlotWidth + spacing
            let isDraggingSelected = (draggingID != nil && draggingID == selection)
            let effectiveActiveIdx = isDraggingSelected
                ? min(max(activeIdx + dragVisualOffsetX / step, 0), CGFloat(max(0, count - 1)))
                : activeIdx

            ZStack {
                SlidingCapsuleShape(activeIndex: effectiveActiveIdx, count: count, spacing: spacing)
                    .fill(activeFill)
                    .frame(height: pillHeight)
                    .animation(
                        (reduceMotion || isDraggingSelected) ? nil : .spring(response: 0.28, dampingFraction: 0.88),
                        value: effectiveActiveIdx
                    )
                    .allowsHitTesting(false)

                HStack(spacing: spacing) {
                    ForEach(items) { item in
                        let isSelected = item.id == selection
                        let isHovered = hoveredID == item.id && draggingID == nil
                        let isDraggingThis = draggingID == item.id

                        slotLabel(
                            item: item,
                            isSelected: isSelected,
                            isHovered: isHovered,
                            isDraggingThis: isDraggingThis
                        )
                        .frame(maxWidth: fillWidth ? .infinity : nil)
                        .frame(width: fillWidth ? nil : slotWidth, height: pillHeight)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color(nsColor: .controlAccentColor).opacity(isDraggingThis ? 0.22 : 0.0))
                        )
                        .contentShape(Capsule())
                        .offset(x: isDraggingThis ? dragVisualOffsetX : 0)
                        .zIndex(isDraggingThis ? 10 : 0)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isSelected)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovered)
                        .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.82), value: isDraggingThis)
                        .onHover { inside in
                            if inside {
                                hoveredID = item.id
                            } else if hoveredID == item.id {
                                hoveredID = nil
                            }
                        }
                        .help(item.label)
                        .accessibilityLabel(item.label)
                        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
                        // The bar is driven by a drag gesture, which VoiceOver and Voice Control cannot perform.
                        .accessibilityAction {
                            if selection != item.id { selection = item.id }
                        }
                    }
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .onChanged { value in
                            handleDragChanged(
                                value,
                                barWidth: geo.size.width,
                                actualSlotWidth: actualSlotWidth,
                                step: step
                            )
                        }
                        .onEnded { value in
                            handleDragEnded(
                                value,
                                barWidth: geo.size.width,
                                step: step
                            )
                        }
                )
            }
        }
        .frame(width: fillWidth ? nil : compactWidth, height: pillHeight)
        .padding(3)
        .background(Color.primary.opacity(0.08), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5))
        .geometryGroup()
    }

    @ViewBuilder
    private func slotLabel(
        item: CapsuleSegmentItem<ID>,
        isSelected: Bool,
        isHovered: Bool,
        isDraggingThis: Bool
    ) -> some View {
        let scale: CGFloat = reduceMotion
            ? 1.0
            : (isDraggingThis ? 1.15 : (isSelected ? 1.06 : (isHovered ? 1.05 : 1.0)))
        HStack(spacing: 4) {
            Image(systemName: item.symbol)
                .font(.system(size: iconSize, weight: (isSelected || isDraggingThis) ? .semibold : .medium))
            if let badge = item.badge, !badge.isEmpty {
                Text(badge)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
            }
        }
        .foregroundStyle(.primary.opacity((isSelected || isDraggingThis) ? 1.0 : (isHovered ? 0.92 : 0.62)))
        .shadow(
            color: Color.accentColor.opacity(isDraggingThis ? 0.42 : (isSelected ? 0.22 : 0)),
            radius: isDraggingThis ? 4 : 2
        )
        .scaleEffect(scale)
    }

    private func slotCenterX(index: Int, actualSlotWidth: CGFloat, step: CGFloat) -> CGFloat {
        CGFloat(index) * step + actualSlotWidth / 2.0
    }

    private func clampedSlotIndex(forX x: CGFloat, step: CGFloat) -> Int {
        guard !items.isEmpty else { return 0 }
        let raw = Int(floor(x / max(1, step)))
        return min(max(raw, 0), items.count - 1)
    }

    private func handleDragChanged(
        _ value: DragGesture.Value,
        barWidth: CGFloat,
        actualSlotWidth: CGFloat,
        step: CGFloat
    ) {
        guard !items.isEmpty else { return }

        if !gestureStarted {
            gestureStarted = true
            startedWithCommand = (onReorder != nil) && NSEvent.modifierFlags.contains(.command)
            if startedWithCommand {
                let startIdx = clampedSlotIndex(forX: value.startLocation.x, step: step)
                draggingID = items[startIdx].id
                grabDeltaX = value.startLocation.x - slotCenterX(index: startIdx, actualSlotWidth: actualSlotWidth, step: step)
                dragVisualOffsetX = 0
            }
        }

        guard startedWithCommand,
              let onReorder,
              let activeDragID = draggingID,
              let currentIdx = items.firstIndex(where: { $0.id == activeDragID }) else {
            return
        }

        let minCenter = slotCenterX(index: 0, actualSlotWidth: actualSlotWidth, step: step) - 4
        let maxCenter = slotCenterX(index: items.count - 1, actualSlotWidth: actualSlotWidth, step: step) + 4
        let draggedCenterX = min(max(value.location.x - grabDeltaX, minCenter), maxCenter)
        let currentCenterX = slotCenterX(index: currentIdx, actualSlotWidth: actualSlotWidth, step: step)

        // Hysteresis of 5pt past slot midpoint avoids jittering when hovering right on a boundary
        var targetIdx = currentIdx
        if currentIdx > 0 {
            let prevMid = (slotCenterX(index: currentIdx - 1, actualSlotWidth: actualSlotWidth, step: step) + currentCenterX) / 2.0
            if draggedCenterX < prevMid - 5.0 {
                targetIdx = currentIdx - 1
            }
        }
        if targetIdx == currentIdx && currentIdx + 1 < items.count {
            let nextMid = (currentCenterX + slotCenterX(index: currentIdx + 1, actualSlotWidth: actualSlotWidth, step: step)) / 2.0
            if draggedCenterX > nextMid + 5.0 {
                targetIdx = currentIdx + 1
            }
        }

        if targetIdx != currentIdx {
            withAnimation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.84)) {
                onReorder(currentIdx, targetIdx)
            }
            let newCenterX = slotCenterX(index: targetIdx, actualSlotWidth: actualSlotWidth, step: step)
            dragVisualOffsetX = draggedCenterX - newCenterX
        } else {
            dragVisualOffsetX = draggedCenterX - currentCenterX
        }
    }

    private func handleDragEnded(_ value: DragGesture.Value, barWidth: CGFloat, step: CGFloat) {
        let wasCommandDrag = startedWithCommand
        gestureStarted = false
        startedWithCommand = false

        if wasCommandDrag {
            withAnimation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.84)) {
                dragVisualOffsetX = 0
                draggingID = nil
            }
            return
        }

        // Standard tap/click without ⌘: select tab under release point if inside capsule bounds
        guard value.location.x >= -4,
              value.location.x <= barWidth + 4,
              value.location.y >= -10,
              value.location.y <= pillHeight + 10,
              !items.isEmpty else {
            return
        }
        let idx = clampedSlotIndex(forX: value.location.x, step: step)
        let targetID = items[idx].id
        if targetID != selection {
            selection = targetID
        }
    }
}

// MARK: - Joulelet Circular / Pill Accent Button

public struct AccentCircleButton: View {
    public let symbol: String
    public let isActive: Bool
    public let size: CGFloat
    public let width: CGFloat?
    public let iconSize: CGFloat
    public let customActiveColor: Color?
    public let tooltip: String
    public let action: () -> Void

    @State private var hovered = false
    @State private var pressed = false

    public init(
        symbol: String,
        isActive: Bool = true,
        size: CGFloat = 28,
        width: CGFloat? = nil,
        iconSize: CGFloat = 12,
        customActiveColor: Color? = nil,
        tooltip: String = "",
        action: @escaping () -> Void
    ) {
        self.symbol = symbol
        self.isActive = isActive
        self.size = size
        self.width = width
        self.iconSize = iconSize
        self.customActiveColor = customActiveColor
        self.tooltip = tooltip
        self.action = action
    }

    public var body: some View {
        let resolvedWidth = width ?? size
        Button(action: action) {
            ZStack {
                Capsule()
                    .fill(circleFill)
                Image(systemName: symbol)
                    .font(.system(size: iconSize, weight: .bold))
                    .foregroundStyle(glyphColor)
            }
            .frame(width: resolvedWidth, height: size)
            .contentShape(Capsule())
        }
        .buttonStyle(PressTrackingPlainButtonStyle(isPressed: $pressed))
        .onHover { inside in hovered = inside }
        .help(tooltip)
        .accessibilityLabel(tooltip)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    private var circleFill: Color {
        if isActive {
            let base = customActiveColor ?? Color(nsColor: .controlAccentColor)
            let alpha: Double = pressed ? 0.80 : (hovered ? 0.90 : 1.0)
            return base.opacity(alpha)
        } else {
            let alpha: Double = pressed ? 0.26 : (hovered ? 0.19 : 0.11)
            return Color(nsColor: .labelColor).opacity(alpha)
        }
    }

    private var glyphColor: Color {
        if isActive {
            return .white
        } else {
            let alpha: Double = pressed ? 1.0 : (hovered ? 0.96 : 0.78)
            return Color(nsColor: .labelColor).opacity(alpha)
        }
    }
}

// MARK: - Authentic Native macOS Liquid Glass Slider (Elastic, Zero Snap, Zero Color Shift)

/// Uses native SwiftUI `Slider` (linked against macOS 27 SDK) so macOS renders the genuine
/// Liquid Glass track, pill thumb, refractive droplet press animation, and native springy bounce.
public struct ControlCenterSlider: View {
    @Binding public var value: Double
    public var range: ClosedRange<Double>
    public var controlSize: ControlSize
    public var onEditingChanged: ((Bool) -> Void)?
    public var onCommit: ((Double) -> Void)?

    public init(
        value: Binding<Double>,
        range: ClosedRange<Double> = 0...1,
        controlSize: ControlSize = .regular,
        onEditingChanged: ((Bool) -> Void)? = nil,
        onCommit: ((Double) -> Void)? = nil
    ) {
        self._value = value
        self.range = range
        self.controlSize = controlSize
        self.onEditingChanged = onEditingChanged
        self.onCommit = onCommit
    }

    public var body: some View {
        Slider(value: $value, in: range) { editing in
            onEditingChanged?(editing)
            if !editing {
                onCommit?(value)
            }
        }
        .labelsHidden()
        .controlSize(controlSize)
        .tint(Color(nsColor: .controlAccentColor))
    }
}

// MARK: - 120Hz Native AppKit Scroll Container (Zero SwiftUI Scroll Stutter)

@MainActor
public final class ScrollActivityCoordinator {
    public static let shared = ScrollActivityCoordinator()
    public private(set) var isScrolling = false
    private var settleWork: DispatchWorkItem?
    private var settleDeadline: CFTimeInterval = 0

    private init() {
        let nc = NotificationCenter.default
        nc.addObserver(forName: NSScrollView.willStartLiveScrollNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { ScrollActivityCoordinator.shared.markScrolling() }
        }
        nc.addObserver(forName: NSScrollView.didLiveScrollNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { ScrollActivityCoordinator.shared.markScrolling() }
        }
        nc.addObserver(forName: NSScrollView.didEndLiveScrollNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { ScrollActivityCoordinator.shared.scheduleSettle() }
        }
    }

    private func markScrolling() {
        isScrolling = true
        // The end notification never comes if the panel closes mid-scroll, and live updates
        // would stay paused. Treat a second without scroll events as the end.
        settle(after: 1.0)
    }

    private func scheduleSettle() {
        settle(after: 0.08)
    }

    private func settle(after delay: TimeInterval) {
        // Scroll events arrive up to 120 times a second: move the deadline instead of
        // creating a new work item for each one.
        settleDeadline = CACurrentMediaTime() + delay
        guard settleWork == nil || delay < 1.0 else { return }
        settleWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.settleWork = nil
            let remaining = self.settleDeadline - CACurrentMediaTime()
            if remaining > 0.01 {
                self.settle(after: max(remaining, 0.08))
            } else {
                self.isScrolling = false
            }
        }
        settleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
}

private final class FlippedDocumentClipView: NSClipView {
    override var isFlipped: Bool { true }
}

/// Hosts an `NSScrollView` with dynamic top/bottom soft optical edge-feathering that smoothly
/// dissolves clipped rows into the Liquid Glass backdrop as they scroll past the boundary.
public final class SoftEdgeScrollContainer: NSView {
    public let scrollView: NSScrollView
    public var topFadeHeight: CGFloat
    public var bottomFadeHeight: CGFloat
    public var onWindowVisibilityChanged: (() -> Void)?

    private let fadeMaskLayer = CAGradientLayer()
    private nonisolated(unsafe) var observers: [NSObjectProtocol] = []
    private var pendingHeightSync = false

    public init(scrollView: NSScrollView, topFadeHeight: CGFloat = 18, bottomFadeHeight: CGFloat = 22) {
        self.scrollView = scrollView
        self.topFadeHeight = topFadeHeight
        self.bottomFadeHeight = bottomFadeHeight
        super.init(frame: .zero)

        wantsLayer = true
        layer?.masksToBounds = false

        // Non-flipped AppKit CALayer: y = 1 is visual TOP, y = 0 is visual BOTTOM
        fadeMaskLayer.startPoint = CGPoint(x: 0.5, y: 1.0)
        fadeMaskLayer.endPoint = CGPoint(x: 0.5, y: 0.0)

        scrollView.frame = bounds
        scrollView.autoresizingMask = [.width, .height]
        addSubview(scrollView)

        scrollView.contentView.postsBoundsChangedNotifications = true
        let nc = NotificationCenter.default
        observers.append(
            nc.addObserver(forName: NSView.boundsDidChangeNotification, object: scrollView.contentView, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateEdgeFade() }
            }
        )
        observers.append(
            nc.addObserver(forName: NSView.frameDidChangeNotification, object: scrollView.contentView, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateEdgeFade() }
            }
        )
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        for obs in observers {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    public func observeDocument(_ doc: NSView) {
        doc.postsFrameChangedNotifications = true
        let obs = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification,
            object: doc,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateEdgeFade() }
        }
        observers.append(obs)
        updateEdgeFade()
    }

    public func markNeedsHeightSync() {
        pendingHeightSync = true
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil && pendingHeightSync {
            pendingHeightSync = false
            onWindowVisibilityChanged?()
        }
    }

    public override func viewWillDraw() {
        super.viewWillDraw()
        if pendingHeightSync {
            pendingHeightSync = false
            onWindowVisibilityChanged?()
        }
    }

    public override func layout() {
        super.layout()
        scrollView.frame = bounds
        updateEdgeFade()
    }

    public func updateEdgeFade() {
        let h = bounds.height
        guard h > 4 else { return }

        let clipBounds = scrollView.contentView.bounds
        let docHeight = scrollView.documentView?.frame.height ?? 0
        let scrollY = max(0, clipBounds.minY)
        let remainingBottom = max(0, docHeight - clipBounds.maxY)

        let topFade: CGFloat = (topFadeHeight > 0 && scrollY > 0.5)
            ? min(1.0, scrollY / topFadeHeight) * topFadeHeight
            : 0
        let bottomFade: CGFloat = (bottomFadeHeight > 0 && remainingBottom > 0.5)
            ? min(1.0, remainingBottom / bottomFadeHeight) * bottomFadeHeight
            : 0

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        if topFade <= 0.5 && bottomFade <= 0.5 {
            if layer?.mask != nil {
                layer?.mask = nil
            }
            CATransaction.commit()
            return
        }

        let maxFrac: CGFloat = 0.44
        let t = min(maxFrac, topFade / h)
        let b = min(maxFrac, bottomFade / h)

        var colors: [CGColor] = []
        var locs: [NSNumber] = []

        if t > 0.001 {
            colors.append(NSColor.black.withAlphaComponent(0.0).cgColor)
            locs.append(NSNumber(value: 0.0))
            colors.append(NSColor.black.withAlphaComponent(0.28).cgColor)
            locs.append(NSNumber(value: Double(t * 0.36)))
            colors.append(NSColor.black.withAlphaComponent(0.74).cgColor)
            locs.append(NSNumber(value: Double(t * 0.72)))
            colors.append(NSColor.black.withAlphaComponent(1.0).cgColor)
            locs.append(NSNumber(value: Double(t)))
        } else {
            colors.append(NSColor.black.withAlphaComponent(1.0).cgColor)
            locs.append(NSNumber(value: 0.0))
        }

        if b > 0.001 {
            let bStart = 1.0 - b
            colors.append(NSColor.black.withAlphaComponent(1.0).cgColor)
            locs.append(NSNumber(value: Double(bStart)))
            colors.append(NSColor.black.withAlphaComponent(0.74).cgColor)
            locs.append(NSNumber(value: Double(1.0 - b * 0.72)))
            colors.append(NSColor.black.withAlphaComponent(0.28).cgColor)
            locs.append(NSNumber(value: Double(1.0 - b * 0.36)))
            colors.append(NSColor.black.withAlphaComponent(0.0).cgColor)
            locs.append(NSNumber(value: 1.0))
        } else {
            colors.append(NSColor.black.withAlphaComponent(1.0).cgColor)
            locs.append(NSNumber(value: 1.0))
        }

        fadeMaskLayer.frame = bounds
        fadeMaskLayer.colors = colors
        fadeMaskLayer.locations = locs
        if layer?.mask !== fadeMaskLayer {
            layer?.mask = fadeMaskLayer
        }
        CATransaction.commit()
    }
}

/// Pure AppKit `NSScrollView` hosting SwiftUI content via `NSHostingController` so CoreAnimation
/// handles trackpad inertia & 120Hz scrolling natively AND multi-line wrapped SwiftUI content
/// always gets its exact width-constrained height via `sizeThatFits(in:)` (zero top clipping).
public struct NativeScrollView<Content: View>: NSViewRepresentable {
    private let topFade: CGFloat
    private let bottomFade: CGFloat
    private let content: Content

    public init(topFade: CGFloat = 18, bottomFade: CGFloat = 22, @ViewBuilder content: () -> Content) {
        self.topFade = topFade
        self.bottomFade = bottomFade
        self.content = content()
    }

    public func makeCoordinator() -> Coordinator { Coordinator() }

    public func makeNSView(context: Context) -> SoftEdgeScrollContainer {
        let scroll = NSScrollView()
        let clip = FlippedDocumentClipView()
        clip.drawsBackground = false
        clip.wantsLayer = true
        scroll.contentView = clip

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

        let controller = NSHostingController(rootView: wrappedContent)
        controller.sizingOptions = []
        let docView = controller.view
        docView.translatesAutoresizingMaskIntoConstraints = false
        docView.wantsLayer = true
        scroll.documentView = docView

        let heightConstraint = docView.heightAnchor.constraint(equalToConstant: 1)
        heightConstraint.priority = .defaultHigh

        NSLayoutConstraint.activate([
            docView.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            docView.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            docView.topAnchor.constraint(equalTo: clip.topAnchor),
            heightConstraint
        ])

        let coord = context.coordinator
        coord.controller = controller
        coord.scrollView = scroll
        coord.heightConstraint = heightConstraint

        let container = SoftEdgeScrollContainer(
            scrollView: scroll,
            topFadeHeight: topFade,
            bottomFadeHeight: bottomFade
        )
        container.onWindowVisibilityChanged = { [weak coord] in
            coord?.syncHeight()
        }
        container.observeDocument(docView)
        coord.observeWidth(of: clip)
        return container
    }

    private var wrappedContent: AnyView {
        AnyView(
            content
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .fixedSize(horizontal: false, vertical: true)
        )
    }

    public func updateNSView(_ container: SoftEdgeScrollContainer, context: Context) {
        context.coordinator.controller?.rootView = wrappedContent
        // Avoid expensive sizeThatFits & mask passes while the hosting panel is hidden offscreen
        if let win = container.window, !win.isVisible {
            container.markNeedsHeightSync()
            return
        }
        context.coordinator.syncHeight()
        container.updateEdgeFade()
    }

    @MainActor
    public final class Coordinator {
        fileprivate var controller: NSHostingController<AnyView>?
        fileprivate weak var scrollView: NSScrollView?
        fileprivate var heightConstraint: NSLayoutConstraint?
        private nonisolated(unsafe) var widthObserver: NSObjectProtocol?

        deinit {
            if let obs = widthObserver {
                NotificationCenter.default.removeObserver(obs)
            }
        }

        func observeWidth(of clip: NSClipView) {
            clip.postsFrameChangedNotifications = true
            widthObserver = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: clip,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.syncHeight() }
            }
        }

        func syncHeight() {
            guard let controller, let scrollView, let hc = heightConstraint else { return }
            let w = scrollView.contentView.bounds.width
            guard w > 4 else { return }
            let fitted = controller.sizeThatFits(in: CGSize(width: w, height: CGFloat.greatestFiniteMagnitude)).height
            let target = max(1, ceil(fitted))
            if abs(hc.constant - target) > 0.5 {
                hc.constant = target
            }
        }
    }
}

// MARK: - Joulelet Footer Buttons (Launch at Login & Power Quit)

public struct JouleLaunchAtLoginButton: View {
    public let isOn: Bool
    public let width: CGFloat
    public let tooltip: String
    public let action: () -> Void

    public init(isOn: Bool, width: CGFloat = 28, tooltip: String, action: @escaping () -> Void) {
        self.isOn = isOn
        self.width = width
        self.tooltip = tooltip
        self.action = action
    }

    public var body: some View {
        AccentCircleButton(
            symbol: "arrow.clockwise",
            isActive: isOn,
            size: 28,
            width: width,
            iconSize: 12.5,
            tooltip: tooltip,
            action: action
        )
    }
}

public struct JoulePowerQuitButton: View {
    public let width: CGFloat
    public let tooltip: String
    public let action: () -> Void

    public init(width: CGFloat = 28, tooltip: String, action: @escaping () -> Void) {
        self.width = width
        self.tooltip = tooltip
        self.action = action
    }

    public var body: some View {
        AccentCircleButton(
            symbol: "power",
            isActive: false,
            size: 28,
            width: width,
            iconSize: 12.5,
            tooltip: tooltip,
            action: action
        )
    }
}

// MARK: - Zero-CPU GPU-Composited Progress Bars (CoreAnimation CALayer + Deadband)

private final class SmoothProgressBarNSView: NSView {
    private let fillLayer = CALayer()
    private var currentFraction: Double = 0
    private var currentTint: NSColor = .controlAccentColor
    private var lastAppliedTint: NSColor?
    private var currentHeight: CGFloat = 5
    private var lastAppliedFillWidth: CGFloat = -1
    private var lastBoundsWidth: CGFloat = 0
    private var hasLaidOutOnce = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerCurve = .continuous

        fillLayer.anchorPoint = CGPoint(x: 0, y: 0.5)
        fillLayer.masksToBounds = true
        fillLayer.cornerCurve = .continuous
        layer?.addSublayer(fillLayer)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: currentHeight)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors(force: true)
    }

    override func layout() {
        super.layout()
        applyColors(force: !hasLaidOutOnce)
        applyFillWidth(animated: false)
    }

    func update(fraction: Double, tint: NSColor, height: CGFloat, animated: Bool) {
        let clamped = min(1.0, max(0.0, fraction))
        let heightChanged = abs(currentHeight - height) > 0.1
        let tintChanged = (lastAppliedTint?.isEqual(tint) != true)
        currentFraction = clamped
        currentTint = tint
        currentHeight = height
        if heightChanged {
            invalidateIntrinsicContentSize()
        }
        if tintChanged || heightChanged {
            applyColors(force: true)
        }
        applyFillWidth(animated: animated)
    }

    private func applyColors(force: Bool) {
        guard force || lastAppliedTint == nil else { return }
        lastAppliedTint = currentTint
        effectiveAppearance.performAsCurrentDrawingAppearance {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let radius = max(1, bounds.height / 2.0)
            layer?.cornerRadius = radius
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.10).cgColor
            fillLayer.cornerRadius = radius
            fillLayer.backgroundColor = currentTint.cgColor
            CATransaction.commit()
        }
    }

    private func applyFillWidth(animated: Bool) {
        let w = bounds.width
        let h = bounds.height
        guard w > 1, h > 0 else { return }

        let rawW = w * CGFloat(currentFraction)
        let targetW: CGFloat = currentFraction < 0.005 ? 0 : min(w, max(rawW, min(h, rawW * 2.0)))

        // Deadband: ignore sub-pixel drift (< 1.5 pt) so idle telemetry causes ZERO Glass redraws
        let resized = abs(w - lastBoundsWidth) > 0.5
        if hasLaidOutOnce && !resized && abs(targetW - lastAppliedFillWidth) < 1.5 {
            return
        }

        let shouldAnimate = animated && hasLaidOutOnce && !resized && (window?.isVisible == true)
        let fromW = fillLayer.presentation()?.bounds.size.width ?? max(0, lastAppliedFillWidth)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fillLayer.position = CGPoint(x: 0, y: h / 2.0)
        fillLayer.bounds = CGRect(x: 0, y: 0, width: targetW, height: h)
        CATransaction.commit()

        if shouldAnimate && abs(targetW - fromW) >= 1.5 {
            TelemetryEngine.shared.animationWillRun(for: 0.65)
            let anim = CABasicAnimation(keyPath: "bounds.size.width")
            anim.fromValue = fromW
            anim.toValue = targetW
            anim.duration = 0.36
            anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            fillLayer.add(anim, forKey: "kernoBarWidth")
        } else {
            fillLayer.removeAnimation(forKey: "kernoBarWidth")
        }

        lastAppliedFillWidth = targetW
        lastBoundsWidth = w
        hasLaidOutOnce = true
    }
}

public struct JouleProgressBar: NSViewRepresentable {
    public let fraction: Double
    public let tint: Color
    public var height: CGFloat = 5

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(fraction: Double, tint: Color = Color(nsColor: .controlAccentColor), height: CGFloat = 5) {
        self.fraction = min(1, max(0, fraction))
        self.tint = tint
        self.height = height
    }

    public func makeNSView(context: Context) -> NSView {
        let view = SmoothProgressBarNSView(frame: .zero)
        view.update(fraction: fraction, tint: NSColor(tint), height: height, animated: false)
        return view
    }

    public func updateNSView(_ nsView: NSView, context: Context) {
        guard let bar = nsView as? SmoothProgressBarNSView else { return }
        bar.update(fraction: fraction, tint: NSColor(tint), height: height, animated: !reduceMotion)
    }
}

// MARK: - Zero-CPU GPU-Composited Segmented Bar (Memory & Storage)

public struct JouleBarSegment {
    public let fraction: Double
    public let tint: Color

    public init(fraction: Double, tint: Color) {
        self.fraction = min(1, max(0, fraction))
        self.tint = tint
    }
}

private final class SmoothSegmentedBarNSView: NSView {
    private var segmentLayers: [CALayer] = []
    private var currentSegments: [(fraction: Double, tint: NSColor)] = []
    private var lastAppliedTints: [NSColor] = []
    private var currentHeight: CGFloat = 5.5
    private var lastAppliedRects: [CGRect] = []
    private var lastBoundsWidth: CGFloat = 0
    private var hasLaidOutOnce = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerCurve = .continuous
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: currentHeight)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors(force: true)
    }

    override func layout() {
        super.layout()
        applyColors(force: !hasLaidOutOnce)
        applyGeometry(animated: false)
    }

    func update(segments: [(fraction: Double, tint: NSColor)], height: CGFloat, animated: Bool) {
        let heightChanged = abs(currentHeight - height) > 0.1
        let countChanged = segments.count != segmentLayers.count
        let tintsChanged = countChanged || lastAppliedTints.count != segments.count || zip(segments, lastAppliedTints).contains { !$0.0.tint.isEqual($0.1) }
        currentSegments = segments
        currentHeight = height
        if heightChanged {
            invalidateIntrinsicContentSize()
        }
        ensureLayerCount(segments.count)
        if tintsChanged || heightChanged {
            applyColors(force: true)
        }
        applyGeometry(animated: animated)
    }

    private func ensureLayerCount(_ count: Int) {
        while segmentLayers.count < count {
            let sub = CALayer()
            sub.anchorPoint = CGPoint(x: 0, y: 0.5)
            layer?.addSublayer(sub)
            segmentLayers.append(sub)
        }
        while segmentLayers.count > count {
            segmentLayers.popLast()?.removeFromSuperlayer()
        }
        if lastAppliedRects.count != count {
            lastAppliedRects = Array(repeating: .zero, count: count)
            hasLaidOutOnce = false
        }
    }

    private func applyColors(force: Bool) {
        guard force || lastAppliedTints.count != currentSegments.count else { return }
        lastAppliedTints = currentSegments.map(\.tint)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.cornerRadius = max(1, bounds.height / 2.0)
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.10).cgColor
            for (idx, seg) in currentSegments.enumerated() where idx < segmentLayers.count {
                segmentLayers[idx].backgroundColor = seg.tint.cgColor
            }
            CATransaction.commit()
        }
    }

    private func applyGeometry(animated: Bool) {
        let w = bounds.width
        let h = bounds.height
        guard w > 1, h > 0 else { return }

        var rects: [CGRect] = []
        rects.reserveCapacity(currentSegments.count)
        var cursorX: CGFloat = 0
        for seg in currentSegments {
            let segW = max(0, min(w - cursorX, w * CGFloat(seg.fraction)))
            if segW >= 0.5 {
                if cursorX > 0 { cursorX = min(w, cursorX + 1.0) }
                let clampedW = max(0, min(w - cursorX, segW))
                rects.append(CGRect(x: cursorX, y: 0, width: clampedW, height: h))
                cursorX += clampedW
            } else {
                rects.append(CGRect(x: cursorX, y: 0, width: 0, height: h))
            }
        }

        // Deadband: skip tiny changes (< 1.5 pt across all segments)
        let resized = abs(w - lastBoundsWidth) > 0.5
        if hasLaidOutOnce && !resized && rects.count == lastAppliedRects.count {
            let maxDelta = zip(rects, lastAppliedRects).reduce(CGFloat(0)) { acc, pair in
                max(acc, max(abs(pair.0.origin.x - pair.1.origin.x), abs(pair.0.width - pair.1.width)))
            }
            if maxDelta < 1.5 {
                return
            }
        }

        let shouldAnimate = animated && hasLaidOutOnce && !resized && (window?.isVisible == true)
        for (idx, target) in rects.enumerated() where idx < segmentLayers.count {
            let sub = segmentLayers[idx]
            let prevX = sub.presentation()?.position.x ?? lastAppliedRects[idx].origin.x
            let prevW = sub.presentation()?.bounds.size.width ?? lastAppliedRects[idx].width

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            sub.position = CGPoint(x: target.origin.x, y: h / 2.0)
            sub.bounds = CGRect(x: 0, y: 0, width: target.width, height: h)
            CATransaction.commit()

            if shouldAnimate && (abs(target.origin.x - prevX) >= 1.0 || abs(target.width - prevW) >= 1.0) {
                let xAnim = CABasicAnimation(keyPath: "position.x")
                xAnim.fromValue = prevX
                xAnim.toValue = target.origin.x
                xAnim.duration = 0.38
                xAnim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                sub.add(xAnim, forKey: "kernoSegX")

                let wAnim = CABasicAnimation(keyPath: "bounds.size.width")
                wAnim.fromValue = prevW
                wAnim.toValue = target.width
                wAnim.duration = 0.38
                wAnim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                sub.add(wAnim, forKey: "kernoSegW")
            } else {
                sub.removeAnimation(forKey: "kernoSegX")
                sub.removeAnimation(forKey: "kernoSegW")
            }
        }

        lastAppliedRects = rects
        lastBoundsWidth = w
        hasLaidOutOnce = true
    }
}

public struct JouleSegmentedBar: NSViewRepresentable {
    public let segments: [JouleBarSegment]
    public var height: CGFloat = 5.5

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(segments: [JouleBarSegment], height: CGFloat = 5.5) {
        self.segments = segments
        self.height = height
    }

    public func makeNSView(context: Context) -> NSView {
        let view = SmoothSegmentedBarNSView(frame: .zero)
        view.update(segments: segments.map { ($0.fraction, NSColor($0.tint)) }, height: height, animated: false)
        return view
    }

    public func updateNSView(_ nsView: NSView, context: Context) {
        guard let bar = nsView as? SmoothSegmentedBarNSView else { return }
        bar.update(segments: segments.map { ($0.fraction, NSColor($0.tint)) }, height: height, animated: !reduceMotion)
    }
}

// MARK: - Zero-CPU GPU-Composited Per-Core Load Strip

private final class CoreLoadsStripNSView: NSView {
    private var coreLayers: [CALayer] = []
    private var lastOpacities: [Float] = []
    private var currentLoads: [Double] = []
    private var hasLaidOutOnce = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: 3.5)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    override func layout() {
        super.layout()
        layoutCoreLayers()
        applyOpacities(animated: false)
    }

    func update(loads: [Double], animated: Bool) {
        let countChanged = loads.count != currentLoads.count
        currentLoads = loads
        if countChanged {
            ensureCoreLayers(loads.count)
            layoutCoreLayers()
            applyColors()
        }
        applyOpacities(animated: animated && !countChanged)
    }

    private func ensureCoreLayers(_ count: Int) {
        while coreLayers.count < count {
            let sub = CALayer()
            sub.cornerRadius = 1.5
            sub.cornerCurve = .continuous
            layer?.addSublayer(sub)
            coreLayers.append(sub)
        }
        while coreLayers.count > count {
            coreLayers.popLast()?.removeFromSuperlayer()
        }
        lastOpacities = Array(repeating: -1, count: count)
        hasLaidOutOnce = false
    }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let cg = NSColor.controlAccentColor.cgColor
            for sub in coreLayers {
                sub.backgroundColor = cg
            }
            CATransaction.commit()
        }
    }

    private func layoutCoreLayers() {
        let count = coreLayers.count
        guard count > 0, bounds.width > 1, bounds.height > 0 else { return }
        let spacing: CGFloat = 2.0
        let cellW = max(1, (bounds.width - spacing * CGFloat(count - 1)) / CGFloat(count))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, sub) in coreLayers.enumerated() {
            sub.frame = CGRect(x: CGFloat(i) * (cellW + spacing), y: 0, width: cellW, height: bounds.height)
        }
        CATransaction.commit()
    }

    private func applyOpacities(animated: Bool) {
        guard !coreLayers.isEmpty, bounds.width > 1 else { return }
        let shouldAnimate = animated && hasLaidOutOnce && (window?.isVisible == true)
        for (i, load) in currentLoads.enumerated() where i < coreLayers.count {
            let clamped = min(1.0, max(0.0, load / 100.0))
            // Quantize to 5% steps so idle noise never triggers Glass redraws
            let quantized = (clamped * 20.0).rounded() / 20.0
            let targetOpacity = Float(0.20 + 0.80 * quantized)
            if hasLaidOutOnce && abs(targetOpacity - lastOpacities[i]) < 0.035 {
                continue
            }
            let sub = coreLayers[i]
            let prev = sub.presentation()?.opacity ?? (lastOpacities[i] >= 0 ? lastOpacities[i] : targetOpacity)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            sub.opacity = targetOpacity
            CATransaction.commit()

            if shouldAnimate && abs(targetOpacity - prev) >= 0.035 {
                let anim = CABasicAnimation(keyPath: "opacity")
                anim.fromValue = prev
                anim.toValue = targetOpacity
                anim.duration = 0.35
                anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                sub.add(anim, forKey: "kernoCoreOpacity")
            } else {
                sub.removeAnimation(forKey: "kernoCoreOpacity")
            }
            lastOpacities[i] = targetOpacity
        }
        hasLaidOutOnce = true
    }
}

public struct JouleCoreLoadsStrip: NSViewRepresentable {
    public let coreLoads: [Double]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(coreLoads: [Double]) {
        self.coreLoads = coreLoads
    }

    public func makeNSView(context: Context) -> NSView {
        let view = CoreLoadsStripNSView(frame: .zero)
        view.update(loads: coreLoads, animated: false)
        return view
    }

    public func updateNSView(_ nsView: NSView, context: Context) {
        guard let strip = nsView as? CoreLoadsStripNSView else { return }
        strip.update(loads: coreLoads, animated: !reduceMotion)
    }
}
