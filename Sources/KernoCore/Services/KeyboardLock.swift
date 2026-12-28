import AppKit
import Foundation
import os
import SwiftUI

// MARK: - Unlocking With Escape

/// Escape pressed five times within a few seconds ends cleaning. A cloth on the keyboard also
/// hits other keys, and any of them starts the sequence over.
public struct EscapeSequence: Sendable {
    public static let keyCode: Int64 = 53
    public static let length = 5
    /// Time allowed for the whole sequence, not between two presses.
    public static let allowedTime: TimeInterval = 10

    private var presses: [TimeInterval] = []

    public init() {}

    public var progress: Int { presses.count }
    public var isComplete: Bool { presses.count >= Self.length }

    public mutating func press(_ keyCode: Int64, at time: TimeInterval) {
        guard keyCode == Self.keyCode else { return restart() }
        presses = presses.filter { time - $0 < Self.allowedTime } + [time]
    }

    public mutating func restart() {
        presses = []
    }
}

// MARK: - Lock Mode & Full-Screen Unconstrained Overlay Window

public enum KeyboardLockMode: Equatable, Sendable {
    /// Full system-wide CGEventTap blocking keyboard, shortcuts, and pointer events.
    case eventTap
    /// AppKit focus + Kiosk presentation options + local event monitor fallback when TCC blocks CGEventTap.
    case localFallback
}

/// Borderless fullscreen overlay that refuses AppKit menu-bar/Dock frame constraining,
/// can become key for local fallback key swallowing, and avoids double-release on close.
final class CleaningOverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    init(screenFrame: NSRect) {
        super.init(
            contentRect: screenFrame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        isReleasedWhenClosed = false
        level = NSWindow.Level(rawValue: max(NSWindow.Level.screenSaver.rawValue, Int(CGShieldingWindowLevel())))
        isOpaque = true
        backgroundColor = NSColor.black
        hasShadow = false
        ignoresMouseEvents = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        setFrame(screenFrame, display: false)
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

// MARK: - Keyboard & Screen Cleaning Mode (Pure Black Display + Mouse Unlock Button + Esc × 5)

@MainActor
public final class KeyboardLockService: ObservableObject {
    public static let shared = KeyboardLockService()

    private static let logger = Logger(subsystem: "com.kerno.app", category: "KeyboardLock")

    @Published public private(set) var isLocked = false
    @Published public private(set) var unlockProgress = 0
    @Published public private(set) var permissionNeeded = false
    @Published public private(set) var activeMode: KeyboardLockMode?

    public let unlockThreshold = 5
    public var onLockStateChanged: ((Bool) -> Void)?

    struct Environment {
        var createEventTap: (CGEventMask, @escaping @convention(c) (CGEventTapProxy, CGEventType, CGEvent, UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>?, UnsafeMutableRawPointer?) -> CFMachPort?
        var installTap: (CFMachPort) -> CFRunLoopSource?
        var removeTap: (CFMachPort, CFRunLoopSource?) -> Void
        var addLocalMonitor: (@escaping (NSEvent) -> NSEvent?) -> Any?
        var removeLocalMonitor: (Any) -> Void
        var showOverlays: (KeyboardLockService) -> (windows: [NSWindow], unlockRect: NSRect, controlsRect: NSRect, primaryWindow: NSWindow?)
        var getPresentationOptions: () -> NSApplication.PresentationOptions
        var setPresentationOptions: (NSApplication.PresentationOptions) -> Void
        var activateApp: () -> Void
        var openAccessibilitySettings: () -> Void
        /// Returns the keyboard focus to the app that `activateApp` took it from.
        var restorePreviousApp: () -> Void = {}
        var screenFrames: () -> [NSRect] = { NSScreen.screens.map(\.frame) }

        @MainActor
        static func live() -> Environment {
            var previousApp: NSRunningApplication?
            return Environment(
                createEventTap: { mask, callback, userInfo in
                    CGEvent.tapCreate(
                        tap: .cgSessionEventTap,
                        place: .headInsertEventTap,
                        options: .defaultTap,
                        eventsOfInterest: mask,
                        callback: callback,
                        userInfo: userInfo
                    )
                },
                installTap: { tap in
                    let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
                    CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
                    CGEvent.tapEnable(tap: tap, enable: true)
                    return source
                },
                removeTap: { tap, source in
                    CGEvent.tapEnable(tap: tap, enable: false)
                    if let source {
                        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
                    }
                    CFMachPortInvalidate(tap)
                },
                addLocalMonitor: { handler in
                    let mask: NSEvent.EventTypeMask = [
                        .keyDown, .keyUp, .flagsChanged,
                        .leftMouseDown, .leftMouseUp,
                        .rightMouseDown, .rightMouseUp,
                        .otherMouseDown, .otherMouseUp,
                        .scrollWheel
                    ]
                    return NSEvent.addLocalMonitorForEvents(matching: mask, handler: handler)
                },
                removeLocalMonitor: { monitor in
                    NSEvent.removeMonitor(monitor)
                },
                showOverlays: { service in
                    service.makeLiveOverlays()
                },
                getPresentationOptions: {
                    NSApp.presentationOptions
                },
                setPresentationOptions: { options in
                    NSApp.presentationOptions = options
                },
                activateApp: {
                    let front = NSWorkspace.shared.frontmostApplication
                    previousApp = front == .current ? nil : front
                    NSApp.activate(ignoringOtherApps: true)
                },
                openAccessibilitySettings: {
                    let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
                    AXIsProcessTrustedWithOptions(options)
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                        NSWorkspace.shared.open(url)
                    }
                },
                restorePreviousApp: {
                    if let app = previousApp, !app.isTerminated { app.activate() }
                    previousApp = nil
                }
            )
        }
    }

    static let keyboardOnlyMask: CGEventMask = [
        CGEventType.keyDown,
        CGEventType.keyUp,
        CGEventType.flagsChanged
    ].reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }

    static let standardEventMask: CGEventMask = [
        CGEventType.keyDown,
        CGEventType.keyUp,
        CGEventType.flagsChanged,
        CGEventType.leftMouseDown,
        CGEventType.leftMouseUp,
        CGEventType.rightMouseDown,
        CGEventType.rightMouseUp,
        CGEventType.otherMouseDown,
        CGEventType.otherMouseUp,
        CGEventType.scrollWheel
    ].reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }

    static let fullEventMask: CGEventMask = standardEventMask | (CGEventMask(1) << 14) // NSSystemDefined media keys

    static let fallbackPresentationOptions: NSApplication.PresentationOptions = [
        .hideDock,
        .hideMenuBar,
        .disableProcessSwitching,
        .disableForceQuit,
        .disableSessionTermination,
        .disableHideApplication
    ]

    private let env: Environment
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var tapBlocksMouse = false
    private var localMonitor: Any?
    private var savedPresentationOptions: NSApplication.PresentationOptions?
    private var overlayWindows: [NSWindow] = []
    private var overlayScreenFrames: [NSRect] = []
    private var didActivateApp = false
    private var pressBeganOnUnlock = false
    private var unlockButtonScreenRect: NSRect = .zero
    private var controlsScreenRect: NSRect = .zero
    private var escapes = EscapeSequence()
    private var safetyTimer: Timer?

    private convenience init() {
        self.init(environment: .live())
    }

    init(environment: Environment) {
        self.env = environment
    }

    @discardableResult
    public func activate() -> Bool {
        guard !isLocked else { return true }

        escapes.restart()
        unlockProgress = 0

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let callback: @convention(c) (CGEventTapProxy, CGEventType, CGEvent, UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let service = Unmanaged<KeyboardLockService>.fromOpaque(userInfo).takeUnretainedValue()
            return service.handleEvent(type: type, event: event)
        }

        // Try progressively narrower event masks before falling back so restricted media-key taps
        // or strict macOS TCC policies never silently prevent cleaning mode from starting.
        let candidates: [(mask: CGEventMask, blocksMouse: Bool, label: String)] = [
            (Self.fullEventMask, true, "full"),
            (Self.standardEventMask, true, "standard"),
            (Self.keyboardOnlyMask, false, "keyboardOnly")
        ]

        var installedTap: CFMachPort?
        var blocksMouse = false
        var matchedLabel = "none"
        for candidate in candidates {
            if let tap = env.createEventTap(candidate.mask, callback, selfPtr) {
                installedTap = tap
                blocksMouse = candidate.blocksMouse
                matchedLabel = candidate.label
                break
            }
        }

        if let tap = installedTap {
            let source = env.installTap(tap)
            eventTap = tap
            runLoopSource = source
            tapBlocksMouse = blocksMouse
            permissionNeeded = false
            activeMode = .eventTap
            Self.logger.info("Activated keyboard cleaning mode via CGEventTap (\(matchedLabel, privacy: .public))")
        } else {
            // TCC denied CGEventTap (Accessibility missing or stale after rebuild):
            // activate full-screen Kiosk local fallback immediately so cleaning mode always turns on,
            // while surfacing a one-click Accessibility prompt inside the overlay.
            permissionNeeded = true
            activeMode = .localFallback
            tapBlocksMouse = false
            Self.logger.notice("CGEventTap unavailable (AXTrusted=\(AXIsProcessTrusted())); activating local Kiosk fallback")
        }

        isLocked = true
        pressBeganOnUnlock = false
        let primaryWindow = presentOverlays()

        if activeMode == .localFallback {
            savedPresentationOptions = env.getPresentationOptions()
            env.activateApp()
            didActivateApp = true
            primaryWindow?.makeKeyAndOrderFront(nil)
            env.setPresentationOptions(Self.fallbackPresentationOptions)
            localMonitor = env.addLocalMonitor { [weak self] event in
                self?.handleLocalEvent(event)
            }
        } else if !tapBlocksMouse {
            env.activateApp()
            didActivateApp = true
            primaryWindow?.makeKeyAndOrderFront(nil)
        }

        onLockStateChanged?(true)

        safetyTimer?.invalidate()
        safetyTimer = Timer.scheduledTimer(withTimeInterval: 600, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.deactivate() }
        }
        return true
    }

    private func presentOverlays() -> NSWindow? {
        let presentation = env.showOverlays(self)
        overlayWindows = presentation.windows
        overlayScreenFrames = env.screenFrames()
        unlockButtonScreenRect = presentation.unlockRect
        controlsScreenRect = presentation.controlsRect
        return presentation.primaryWindow
    }

    private static func dismiss(_ windows: [NSWindow]) {
        for win in windows {
            win.orderOut(nil)
            win.contentView = nil
            win.close()
        }
    }

    /// Covers a display that was connected while locked and moves the unlock button along with its screen.
    /// Hiding the Dock and the menu bar sends the same notification, so unchanged screens are ignored.
    func screensDidChange() {
        guard isLocked, env.screenFrames() != overlayScreenFrames else { return }
        let previous = overlayWindows
        let primaryWindow = presentOverlays()
        if didActivateApp { primaryWindow?.makeKeyAndOrderFront(nil) }
        Self.dismiss(previous)
        pressBeganOnUnlock = false
    }

    public func deactivate() {
        safetyTimer?.invalidate()
        safetyTimer = nil

        if let tap = eventTap {
            env.removeTap(tap, runLoopSource)
        }
        eventTap = nil
        runLoopSource = nil
        tapBlocksMouse = false

        if let monitor = localMonitor {
            env.removeLocalMonitor(monitor)
        }
        localMonitor = nil

        if let previousOptions = savedPresentationOptions {
            env.setPresentationOptions(previousOptions)
            savedPresentationOptions = nil
        }

        Self.dismiss(overlayWindows)
        overlayWindows.removeAll()
        overlayScreenFrames = []
        pressBeganOnUnlock = false
        if didActivateApp {
            didActivateApp = false
            env.restorePreviousApp()
        }
        unlockButtonScreenRect = .zero
        controlsScreenRect = .zero

        escapes.restart()
        unlockProgress = 0
        activeMode = nil
        if isLocked {
            isLocked = false
            Self.logger.info("Deactivated keyboard cleaning mode")
            onLockStateChanged?(false)
        }
    }

    public func openAccessibilitySettingsFromOverlay() {
        deactivate()
        env.openAccessibilitySettings()
    }

    /// Processes a keyDown event on the MainActor (used by both CGEventTap and local fallback monitor).
    @discardableResult
    func processKeyDown(keyCode: Int64, isAutoRepeat: Bool, timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        // A key held down is one press, however long it repeats.
        guard !isAutoRepeat else { return false }
        escapes.press(keyCode, at: timestamp)
        let done = escapes.isComplete
        unlockProgress = escapes.progress
        if done { deactivate() }
        return done
    }

    /// Works like a normal button: both the press and the release must be on it.
    func handlePointer(isUp: Bool, at point: NSPoint) {
        let inside = unlockButtonScreenRect.contains(point)
        guard isUp else {
            pressBeganOnUnlock = inside
            return
        }
        let unlock = inside && pressBeganOnUnlock
        pressBeganOnUnlock = false
        // The overlay must not close inside the event callback that is still using the tap.
        if unlock { DispatchQueue.main.async { [weak self] in self?.deactivate() } }
    }

    private func handleLocalEvent(_ event: NSEvent) -> NSEvent? {
        guard isLocked else { return event }
        switch event.type {
        case .keyDown:
            _ = processKeyDown(keyCode: Int64(event.keyCode), isAutoRepeat: event.isARepeat)
            return nil
        case .leftMouseDown, .leftMouseUp:
            let mouseLoc = NSEvent.mouseLocation
            if controlsScreenRect.contains(mouseLoc) {
                return event
            }
            return nil
        default:
            return nil
        }
    }

    /// Runs on the main run loop, where the tap is installed. Everything except the tap's own
    /// notices is swallowed.
    private nonisolated func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        MainActor.assumeIsolated {
            switch type {
            case .tapDisabledByTimeout, .tapDisabledByUserInput:
                // macOS switched the tap off; without it the keyboard would be live again.
                if let eventTap { CGEvent.tapEnable(tap: eventTap, enable: true) }
                return true
            case .leftMouseDown, .leftMouseUp:
                handlePointer(isUp: type == .leftMouseUp, at: NSEvent.mouseLocation)
            case .keyDown:
                processKeyDown(
                    keyCode: event.getIntegerValueField(.keyboardEventKeycode),
                    isAutoRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) == 1
                )
            default:
                break
            }
            return false
        } ? Unmanaged.passUnretained(event) : nil
    }

    private func makeLiveOverlays() -> (windows: [NSWindow], unlockRect: NSRect, controlsRect: NSRect, primaryWindow: NSWindow?) {
        let pointer = NSEvent.mouseLocation
        let primaryScreen = NSScreen.screens.first(where: { $0.frame.contains(pointer) })
            ?? NSScreen.main
            ?? NSScreen.screens.first

        var windows: [NSWindow] = []
        var unlockRect: NSRect = .zero
        var controlsRect: NSRect = .zero
        var primaryWindow: NSWindow?

        for screen in NSScreen.screens {
            let win = CleaningOverlayWindow(screenFrame: screen.frame)
            if screen == primaryScreen {
                let btnW = PureBlackCleaningOverlayView.unlockButtonWidth
                let btnH: CGFloat = 40
                let bottomOffset: CGFloat = 46
                let frame = win.frame
                unlockRect = NSRect(
                    x: frame.midX - btnW / 2.0,
                    y: frame.minY + bottomOffset,
                    width: btnW,
                    height: btnH
                )
                controlsRect = NSRect(
                    x: frame.midX - 240,
                    y: frame.minY + bottomOffset - 8,
                    width: 480,
                    height: btnH + 92
                )

                let host = NSHostingView(rootView: PureBlackCleaningOverlayView(
                    service: self,
                    buttonWidth: btnW,
                    buttonHeight: btnH,
                    bottomOffset: bottomOffset,
                    onUnlock: { [weak self] in self?.deactivate() },
                    onRequestFullAccess: { [weak self] in self?.openAccessibilitySettingsFromOverlay() }
                ))
                host.frame = NSRect(origin: .zero, size: frame.size)
                host.autoresizingMask = [.width, .height]
                win.contentView = host
                primaryWindow = win
            }
            win.orderFrontRegardless()
            windows.append(win)
        }

        return (windows, unlockRect, controlsRect, primaryWindow)
    }
}

struct PureBlackCleaningOverlayView: View {
    @ObservedObject var service: KeyboardLockService
    let buttonWidth: CGFloat
    let buttonHeight: CGFloat
    let bottomOffset: CGFloat
    let onUnlock: () -> Void
    let onRequestFullAccess: () -> Void

    static var unlockTitle: String { AppStrings.t("Выключить режим", "Exit Cleaning Mode") }

    /// Longer languages get a wider button, so the text never touches the rounded edge.
    static var unlockButtonWidth: CGFloat {
        let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        let text = (unlockTitle as NSString).size(withAttributes: [.font: font]).width
        return max(176, (text + 40).rounded(.up))
    }

    @State private var buttonHovered = false
    @State private var accessHovered = false

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.ignoresSafeArea()

            VStack(spacing: 12) {
                if service.unlockProgress > 0 {
                    HStack(spacing: 7) {
                        ForEach(0..<service.unlockThreshold, id: \.self) { idx in
                            Circle()
                                .fill(idx < service.unlockProgress ? Color(nsColor: .controlAccentColor) : Color.white.opacity(0.20))
                                .frame(width: 8, height: 8)
                        }
                    }
                }

                if service.activeMode == .localFallback {
                    Button(action: onRequestFullAccess) {
                        Text(AppStrings.t(
                            "Базовая блокировка · разрешить полную в «Универсальном доступе»",
                            "Basic lock · allow full block in Accessibility"
                        ))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color(nsColor: .systemOrange).opacity(accessHovered ? 0.95 : 0.72))
                    }
                    .buttonStyle(.plain)
                    .onHover { accessHovered = $0 }
                }

                Text(AppStrings.t("Esc × 5 или нажмите кнопку ниже", "Press Esc × 5 or click below"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.32))

                Button(action: onUnlock) {
                    Text(Self.unlockTitle)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(buttonHovered ? 0.95 : 0.72))
                        .frame(width: buttonWidth, height: buttonHeight)
                        .background(
                            Capsule()
                                .fill(Color.white.opacity(buttonHovered ? 0.18 : 0.10))
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(Color.white.opacity(buttonHovered ? 0.30 : 0.16), lineWidth: 0.7)
                        )
                }
                .buttonStyle(.plain)
                .onHover { buttonHovered = $0 }
            }
            .padding(.bottom, bottomOffset)
        }
    }
}
