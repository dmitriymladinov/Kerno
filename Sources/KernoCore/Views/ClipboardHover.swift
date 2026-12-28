import AppKit
import SwiftUI

/// Mouse movement invalidates only the detail pane. Defer publishing until AppKit has
/// finished reusing cells and coalesce bursts of movement into a single preview.
@MainActor
final class ClipboardHover: ObservableObject {
    @Published private(set) var id: UUID?
    private var pending: UUID?
    private var overDetail = false
    private var revision = 0
    private var previewLocked = false

    func lockDetail(_ lock: Bool) {
        previewLocked = lock
        schedule()
    }

    func point(at next: UUID?) {
        guard pending != next else { return }
        pending = next
        if next != nil { overDetail = false }
        schedule()
    }

    func detail(_ inside: Bool) {
        guard inside != overDetail else { return }
        overDetail = inside
        if inside {
            // Preserve the last row even if the pointer crossed it within one run loop.
            if !previewLocked, let pending, pending != id { id = pending }
            pending = nil
        }
        schedule()
    }

    func reset() {
        revision += 1
        pending = nil
        overDetail = false
        previewLocked = false
        if id != nil { id = nil }
    }

    private func schedule() {
        revision += 1
        let stamp = revision
        if previewLocked || (pending == nil && overDetail) { return }
        // Cross the divider without losing the action target. Never debounce a new row.
        let delay = pending == nil ? 0.055 : 0
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.revision == stamp, self.pending != self.id else { return }
            self.id = self.pending
        }
    }

    func targets(entries: [ClipboardEntry], selected: [ClipboardEntry]) -> [ClipboardEntry] {
        if !selected.isEmpty { return selected }
        if let id, let row = entries.first(where: { $0.id == id }) { return [row] }
        return Array(entries.prefix(1))
    }
}

struct ClipboardHoverDetail: View {
    @ObservedObject var hover: ClipboardHover
    let sharing: ClipboardSharing
    let contentWidth: CGFloat
    let entries, selected: [ClipboardEntry]
    let imageURL: (ClipboardEntry) -> URL?
    let paste: ([ClipboardEntry]) -> Void
    let pin, delete: (ClipboardEntry) -> Void
    let translate: (String, CGRect) -> Void
    let clear: () -> Void

    var body: some View {
        let targets = hover.targets(entries: entries, selected: selected)
        if let entry = targets.first {
            ClipboardDetailPane(
                entry: entry, targets: targets, imageURL: imageURL, sharing: sharing, contentWidth: contentWidth,
                showPaste: !selected.isEmpty || entry.id == hover.id,
                onPaste: { paste(targets) }, onPin: { pin(entry) },
                onDelete: { delete(entry) }, onTranslate: { translate(entry.text, $0) }, onClear: clear
            )
            .background(DetailTracking(hover: hover))
        }
    }
}

// The app receiving the paste stays active, so the detail area must track inactive windows too.
private struct DetailTracking: NSViewRepresentable {
    let hover: ClipboardHover
    final class Tracker: NSView {
        var changed: ((Bool) -> Void)?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func mouseEntered(with event: NSEvent) { changed?(true) }
        override func mouseExited(with event: NSEvent) { changed?(false) }
    }
    func makeNSView(context: Context) -> Tracker {
        let view = Tracker()
        view.addTrackingArea(NSTrackingArea(rect: .zero,
            options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited], owner: view, userInfo: nil))
        view.changed = { [weak hover] inside in hover?.detail(inside) }
        return view
    }
    func updateNSView(_ view: Tracker, context: Context) {}
}

/// Opening motion of the clipboard window and its share menu.
@MainActor
enum ClipboardMotion {
    static let windowScale: CGFloat = 0.88

    /// Fades in and grows evenly from the middle of a layer. AppKit keeps the anchor of its layers in a corner,
    /// so a plain scale would also push the picture sideways; `offset` leads from that anchor to the middle.
    static func entrance(from start: CGFloat, offset: CGPoint, duration: CFTimeInterval) -> CAAnimationGroup {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = min(0.1, duration)
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)

        var small = CATransform3DMakeTranslation(offset.x, offset.y, 0)
        small = CATransform3DScale(small, start, start, 1)
        small = CATransform3DTranslate(small, -offset.x, -offset.y, 0)
        let grow = CABasicAnimation(keyPath: "transform")
        grow.fromValue = NSValue(caTransform3D: small)
        grow.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        grow.duration = duration
        grow.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 0.6, 0.25, 1)

        let group = CAAnimationGroup()
        group.duration = duration
        group.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
        group.animations = [fade, grow]
        return group
    }

    /// The view must already have its final size.
    static func enter(_ view: NSView, from start: CGFloat = 0.978, duration: CFTimeInterval = 0.15) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let layer = view.layer else { return }
        let offset = CGPoint(x: (0.5 - layer.anchorPoint.x) * layer.bounds.width,
                             y: (0.5 - layer.anchorPoint.y) * layer.bounds.height)
        layer.add(entrance(from: start, offset: offset, duration: duration), forKey: "clipboard.enter")
    }
}
