import AppKit
import Foundation
import SwiftUI

// MARK: - Panel Layout Geometry

public enum PanelPlacement {
    public static func anchoredFrame(anchorRect: CGRect, visibleScreen: CGRect, size: CGSize) -> CGRect {
        let preferredX = anchorRect.midX - size.width / 2.0
        let clampedX = max(visibleScreen.minX + 8.0, min(round(preferredX), visibleScreen.maxX - size.width - 8.0))
        let topY = min(anchorRect.minY - 5.0, visibleScreen.maxY - 4.0)
        return CGRect(x: clampedX, y: topY - size.height, width: size.width, height: size.height)
    }

    public static func centeredFrame(visibleScreen: CGRect, size: CGSize) -> CGRect {
        let x = round(visibleScreen.midX - size.width / 2.0)
        let y = round(visibleScreen.midY - size.height / 2.0 + 36.0)
        let clampedY = max(visibleScreen.minY + 16.0, min(y, visibleScreen.maxY - size.height - 16.0))
        return CGRect(x: x, y: clampedY, width: size.width, height: size.height)
    }

    /// The exact middle of the whole screen. Moves aside only when the menu bar or the Dock would cover the panel.
    public static func middleFrame(screen: CGRect, visibleScreen: CGRect, size: CGSize) -> CGRect {
        let x = max(visibleScreen.minX + 8.0, min(round(screen.midX - size.width / 2.0), visibleScreen.maxX - size.width - 8.0))
        let y = max(visibleScreen.minY + 8.0, min(round(screen.midY - size.height / 2.0), visibleScreen.maxY - size.height - 8.0))
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }
}

// MARK: - Single Instance Guard

public final class SingleInstanceGuard {
    private var fd: Int32 = -1

    public init() {}

    public func acquire(in directory: URL) -> Bool {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let lockURL = directory.appendingPathComponent("kerno.instance.lock")
        let opened = open(lockURL.path, O_CREAT | O_RDWR, 0o600)
        guard opened >= 0 else { return false }
        if flock(opened, LOCK_EX | LOCK_NB) == 0 {
            fd = opened
            return true
        }
        close(opened)
        return false
    }

    deinit {
        if fd >= 0 {
            flock(fd, LOCK_UN)
            close(fd)
        }
    }
}

// MARK: - Menu Bar Icon Renderer (Full 22pt height + Solid Non-Zero Hit-Fill Across Every Pixel)

public enum StatusIconRenderer {
    public static let menuBarHeight: CGFloat = 22.0
    public static let iconWidth: CGFloat = 17.0

    /// Renders the minimalist Kerno emblem (core dot inside a thin open ring) directly for the
    /// current menu bar appearance with an imperceptible 2/255 alpha hit-fill across every pixel.
    public static func makeTemplateIcon(cleaningActive: Bool = false, appearance: NSAppearance? = nil) -> NSImage {
        let canvas = NSSize(width: iconWidth, height: menuBarHeight)
        let image = NSImage(size: canvas)

        for scale in [1, 2] {
            let pw = Int(ceil(canvas.width * CGFloat(scale)))
            let ph = Int(ceil(canvas.height * CGFloat(scale)))
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pw,
                pixelsHigh: ph,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ) else { continue }
            rep.size = canvas

            NSGraphicsContext.saveGraphicsState()
            if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
                NSGraphicsContext.current = ctx
                let cg = ctx.cgContext
                cg.setAllowsAntialiasing(true)
                cg.setShouldAntialias(true)

                let drawKerno: () -> Void = {
                    let ink = (appearance != nil ? NSColor.labelColor : NSColor.black).cgColor
                    let cx = canvas.width / 2.0
                    let cy = canvas.height / 2.0

                    // Thin open ring with clean 64° gap at upper-right and rounded caps
                    let ringR: CGFloat = 6.6
                    let startAngle: CGFloat = 77.0 * .pi / 180.0
                    let endAngle: CGFloat = 13.0 * .pi / 180.0

                    let arc = CGMutablePath()
                    arc.addArc(
                        center: CGPoint(x: cx, y: cy),
                        radius: ringR,
                        startAngle: startAngle,
                        endAngle: endAngle,
                        clockwise: false
                    )
                    cg.setStrokeColor(ink)
                    cg.setLineWidth(1.70)
                    cg.setLineCap(.round)
                    cg.addPath(arc)
                    cg.strokePath()

                    // Solid central core dot (hollow ring while Keyboard Cleaning Mode is active)
                    let coreR: CGFloat = 2.35
                    cg.setFillColor(ink)
                    cg.fillEllipse(in: CGRect(x: cx - coreR, y: cy - coreR, width: coreR * 2.0, height: coreR * 2.0))
                    if cleaningActive {
                        cg.saveGState()
                        cg.setBlendMode(.clear)
                        cg.fillEllipse(in: CGRect(x: cx - 1.15, y: cy - 1.15, width: 2.3, height: 2.3))
                        cg.restoreGState()
                    }
                }

                if let appearance {
                    appearance.performAsCurrentDrawingAppearance(drawKerno)
                } else {
                    drawKerno()
                }

                // Mandatory imperceptible hit-fill (alpha = 2/255) behind EVERY pixel including
                // margins, orbit gaps, and nucleus cutouts so WindowServer never hits alpha=0 during ⌘-drag.
                cg.saveGState()
                cg.setBlendMode(.destinationOver)
                cg.setFillColor(NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 2.0 / 255.0).cgColor)
                cg.fill(CGRect(origin: .zero, size: canvas))
                cg.restoreGState()
            }
            NSGraphicsContext.restoreGraphicsState()
            image.addRepresentation(rep)
        }

        // Non-template when rendered for a concrete appearance so CoreUI template masking
        // cannot strip the 2/255 hit-testing alpha backing during ⌘-drag.
        image.isTemplate = (appearance == nil)
        return image
    }
}

// MARK: - Joulelet-Matched Liquid Glass Panel Infrastructure

public final class FloatingShadowHost: NSView {
    public static let blurRadius: CGFloat = 8.0
    public static let dropOffset: CGFloat = 4.0
    public static let padding: CGFloat = blurRadius * 4.0 + dropOffset

    public static func windowFrame(for cardFrame: NSRect) -> NSRect {
        cardFrame.insetBy(dx: -padding, dy: -padding)
    }

    public let cornerRadius: CGFloat
    public let cardView: NSView
    public var onOutsideClick: (() -> Void)?

    private let shadowHostLayer = CALayer()
    private let shadowCastLayer = CALayer()
    private let shadowCutoutMask = CAShapeLayer()

    public init(cardView: NSView, cardSize: NSSize, cornerRadius: CGFloat = 16.0) {
        self.cardView = cardView
        self.cornerRadius = cornerRadius
        let pad = Self.padding
        let total = NSSize(width: cardSize.width + pad * 2.0, height: cardSize.height + pad * 2.0)
        super.init(frame: NSRect(origin: .zero, size: total))

        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = false

        shadowCutoutMask.fillRule = .evenOdd
        shadowHostLayer.mask = shadowCutoutMask
        shadowCastLayer.shadowColor = NSColor.black.cgColor
        shadowCastLayer.shadowOpacity = 0.22
        shadowCastLayer.shadowRadius = Self.blurRadius
        shadowCastLayer.shadowOffset = CGSize(width: 0, height: -Self.dropOffset)
        shadowHostLayer.addSublayer(shadowCastLayer)
        layer?.addSublayer(shadowHostLayer)

        cardView.frame = NSRect(x: pad, y: pad, width: cardSize.width, height: cardSize.height)
        cardView.autoresizingMask = []
        addSubview(cardView)
        refreshShadowGeometry()
    }

    required init?(coder: NSCoder) { fatalError() }

    public override func layout() {
        super.layout()
        let pad = Self.padding
        cardView.frame = NSRect(
            x: pad,
            y: pad,
            width: max(0, bounds.width - pad * 2.0),
            height: max(0, bounds.height - pad * 2.0)
        )
        refreshShadowGeometry()
    }

    private func refreshShadowGeometry() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let cardRect = cardView.frame
        shadowHostLayer.frame = bounds
        shadowCastLayer.frame = bounds

        let cardPath = CGPath(
            roundedRect: cardRect,
            cornerWidth: cornerRadius,
            cornerHeight: cornerRadius,
            transform: nil
        )
        shadowCastLayer.shadowPath = cardPath

        let cutout = CGMutablePath()
        cutout.addRect(bounds)
        cutout.addPath(cardPath)
        shadowCutoutMask.frame = bounds
        shadowCutoutMask.path = cutout
        CATransaction.commit()
    }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard cardView.frame.contains(local) else { return nil }
        return super.hitTest(point)
    }

    public override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        if !cardView.frame.contains(local) {
            onOutsideClick?()
            return
        }
        super.mouseDown(with: event)
    }

    public override func rightMouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        if !cardView.frame.contains(local) {
            onOutsideClick?()
            return
        }
        super.rightMouseDown(with: event)
    }
}

public final class BorderlessGlassPanel: NSPanel {
    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { false }

    public init(size: NSSize, level: NSWindow.Level = .statusBar) {
        super.init(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        animationBehavior = .none
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        self.level = level
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }
}

public enum GlassSurfaceFactory {
    @MainActor
    public static func makeCard<Content: View>(
        rootView: Content,
        size: NSSize,
        cornerRadius: CGFloat = 16.0,
        interactive: Bool = false
    ) -> NSView {
        let rect = NSRect(origin: .zero, size: size)
        let host = NSHostingView(rootView: rootView)
        host.frame = rect
        host.autoresizingMask = [.width, .height]

        #if compiler(>=6.2)
        if #available(macOS 26.0, *), !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            let glass = NSGlassEffectView(frame: rect)
            glass.style = .regular
            glass.cornerRadius = cornerRadius
            #if compiler(>=6.4)
            if #available(macOS 27.0, *) {
                glass.effectIsInteractive = interactive
            }
            #endif
            glass.contentView = host
            glass.layoutSubtreeIfNeeded()
            return glass
        }
        #endif

        let ve = NSVisualEffectView(frame: rect)
        ve.material = .popover
        ve.blendingMode = .behindWindow
        ve.state = .active
        ve.wantsLayer = true
        ve.layer?.cornerRadius = cornerRadius
        ve.layer?.cornerCurve = .continuous
        ve.layer?.masksToBounds = true
        ve.addSubview(host)
        ve.layoutSubtreeIfNeeded()
        return ve
    }
}

public final class StatusHighlightBackdrop: NSVisualEffectView {
    private let tintLayer = CALayer()

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .hudWindow
        blendingMode = .behindWindow
        state = .active
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerCurve = .continuous
        layer?.addSublayer(tintLayer)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    public override func hitTest(_ point: NSPoint) -> NSView? { nil }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    public override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if #available(macOS 26.0, *) {
            layer?.cornerRadius = bounds.height / 2.0
        } else {
            layer?.cornerRadius = 5.0
        }
        tintLayer.frame = bounds
        let match = effectiveAppearance.bestMatch(from: [.darkAqua, .vibrantDark, .aqua, .vibrantLight])
        let isDark = (match == .darkAqua || match == .vibrantDark)
        tintLayer.backgroundColor = (isDark
            ? NSColor.white.withAlphaComponent(0.13)
            : NSColor.black.withAlphaComponent(0.09)).cgColor
        CATransaction.commit()
    }
}
