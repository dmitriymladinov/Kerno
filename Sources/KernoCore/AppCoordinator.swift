import AppKit
import Combine
import Foundation
import ServiceManagement
import SwiftUI

// MARK: - Launch at Login Helper

public enum LaunchAtLoginHelper {
    public static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    @discardableResult
    public static func toggle() -> Bool {
        let target = !isEnabled
        do {
            if target {
                try SMAppService.mainApp.register()
            } else if SMAppService.mainApp.status == .enabled || SMAppService.mainApp.status == .requiresApproval {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            if target && SMAppService.mainApp.status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
            }
        }
        return isEnabled
    }
}

// MARK: - Main Application Coordinator

@MainActor
public final class AppCoordinator: NSObject, NSApplicationDelegate {
    public nonisolated static let reopenNotification = Notification.Name("com.kerno.app.reopen")

    private var statusItem: NSStatusItem!
    private var highlightBackdrop: StatusHighlightBackdrop?
    private var appearanceObservation: NSKeyValueObservation?
    private var lastAppearanceDark: Bool?
    private var usesSystemMenuTracking = false

    // Main menu bar popover panel (fixed 336x472 across all tabs, pre-warmed for 0 ms open latency)
    private let mainPanel = BorderlessGlassPanel(size: NSSize(width: JouleStyle.panelWidth, height: JouleStyle.panelHeight))
    private let mainNav = MainPanelNavigationState(initialTab: .mixer)
    private var mainPanelHost: FloatingShadowHost?
    private var tabSubscription: AnyCancellable?
    private var mainCardFrame: NSRect = .zero
    private var isMainShown = false

    // Clipboard history with hover details and Hold-Space preview
    private let clipboardPanel = BorderlessGlassPanel(size: ClipboardPanelView.panelSize, level: .floating)
    private let clipboardPreview = ClipboardPreviewController()
    private var clipboardCardFrame: NSRect = .zero
    private var isClipboardShown = false

    // Floating Quick Panel (horizontal 344x78 icon bar, expands to 368x436 for Cleaner/Uninstaller)
    private let quickPanel = BorderlessGlassPanel(size: QuickPanelView.barSize, level: .floating)
    private let quickNav = QuickPanelNavigationState()
    private var quickCardFrame: NSRect = .zero
    private var isQuickShown = false

    // Floating Selection Translation Pill (⌃⌘T, pure refractive Liquid Glass pill right next to selection!)
    private let selectionTranslatePanel = BorderlessGlassPanel(size: SelectionTranslatePopupView.initialSize, level: .floating)
    private let selectionTranslateState = SelectionTranslateState()
    private var selectionTranslateFrame: NSRect = .zero
    private var selectionTranslateAnchorRect: CGRect?
    private var selectionTranslateSession = 0
    private var selectionTranslateCursor: CGPoint = .zero
    private var isSelectionTranslateShown = false

    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?

    private let settings = PanelSettings.shared

    public override init() {
        super.init()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        installEditMainMenu()
        configureStatusItem()
        configureShortcuts()

        AudioEngine.shared.start()
        ClipboardVault.shared.startMonitoring()
        // Loads only the history, so an older plain file is encrypted now and not at the first translation.
        _ = TranslatorEngine.shared
        _ = ScrollActivityCoordinator.shared

        KeyboardLockService.shared.onLockStateChanged = { [weak self] locked in
            self?.updateStatusIcon(cleaningActive: locked)
        }

        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleExternalReopen),
            name: Self.reopenNotification,
            object: nil
        )

        let wnc = NSWorkspace.shared.notificationCenter
        wnc.addObserver(
            self,
            selector: #selector(handleWorkspaceDismissEvent),
            name: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil
        )
        wnc.addObserver(
            self,
            selector: #selector(handleWorkspaceDismissEvent),
            name: NSWorkspace.willSleepNotification,
            object: nil
        )
        wnc.addObserver(
            self,
            selector: #selector(handleWorkspaceDismissEvent),
            name: NSWorkspace.screensDidSleepNotification,
            object: nil
        )
        wnc.addObserver(
            self,
            selector: #selector(handleAnotherAppDidActivate(_:)),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScreensChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleLanguageChanged),
            name: NSLocale.currentLocaleDidChangeNotification,
            object: nil
        )
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleLanguageChanged),
            name: Notification.Name("AppleLanguagePreferencesChangedNotification"),
            object: nil
        )

        // Only poll Audio when on Mixer tab and Telemetry scoped strictly to System or Disk — zero wasted CPU!
        tabSubscription = mainNav.$selectedTab.sink { [weak self] tab in
            guard let self, self.isMainShown else { return }
            self.syncLivePolling(for: tab)
        }

        // Pre-warm the Liquid Glass main panel, launch-at-login status, and initial telemetry offscreen.
        // Reading SMAppService.mainApp.status once at startup avoids a 280ms backgroundtaskmanagementd
        // XPC spike every time the user opens the panel.
        DispatchQueue.main.async { [weak self] in
            self?.ensureMainPanelPrepared()
            TelemetryEngine.shared.sampleNow(includeProcesses: true)
            Task.detached(priority: .utility) {
                let enabled = SMAppService.mainApp.status == .enabled
                await MainActor.run { [weak self] in
                    self?.mainNav.launchAtLoginOn = enabled
                }
            }
            // Capture one clean post-startup CPU/GPU delta after launch settles so the very first
            // panel open already shows realistic calm readings instead of a launch burst.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.85) { [weak self] in
                guard let self, !self.isMainShown else { return }
                TelemetryEngine.shared.sampleNow(includeProcesses: true)
            }
        }
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainPanel()
        return false
    }

    public func applicationWillTerminate(_ notification: Notification) {
        appearanceObservation?.invalidate()
        appearanceObservation = nil
        removeMonitors()
        HotkeyCenter.shared.unregisterAll()
        KeyboardLockService.shared.deactivate()
        ClipboardVault.shared.stopMonitoring()
        ClipboardVault.shared.flushToDisk()
        ClipboardVault.shared.removeExports(olderThan: 0)
        AudioEngine.shared.shutdown()
        TelemetryEngine.shared.setMode(.off)
        TranslatorEngine.shared.shutdown()
        PowerStayAwakeService.shared.shutdown()
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
    }

    @objc private func handleExternalReopen() {
        showMainPanel()
    }

    @objc private func handleWorkspaceDismissEvent() {
        closeAllPanels()
    }

    @objc private func handleScreensChanged() {
        closeAllPanels()
        KeyboardLockService.shared.screensDidChange()
    }

    @objc private func handleAnotherAppDidActivate(_ notification: Notification) {
        guard isMainShown else { return }
        if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
           app.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            return
        }
        closeMainPanel()
    }

    @objc private nonisolated func handleLanguageChanged() {
        Task { @MainActor [weak self] in self?.followSystemLanguage() }
    }

    /// The main panel is kept ready off screen, so it is built again in the new language.
    /// The other windows are created at every opening.
    private func followSystemLanguage() {
        guard AppStrings.refresh() else { return }
        closeAllPanels()
        mainPanelHost = nil
        ensureMainPanelPrepared()
    }

    private func closeAllPanels() {
        if isMainShown { closeMainPanel() }
        if isClipboardShown { closeClipboardPanel() }
        if isQuickShown { closeQuickPanel() }
        if isSelectionTranslateShown { closeSelectionTranslatePanel() }
    }

    // MARK: - Edit Menu

    /// Kerno shows no menu bar menus, but text fields take ⌘C, ⌘V and the rest from this one.
    private func installEditMainMenu() {
        let commands: [(title: String, action: String, key: String)] = [
            ("Undo", "undo:", "z"), ("Redo", "redo:", "Z"),
            ("Cut", "cut:", "x"), ("Copy", "copy:", "c"),
            ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a"),
            ("Quit Kerno", "terminate:", "q")
        ]
        let menu = NSMenu(title: "Edit")
        menu.items = commands.map { NSMenuItem(title: $0.title, action: Selector(($0.action)), keyEquivalent: $0.key) }
        let bar = NSMenu()
        // AppKit treats the first menu as the application menu.
        bar.items = [NSMenuItem(), NSMenuItem()]
        bar.items[0].submenu = NSMenu()
        bar.items[1].submenu = menu
        NSApp.mainMenu = bar
    }

    // MARK: - Status Bar Setup (Strict macos skill compliance + full hit-fill for ⌘-drag)

    private func configureStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.autosaveName = "KernoMenuBarItem"
        statusItem.isVisible = true

        guard let button = statusItem.button else { return }
        button.setAccessibilityLabel("Kerno")
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleNone
        button.wantsLayer = true
        let hitFillColor = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 2.0 / 255.0).cgColor
        button.layer?.backgroundColor = hitFillColor
        if let host = button.window?.contentView {
            host.wantsLayer = true
            host.layer?.backgroundColor = hitFillColor
        }

        let isDarkAppearance: @Sendable (NSAppearance) -> Bool = { appearance in
            let match = appearance.bestMatch(from: [.darkAqua, .vibrantDark, .aqua, .vibrantLight])
            return match == .darkAqua || match == .vibrantDark
        }
        lastAppearanceDark = isDarkAppearance(button.effectiveAppearance)
        appearanceObservation = button.observe(\.effectiveAppearance, options: [.new]) { [weak self, weak button] _, _ in
            Task { @MainActor [weak self, weak button] in
                guard let self, let btn = button else { return }
                let dark = isDarkAppearance(btn.effectiveAppearance)
                guard self.lastAppearanceDark != dark else { return }
                self.lastAppearanceDark = dark
                self.updateStatusIcon(cleaningActive: KeyboardLockService.shared.isLocked)
            }
        }
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleThemeChanged),
            name: Notification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil
        )

        updateStatusIcon(cleaningActive: false)

        #if compiler(>=6.4)
        if #available(macOS 27.0, *) {
            usesSystemMenuTracking = true
            statusItem.expandedInterfaceDelegate = self
            return
        }
        #endif

        (button.cell as? NSButtonCell)?.highlightsBy = []
        button.target = self
        button.action = #selector(statusItemClicked(_:))
        button.sendAction(on: [.leftMouseDown, .rightMouseDown])
    }

    @objc private func handleThemeChanged() {
        DispatchQueue.main.async { [weak self] in
            self?.updateStatusIcon(cleaningActive: KeyboardLockService.shared.isLocked)
        }
    }

    private func updateStatusIcon(cleaningActive: Bool) {
        guard let button = statusItem?.button else { return }
        let hitFillColor = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 2.0 / 255.0).cgColor
        button.wantsLayer = true
        button.layer?.backgroundColor = hitFillColor
        if let host = button.window?.contentView {
            host.wantsLayer = true
            host.layer?.backgroundColor = hitFillColor
        }
        let img = StatusIconRenderer.makeTemplateIcon(
            cleaningActive: cleaningActive,
            appearance: button.effectiveAppearance
        )
        button.image = img
        if statusItem.length != img.size.width {
            statusItem.length = img.size.width
        }
        button.toolTip = isMainShown ? nil : "Kerno"
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        guard !KeyboardLockService.shared.isLocked else { return }
        if isMainShown {
            closeMainPanel()
        } else {
            showMainPanel()
        }
    }

    private func syncHighlightBackdrop(visible: Bool) {
        guard !usesSystemMenuTracking,
              let button = statusItem?.button,
              let host = button.window?.contentView else { return }
        if !visible {
            highlightBackdrop?.isHidden = true
            return
        }
        let pill: StatusHighlightBackdrop
        if let existing = highlightBackdrop, existing.superview === host {
            pill = existing
        } else {
            highlightBackdrop?.removeFromSuperview()
            let created = StatusHighlightBackdrop(frame: .zero)
            if let anchor = button.superview, anchor.superview === host {
                host.addSubview(created, positioned: .below, relativeTo: anchor)
            } else {
                host.addSubview(created, positioned: .below, relativeTo: button)
            }
            highlightBackdrop = created
            pill = created
        }
        let h = min(24.0, host.bounds.height)
        let y = round((host.bounds.height - h) / 2.0)
        pill.frame = NSRect(x: 0, y: y, width: host.bounds.width, height: h)
        pill.isHidden = false
        pill.needsLayout = true
        pill.layoutSubtreeIfNeeded()
    }

    // MARK: - Global Shortcuts

    private func configureShortcuts() {
        settings.run = { [weak self] button in
            // The click's own gesture must end before its window closes.
            DispatchQueue.main.async { self?.run(button) }
        }
        settings.connect { [weak self] shortcut, binding in
            guard let binding else {
                HotkeyCenter.shared.unregister(id: shortcut.rawValue)
                self?.closeQuickPanel()
                return true
            }
            return HotkeyCenter.shared.register(id: shortcut.rawValue, binding: binding) { [weak self] in
                guard let self else { return }
                // Carbon delivers already registered combinations before the local key monitor.
                if let target = self.settings.recording {
                    self.settings.assign(binding, to: target)
                    return
                }
                guard !KeyboardLockService.shared.isLocked else { return }
                switch shortcut {
                case .clipboard: self.toggleClipboardPanel()
                case .quickPanel: self.toggleQuickPanel()
                case .translate: self.triggerSelectionTranslate()
                }
            }
        }
    }

    // MARK: - Main Popover Panel (Unified 336×472 Fixed Size, Zero-Latency Prewarmed Glass)

    @discardableResult
    private func ensureMainPanelPrepared() -> FloatingShadowHost {
        if let existing = mainPanelHost {
            return existing
        }
        let size = NSSize(width: JouleStyle.panelWidth, height: JouleStyle.panelHeight)
        let actions = MainPanelActions(
            activateApp: { [weak self] app in
                self?.closeMainPanel()
                if let url = app.bundleURL {
                    let cfg = NSWorkspace.OpenConfiguration()
                    cfg.activates = true
                    NSWorkspace.shared.openApplication(at: url, configuration: cfg, completionHandler: nil)
                } else {
                    app.activate(options: [.activateAllWindows])
                }
            },
            toggleLaunchAtLogin: { LaunchAtLoginHelper.toggle() },
            readLaunchAtLogin: { LaunchAtLoginHelper.isEnabled },
            quitApp: { NSApp.terminate(nil) }
        )

        let card = GlassSurfaceFactory.makeCard(
            rootView: MainPanelView(navigation: mainNav, actions: actions),
            size: size,
            cornerRadius: JouleStyle.panelCornerRadius
        )
        let host = FloatingShadowHost(cardView: card, cardSize: size, cornerRadius: JouleStyle.panelCornerRadius)
        host.onOutsideClick = { [weak self] in self?.closeMainPanel() }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let button = statusItem?.button, let win = button.window {
            let btnInWin = button.convert(button.bounds, to: nil)
            let btnScreen = win.convertToScreen(btnInWin)
            let screen = win.screen ?? NSScreen.main
            let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let preFrame = PanelPlacement.anchoredFrame(anchorRect: btnScreen, visibleScreen: visible, size: size)
            mainCardFrame = preFrame
            mainPanel.setFrame(FloatingShadowHost.windowFrame(for: preFrame), display: false)
        }
        mainPanel.contentView = host
        mainPanel.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()
        mainPanel.displayIfNeeded()
        CATransaction.commit()

        mainPanelHost = host
        return host
    }

    public func showMainPanel(selecting tab: MainPanelTab? = nil) {
        guard !KeyboardLockService.shared.isLocked else { return }
        followSystemLanguage()
        if isClipboardShown { closeClipboardPanel() }
        if isQuickShown { closeQuickPanel() }
        if isSelectionTranslateShown { closeSelectionTranslatePanel() }
        let targetTab = tab ?? mainNav.firstTab
        if mainNav.selectedTab != targetTab {
            mainNav.selectedTab = targetTab
        }

        guard let button = statusItem?.button else { return }
        let host = ensureMainPanelPrepared()

        let size = NSSize(width: JouleStyle.panelWidth, height: JouleStyle.panelHeight)
        let btnInWin = button.convert(button.bounds, to: nil)
        let btnScreen = button.window?.convertToScreen(btnInWin) ?? .zero
        let screen = button.window?.screen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let cardFrame = PanelPlacement.anchoredFrame(anchorRect: btnScreen, visibleScreen: visible, size: size)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if mainCardFrame != cardFrame {
            mainCardFrame = cardFrame
            mainPanel.setFrame(FloatingShadowHost.windowFrame(for: cardFrame), display: false)
            host.layoutSubtreeIfNeeded()
        }
        mainPanel.orderFrontRegardless()
        mainPanel.makeKey()
        CATransaction.commit()

        isMainShown = true
        statusItem.button?.toolTip = nil
        syncHighlightBackdrop(visible: true)
        installMonitors()

        // Start tab-scoped polling on the next tick with zero synchronous XPC or layout churn.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isMainShown else { return }
            self.syncLivePolling(for: self.mainNav.selectedTab)
        }
    }

    private func syncLivePolling(for tab: MainPanelTab) {
        AudioEngine.shared.setPanelVisible(tab == .mixer)
        switch tab {
        case .system:
            TelemetryEngine.shared.setMode(.system)
        case .disk:
            TelemetryEngine.shared.setMode(.disk)
        case .translator:
            TelemetryEngine.shared.setMode(.off)
            TranslatorEngine.shared.warmUp()
        case .mixer, .settings:
            TelemetryEngine.shared.setMode(.off)
        }
    }

    public func closeMainPanel() {
        guard isMainShown else { return }
        isMainShown = false
        settings.cancelRecording()
        SystemCleanerService.shared.panelDidClose()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mainPanel.orderOut(nil)
        CATransaction.commit()
        statusItem.button?.toolTip = "Kerno"
        syncHighlightBackdrop(visible: false)
        #if compiler(>=6.4)
        if #available(macOS 27.0, *) {
            statusItem.expandedInterfaceSession?.cancel()
        }
        #endif
        AudioEngine.shared.setPanelVisible(false)
        TelemetryEngine.shared.setMode(.off)
        cleanupMonitorsIfIdle()

        // Silently reset the offscreen prewarmed panel back to the user's first tab
        // so the next open always starts on slot #1 with zero frame flash.
        let first = mainNav.firstTab
        if mainNav.selectedTab != first {
            mainNav.selectedTab = first
        }
    }

    // MARK: - Floating Clipboard History Panel (⌘B)

    public func toggleClipboardPanel() {
        if isClipboardShown {
            closeClipboardPanel()
        } else {
            showClipboardPanel()
        }
    }

    public func showClipboardPanel() {
        guard let screen = screenUnderPointer() else { return }
        followSystemLanguage()
        closeMainPanel()
        closeQuickPanel()
        closeSelectionTranslatePanel()
        ClipboardVault.shared.bumpActivity()

        let available = screen.visibleFrame.width - 16
        let layout = ClipboardWidth.preferred(available: available)
        let size = layout.size
        let radius = ClipboardPanelView.cornerRadius
        clipboardPreview.reset()
        var view = ClipboardPanelView(
            previewController: clipboardPreview, layout: layout,
            onDismiss: { [weak self] in self?.closeClipboardPanel() },
            translateAt: { [weak self] text, button in
                guard let self else { return }
                if self.selectionTranslatePanel.parent === self.clipboardPanel {
                    self.closeSelectionTranslatePanel()
                    return
                }
                self.presentTranslation(text: text, anchorRect: button,
                                        cursor: CGPoint(x: button.midX, y: button.midY), fromClipboard: true)
            }
        )
        view.availableWidth = available
        view.onResize = { [weak self] choice in
            guard let self, self.isClipboardShown else { return }
            UserDefaults.standard.set(choice.rawValue, forKey: ClipboardWidth.key)
            self.closeSelectionTranslatePanel()
            self.clipboardCardFrame = PanelPlacement.middleFrame(screen: screen.frame, visibleScreen: screen.visibleFrame, size: choice.size)
            self.clipboardPanel.setFrame(FloatingShadowHost.windowFrame(for: self.clipboardCardFrame), display: true)
            self.clipboardPanel.contentView?.layoutSubtreeIfNeeded()
        }
        let card = GlassSurfaceFactory.makeCard(
            rootView: view,
            size: size,
            cornerRadius: radius,
            interactive: false
        )
        let cardFrame = PanelPlacement.middleFrame(screen: screen.frame, visibleScreen: screen.visibleFrame, size: size)
        clipboardCardFrame = cardFrame

        let host = FloatingShadowHost(cardView: card, cardSize: size, cornerRadius: radius)
        host.onOutsideClick = { [weak self] in self?.closeClipboardPanel() }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        clipboardPanel.setFrame(FloatingShadowHost.windowFrame(for: cardFrame), display: false)
        clipboardPanel.contentView = host
        clipboardPanel.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()
        clipboardPanel.acceptsMouseMovedEvents = true
        ClipboardMotion.enter(host, from: ClipboardMotion.windowScale, duration: 0.24)
        clipboardPanel.orderFrontRegardless()
        clipboardPanel.makeKey()
        clipboardPanel.makeFirstResponder(nil)
        CATransaction.commit()
        isClipboardShown = true
        installMonitors()
    }

    public func closeClipboardPanel() {
        guard isClipboardShown else { return }
        isClipboardShown = false
        if selectionTranslatePanel.parent === clipboardPanel { closeSelectionTranslatePanel() }
        clipboardPreview.reset()
        ClipboardThumbnailCache.shared.clearFullPreviews()
        clipboardPanel.orderOut(nil)
        clipboardPanel.contentView = nil
        cleanupMonitorsIfIdle()
    }

    // MARK: - Floating Horizontal Quick Panel (⌃⌘B)

    public func toggleQuickPanel() {
        if isQuickShown {
            closeQuickPanel()
        } else {
            showQuickPanel(tool: nil)
        }
    }

    /// The buttons in Settings work even while the quick panel itself is turned off.
    private func run(_ button: QuickButton) {
        switch button {
        case .keyboard:
            closeMainPanel()
            KeyboardLockService.shared.activate()
        case .cleaner: showQuickPanel(tool: .cleaner)
        case .uninstaller: showQuickPanel(tool: .uninstaller)
        case .clipboard: showClipboardPanel()
        case .translator: mainNav.selectedTab = .translator
        }
    }

    public func showQuickPanel(tool: QuickToolMode?) {
        guard settings.enabled || tool != nil, screenUnderPointer() != nil else { return }
        followSystemLanguage()
        closeMainPanel()
        closeClipboardPanel()
        closeSelectionTranslatePanel()
        AppUninstallerService.shared.panelDidOpen()
        quickNav.activeTool = tool
        presentQuickPanelContent(tool: tool)
        isQuickShown = true
        installMonitors()
    }

    private func presentQuickPanelContent(tool: QuickToolMode?) {
        // "Back" from a tool that was opened in Settings while the quick panel is off.
        if tool == nil, !settings.enabled { closeQuickPanel(); return }
        guard let screen = screenUnderPointer() else { return }
        let size = tool == nil ? QuickPanelView.barSize : QuickPanelView.toolSize
        let radius: CGFloat = tool == nil ? 39.0 : JouleStyle.panelCornerRadius

        let view = QuickPanelView(
            nav: quickNav,
            onDismiss: { [weak self] in self?.closeQuickPanel() },
            onModeChanged: { [weak self] nextTool in
                self?.presentQuickPanelContent(tool: nextTool)
            },
            onStartKeyboardCleaning: { KeyboardLockService.shared.activate() },
            onOpenClipboard: { [weak self] in self?.showClipboardPanel() },
            onOpenTranslator: { [weak self] in self?.showMainPanel(selecting: .translator) }
        )

        let card = GlassSurfaceFactory.makeCard(
            rootView: view,
            size: size,
            cornerRadius: radius,
            interactive: tool == nil
        )
        let cardFrame = PanelPlacement.centeredFrame(visibleScreen: screen.visibleFrame, size: size)
        quickCardFrame = cardFrame

        let host = FloatingShadowHost(cardView: card, cardSize: size, cornerRadius: radius)
        host.onOutsideClick = { [weak self] in self?.closeQuickPanel() }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        quickPanel.setFrame(FloatingShadowHost.windowFrame(for: cardFrame), display: true)
        quickPanel.contentView = host
        quickPanel.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()
        CATransaction.commit()

        quickPanel.orderFrontRegardless()
        quickPanel.makeKey()
    }

    public func closeQuickPanel() {
        guard isQuickShown else { return }
        isQuickShown = false
        quickPanel.orderOut(nil)
        quickPanel.contentView = nil
        quickNav.activeTool = nil
        SystemCleanerService.shared.panelDidClose()
        AppUninstallerService.shared.panelDidClose()
        cleanupMonitorsIfIdle()
    }

    // MARK: - Floating Selection Translation Popup (⌃⌘T)

    public func triggerSelectionTranslate() {
        followSystemLanguage()
        closeSelectionTranslatePanel()
        let cursorAtPress = NSEvent.mouseLocation
        SelectionCapture.capture { [weak self] outcome in
            guard let self else { return }
            switch outcome {
            case .captured(let text, let anchorRect):
                self.showSelectionTranslatePopup(text: text, anchorRect: anchorRect, cursor: cursorAtPress)
            case .permissionRequired:
                self.showSelectionTranslateNotice(
                    AppStrings.t("Разрешите Kerno в «Универсальном доступе» (нажмите)", "Allow Kerno in Accessibility (click to open)"),
                    isPermission: true,
                    cursor: cursorAtPress,
                    autoDismissAfter: 4.5
                )
            case .emptySelection:
                self.showSelectionTranslateNotice(
                    AppStrings.t("Выделите текст для перевода", "Select text to translate"),
                    isPermission: false,
                    cursor: cursorAtPress,
                    autoDismissAfter: 1.5
                )
            }
        }
    }

    private func showSelectionTranslateNotice(_ message: String, isPermission: Bool, cursor: CGPoint, autoDismissAfter: TimeInterval) {
        closeMainPanel()
        closeClipboardPanel()
        closeQuickPanel()

        selectionTranslateAnchorRect = nil
        selectionTranslateCursor = cursor
        selectionTranslateState.onContentResized = { [weak self] fittedSize in
            guard let self, self.isSelectionTranslateShown else { return }
            self.renderSelectionTranslatePill(size: fittedSize)
        }
        let size = SelectionTranslatePopupView.measurePillSize(for: message)
        selectionTranslateState.showNotice(message, isPermission: isPermission)
        renderSelectionTranslatePill(size: size)
        isSelectionTranslateShown = true
        installMonitors()

        selectionTranslateSession += 1
        let session = selectionTranslateSession
        DispatchQueue.main.asyncAfter(deadline: .now() + autoDismissAfter) { [weak self] in
            // A newer popup, even with the same text, has its own time on screen.
            guard let self, self.isSelectionTranslateShown, self.selectionTranslateSession == session else { return }
            self.closeSelectionTranslatePanel()
        }
    }

    public func showSelectionTranslatePopup(text: String, anchorRect: CGRect?, cursor: CGPoint) {
        presentTranslation(text: text, anchorRect: anchorRect, cursor: cursor, fromClipboard: false)
    }

    private func presentTranslation(text: String, anchorRect: CGRect?, cursor: CGPoint, fromClipboard: Bool) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        closeSelectionTranslatePanel()
        if fromClipboard {
            clipboardPreview.hover.lockDetail(true)
            clipboardPreview.onRowDuringTranslation = { [weak self] in self?.closeSelectionTranslatePanel() }
            clipboardPanel.addChildWindow(selectionTranslatePanel, ordered: .above)
        } else {
            closeMainPanel()
            closeClipboardPanel()
            closeQuickPanel()
        }
        selectionTranslateAnchorRect = anchorRect
        selectionTranslateCursor = cursor
        selectionTranslateState.onContentResized = { [weak self] fittedSize in
            guard let self, self.isSelectionTranslateShown else { return }
            self.renderSelectionTranslatePill(size: fittedSize)
        }
        isSelectionTranslateShown = true
        selectionTranslateSession += 1
        selectionTranslateState.start(text: text)
        if selectionTranslateState.isTranslating {
            renderSelectionTranslatePill(size: SelectionTranslatePopupView.initialSize)
        }
        installMonitors()
    }

    private func renderSelectionTranslatePill(size: NSSize) {
        let radius = SelectionTranslatePopupView.cornerRadius(for: size)
        let view = SelectionTranslatePopupView(state: selectionTranslateState, size: size)
        let card = GlassSurfaceFactory.makeCard(
            rootView: view,
            size: size,
            cornerRadius: radius,
            interactive: true
        )
        guard let screen = screenContaining(selectionTranslateAnchorRect?.origin ?? selectionTranslateCursor) else { return }
        let cardFrame = SelectionCapture.popupFrame(
            anchorRect: selectionTranslateAnchorRect,
            cursor: selectionTranslateCursor,
            visibleScreen: screen.visibleFrame,
            size: size
        )
        selectionTranslateFrame = cardFrame

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // An oversized transparent shadow window would intercept the button just below the pill.
        let attached = selectionTranslatePanel.parent === clipboardPanel
        selectionTranslatePanel.hasShadow = attached
        selectionTranslatePanel.setFrame(attached ? cardFrame : FloatingShadowHost.windowFrame(for: cardFrame), display: false)
        if attached {
            selectionTranslatePanel.contentView = card
        } else {
            let host = FloatingShadowHost(cardView: card, cardSize: size, cornerRadius: radius)
            host.onOutsideClick = { [weak self] in self?.closeSelectionTranslatePanel() }
            selectionTranslatePanel.contentView = host
        }
        selectionTranslatePanel.layoutIfNeeded()
        selectionTranslatePanel.contentView?.layoutSubtreeIfNeeded()
        CATransaction.commit()

        selectionTranslatePanel.orderFrontRegardless()
        selectionTranslatePanel.makeKey()
    }

    public func closeSelectionTranslatePanel() {
        guard isSelectionTranslateShown else { return }
        isSelectionTranslateShown = false
        selectionTranslateState.cancel()
        selectionTranslateState.onContentResized = nil
        let attached = selectionTranslatePanel.parent === clipboardPanel
        if attached {
            clipboardPanel.removeChildWindow(selectionTranslatePanel)
            clipboardPreview.onRowDuringTranslation = nil
            clipboardPreview.hover.lockDetail(false)
        }
        selectionTranslatePanel.orderOut(nil)
        selectionTranslatePanel.contentView = nil
        if attached && isClipboardShown { clipboardPanel.makeKey() }
        cleanupMonitorsIfIdle()
    }

    /// Nil only while no display is connected, for example with the lid closed.
    private func screenContaining(_ point: CGPoint) -> NSScreen? {
        NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main ?? NSScreen.screens.first
    }

    // MARK: - Event Monitors

    private func screenUnderPointer() -> NSScreen? {
        screenContaining(NSEvent.mouseLocation)
    }

    private func installMonitors() {
        if globalClickMonitor == nil {
            globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    let loc = NSEvent.mouseLocation
                    if self.isMainShown {
                        if self.mainCardFrame.contains(loc) { return }
                        if !self.usesSystemMenuTracking, let bw = self.statusItem?.button?.window, bw.frame.contains(loc) { return }
                        self.closeMainPanel()
                    }
                    if self.isClipboardShown && !self.clipboardCardFrame.contains(loc) {
                        self.closeClipboardPanel()
                    }
                    if self.isQuickShown && !self.quickCardFrame.contains(loc) {
                        self.closeQuickPanel()
                    }
                    if self.isSelectionTranslateShown && !self.selectionTranslateFrame.contains(loc) {
                        self.closeSelectionTranslatePanel()
                    }
                }
            }
        }
        if localKeyMonitor == nil {
            localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .leftMouseDown, .rightMouseDown]) { [weak self] event in
                guard let self else { return event }
                if event.type == .leftMouseDown || event.type == .rightMouseDown {
                    if event.window === self.clipboardPanel, self.selectionTranslatePanel.parent === self.clipboardPanel,
                       self.selectionTranslateAnchorRect?.contains(self.clipboardPanel.convertPoint(toScreen: event.locationInWindow)) != true {
                        self.closeSelectionTranslatePanel()
                    }
                    return event
                }
                if event.type == .keyDown && event.keyCode == 53 && self.isSelectionTranslateShown {
                    self.closeSelectionTranslatePanel()
                    return nil
                }

                if self.isMainShown, self.settings.recording != nil, event.type == .keyDown {
                    self.settings.capture(event)
                    return nil
                }

                if self.isClipboardShown, self.clipboardPreview.sharing.menu != nil {
                    if event.type == .keyDown && event.keyCode == 53 {
                        self.clipboardPreview.sharing.close()
                        return nil
                    }
                    return event
                }

                // Hold Space over any photo/screenshot in Clipboard History to show enlarged preview
                // (never hijack Space while actively typing a search query)
                if event.keyCode == 49 && self.isClipboardShown {
                    let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                    if event.type == .keyDown && mods.isEmpty {
                        if !self.clipboardPreview.isActivelyTypingInSearch,
                           self.clipboardPreview.beginSpacePreview() {
                            return nil
                        }
                    } else if event.type == .keyUp {
                        if self.clipboardPreview.isPreviewing {
                            self.clipboardPreview.endSpacePreview()
                            return nil
                        }
                    }
                }
                guard event.type == .keyDown else { return event }

                if event.keyCode == 53 { // Escape
                    if self.isClipboardShown && self.clipboardPreview.isPreviewing {
                        self.clipboardPreview.endSpacePreview()
                        return nil
                    }
                    if self.isClipboardShown && self.clipboardPreview.isSearchOpen {
                        self.clipboardPreview.closeSearch()
                        self.clipboardPanel.makeFirstResponder(nil)
                        return nil
                    }
                    if self.isQuickShown && self.quickNav.activeTool != nil {
                        self.quickNav.activeTool = nil
                        self.presentQuickPanelContent(tool: nil)
                        return nil
                    }
                    if self.isMainShown { self.closeMainPanel(); return nil }
                    if self.isClipboardShown { self.closeClipboardPanel(); return nil }
                    if self.isQuickShown { self.closeQuickPanel(); return nil }
                }
                // Tab cycles target language (RU/EN/RO) cleanly inside the button-free translation pill
                if event.keyCode == 48 && self.isSelectionTranslateShown {
                    self.selectionTranslateState.cycleTargetLanguage()
                    return nil
                }
                let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                if mods == .command, let chars = event.charactersIgnoringModifiers?.lowercased() {
                    if (chars == "f" || event.keyCode == 3) && self.isClipboardShown {
                        self.clipboardPreview.openSearch()
                        return nil
                    }
                    if (chars == "c" || event.keyCode == 8) && self.isSelectionTranslateShown {
                        self.selectionTranslateState.copyWithDiaFlash { [weak self] in
                            self?.closeSelectionTranslatePanel()
                        }
                        return nil
                    }
                    switch chars {
                    case "v":
                        if NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil) { return nil }
                    case "c":
                        if NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil) { return nil }
                    case "x":
                        if NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: nil) { return nil }
                    case "a":
                        if NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil) { return nil }
                    case "z":
                        if NSApp.sendAction(Selector(("undo:")), to: nil, from: nil) { return nil }
                    default:
                        break
                    }
                } else if mods == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "z" {
                    if NSApp.sendAction(Selector(("redo:")), to: nil, from: nil) { return nil }
                }
                return event
            }
        }
    }

    private func cleanupMonitorsIfIdle() {
        if !isMainShown && !isClipboardShown && !isQuickShown && !isSelectionTranslateShown {
            removeMonitors()
        }
    }

    private func removeMonitors() {
        if let m = globalClickMonitor { NSEvent.removeMonitor(m); globalClickMonitor = nil }
        if let m = localKeyMonitor { NSEvent.removeMonitor(m); localKeyMonitor = nil }
    }
}

#if compiler(>=6.4)
@available(macOS 27.0, *)
extension AppCoordinator: NSStatusItemExpandedInterfaceDelegate {
    public nonisolated func statusItem(_ item: NSStatusItem, didBegin session: NSStatusItemExpandedInterfaceSession) {
        MainActor.assumeIsolated {
            guard !KeyboardLockService.shared.isLocked, !isMainShown else { return }
            showMainPanel()
        }
    }

    public nonisolated func statusItemDidEndExpandedInterfaceSession(_ item: NSStatusItem, animated: Bool) {
        MainActor.assumeIsolated {
            closeMainPanel()
        }
    }
}
#endif
