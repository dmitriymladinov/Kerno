import AppKit
import Foundation
import SwiftUI

// MARK: - Selection Capture (Accessibility API + Modifier-Safe Synthetic ⌘C Fallback)

@MainActor
public enum SelectionCapture {
    public enum Outcome {
        case captured(text: String, anchorRect: CGRect?)
        case permissionRequired
        case emptySelection
    }

    private static var isCapturing = false

    /// Captures currently highlighted text in the frontmost app and its screen bounding rect if exposed.
    public static func capture(completion: @escaping @MainActor (Outcome) -> Void) {
        // A second capture would save the first one's temporary copy as the user's clipboard.
        guard !isCapturing else { return }
        isCapturing = true
        run { outcome in
            isCapturing = false
            completion(outcome)
        }
    }

    private static func run(completion: @escaping @MainActor (Outcome) -> Void) {
        if !AXIsProcessTrusted() {
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            AXIsProcessTrustedWithOptions(options)
            completion(.permissionRequired)
            return
        }

        // Strategy 1: Instant Accessibility read (system-wide + direct frontmost app query)
        if let direct = readViaAccessibility(), !direct.text.isEmpty {
            completion(.captured(text: direct.text, anchorRect: direct.anchorRect))
            return
        }

        // Strategy 2: Wait for physical Control/Option/T release so synthetic ⌘C never becomes ⌃⌘C
        waitForControlRelease(maxWaitMs: 220) {
            Self.captureViaSyntheticCopy(completion: completion)
        }
    }

    private static func waitForControlRelease(maxWaitMs: Int, elapsedMs: Int = 0, then action: @escaping @MainActor () -> Void) {
        let flags = CGEventSource.flagsState(.combinedSessionState)
        let holdingInterferingMod = flags.contains(.maskControl) || flags.contains(.maskAlternate) || flags.contains(.maskShift)
        if !holdingInterferingMod || elapsedMs >= maxWaitMs {
            action()
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.015) {
            waitForControlRelease(maxWaitMs: maxWaitMs, elapsedMs: elapsedMs + 15, then: action)
        }
    }

    private struct PasteboardSnapshot {
        let items: [[(NSPasteboard.PasteboardType, Data)]]

        static func capture(from pb: NSPasteboard) -> PasteboardSnapshot {
            let rawItems = pb.pasteboardItems ?? []
            var saved: [[(NSPasteboard.PasteboardType, Data)]] = []
            saved.reserveCapacity(rawItems.count)
            for item in rawItems {
                var pairs: [(NSPasteboard.PasteboardType, Data)] = []
                for type in item.types {
                    if let data = item.data(forType: type) {
                        pairs.append((type, data))
                    }
                }
                if !pairs.isEmpty {
                    saved.append(pairs)
                }
            }
            return PasteboardSnapshot(items: saved)
        }

        func restore(to pb: NSPasteboard) {
            pb.clearContents()
            guard !items.isEmpty else { return }
            var restored: [NSPasteboardItem] = []
            restored.reserveCapacity(items.count)
            for pairs in items {
                let item = NSPasteboardItem()
                for (type, data) in pairs {
                    item.setData(data, forType: type)
                }
                restored.append(item)
            }
            pb.writeObjects(restored)
        }
    }

    private static func captureViaSyntheticCopy(completion: @escaping @MainActor (Outcome) -> Void) {
        guard let src = CGEventSource(stateID: .privateState) else {
            completion(.emptySelection)
            return
        }
        let pb = NSPasteboard.general
        ClipboardVault.shared.pauseMonitoring(for: 1.5)
        let savedSnapshot = PasteboardSnapshot.capture(from: pb)
        let beforeCount = pb.changeCount
        let keyC: CGKeyCode = 8
        let down = CGEvent(keyboardEventSource: src, virtualKey: keyC, keyDown: true)
        let up = CGEvent(keyboardEventSource: src, virtualKey: keyC, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)

        pollPasteboard(beforeCount: beforeCount, savedSnapshot: savedSnapshot, attempt: 0, maxAttempts: 13, completion: completion)
    }

    private static func pollPasteboard(
        beforeCount: Int,
        savedSnapshot: PasteboardSnapshot,
        attempt: Int,
        maxAttempts: Int,
        completion: @escaping @MainActor (Outcome) -> Void
    ) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.020) {
            let pb = NSPasteboard.general
            if pb.changeCount != beforeCount {
                let copied = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines)
                savedSnapshot.restore(to: pb)
                ClipboardVault.shared.resumeMonitoring()
                if let copied, !copied.isEmpty {
                    completion(.captured(text: copied, anchorRect: nil))
                } else {
                    completion(.emptySelection)
                }
                return
            }
            if attempt + 1 < maxAttempts {
                pollPasteboard(beforeCount: beforeCount, savedSnapshot: savedSnapshot, attempt: attempt + 1, maxAttempts: maxAttempts, completion: completion)
            } else {
                ClipboardVault.shared.resumeMonitoring()
                completion(.emptySelection)
            }
        }
    }

    private static func readViaAccessibility() -> (text: String, anchorRect: CGRect?)? {
        // 1a. Try focused element directly on the frontmost app WITHOUT mutating AXManualAccessibility
        // (enabling AXManualAccessibility permanently forces Chromium/Electron browsers like Dia & OpenBot
        // to maintain an expensive full DOM accessibility tree in renderer processes).
        if let frontApp = NSWorkspace.shared.frontmostApplication {
            let appElem = AXUIElementCreateApplication(frontApp.processIdentifier)
            var focusedRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(appElem, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
               let focusedObj = focusedRef,
               CFGetTypeID(focusedObj) == AXUIElementGetTypeID(),
               let found = extractSelection(from: focusedObj as! AXUIElement) {
                return found
            }
        }

        // 1b. Fallback to system-wide focused UI element
        let systemWide = AXUIElementCreateSystemWide()
        var focusedRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
           let focusedObj = focusedRef,
           CFGetTypeID(focusedObj) == AXUIElementGetTypeID(),
           let found = extractSelection(from: focusedObj as! AXUIElement) {
            return found
        }
        return nil
    }

    private static func extractSelection(from focused: AXUIElement) -> (text: String, anchorRect: CGRect?)? {
        var textRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(focused, kAXSelectedTextAttribute as CFString, &textRef) == .success,
              let selected = (textRef as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !selected.isEmpty else {
            return nil
        }

        var anchorRect: CGRect? = nil
        var rangeRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(focused, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
           let rangeVal = rangeRef {
            var boundsRef: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(
                focused,
                kAXBoundsForRangeParameterizedAttribute as CFString,
                rangeVal,
                &boundsRef
            ) == .success,
               let axVal = boundsRef,
               CFGetTypeID(axVal) == AXValueGetTypeID() {
                var cgRect = CGRect.zero
                if AXValueGetValue(axVal as! AXValue, .cgRect, &cgRect), cgRect.width > 0 || cgRect.height > 0 {
                    let primaryHeight = NSScreen.screens.first?.frame.height ?? 900
                    let cocoaY = primaryHeight - cgRect.origin.y - cgRect.height
                    anchorRect = CGRect(x: cgRect.origin.x, y: cocoaY, width: cgRect.width, height: cgRect.height)
                }
            }
        }

        return (selected, anchorRect)
    }

    public static func popupFrame(anchorRect: CGRect?, cursor: CGPoint, visibleScreen: CGRect, size: CGSize) -> CGRect {
        let targetX: CGFloat
        let preferredBottomY: CGFloat
        if let anchor = anchorRect {
            targetX = anchor.midX - size.width / 2.0
            let aboveY = anchor.maxY + 12.0
            if aboveY + size.height <= visibleScreen.maxY - 8.0 {
                preferredBottomY = aboveY
            } else {
                preferredBottomY = anchor.minY - size.height - 12.0
            }
        } else {
            targetX = cursor.x - size.width / 2.0
            let aboveY = cursor.y + 18.0
            if aboveY + size.height <= visibleScreen.maxY - 8.0 {
                preferredBottomY = aboveY
            } else {
                preferredBottomY = cursor.y - size.height - 18.0
            }
        }
        let clampedX = max(visibleScreen.minX + 12.0, min(round(targetX), visibleScreen.maxX - size.width - 12.0))
        let clampedY = max(visibleScreen.minY + 12.0, min(round(preferredBottomY), visibleScreen.maxY - size.height - 12.0))
        return CGRect(x: clampedX, y: clampedY, width: size.width, height: size.height)
    }
}

// MARK: - Observable State for Minimalist Liquid Glass Translation Pill

@MainActor
public final class SelectionTranslateState: ObservableObject {
    @Published public var sourceText: String = ""
    @Published public var translatedText: String = ""
    @Published public var sourceCode: String = "en"
    @Published public var targetLanguage: TranslationLanguage = .russian
    @Published public var isTranslating: Bool = false
    @Published public var errorMessage: String?
    @Published public var permissionNotice: Bool = false
    @Published public var copyFlashActive: Bool = false
    @Published public var shimmerProgress: CGFloat = -1.2

    public var onContentResized: ((NSSize) -> Void)?
    private var token = 0
    private var ticket: TranslationTicket?

    public init() {}

    /// Forgets the current request, so a closed popup does not keep the model busy.
    private func abandonRequest() {
        token += 1
        ticket?.cancel()
        ticket = nil
    }

    public func cancel() {
        abandonRequest()
        isTranslating = false
        copyFlashActive = false
    }

    public func showNotice(_ message: String, isPermission: Bool = false) {
        abandonRequest()
        sourceText = ""
        translatedText = ""
        isTranslating = false
        permissionNotice = isPermission
        errorMessage = message
        copyFlashActive = false
        shimmerProgress = -1.2
        let fitted = SelectionTranslatePopupView.measurePillSize(for: message)
        onContentResized?(fitted)
    }

    public func start(text: String) {
        sourceText = text
        translatedText = ""
        errorMessage = nil
        permissionNotice = false
        copyFlashActive = false
        shimmerProgress = -1.2

        let detected = TranslatorLogic.detectLanguageCode(for: text) ?? "en"
        sourceCode = detected
        let defaultTarget = TranslatorEngine.shared.selectionTargetLanguage
        if detected == defaultTarget.code {
            targetLanguage = defaultTarget.alternative()
        } else {
            targetLanguage = defaultTarget
        }
        runTranslation()
    }

    /// Hidden shortcut (`Tab`): goes through the languages in use, not through all of them.
    public func cycleTargetLanguage() {
        guard !sourceText.isEmpty else { return }
        let engine = TranslatorEngine.shared
        let inUse = Set([.home, .english, targetLanguage, engine.targetLanguage, engine.selectionTargetLanguage].map(\.code)
            + engine.recentHistory.map(\.targetCode))
        let targets = TranslationLanguage.targets.filter { inUse.contains($0.code) }
        guard let idx = targets.firstIndex(of: targetLanguage) else { return }
        targetLanguage = targets[(idx + 1) % targets.count]
        runTranslation()
    }

    /// Copies translation and fires a Dia-style luminous glow & sheen sweep across the pill.
    public func copyWithDiaFlash(completion: @escaping @MainActor () -> Void) {
        guard !copyFlashActive else { return }
        let trimmed = translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(trimmed, forType: .string)

        let flashToken = token
        copyFlashActive = true
        shimmerProgress = -1.2
        withAnimation(.easeInOut(duration: 0.48)) {
            shimmerProgress = 1.4
        }

        Task {
            try? await Task.sleep(for: .milliseconds(580))
            guard self.token == flashToken else { return }
            self.copyFlashActive = false
            completion()
        }
    }

    private func runTranslation() {
        abandonRequest()
        let myToken = token
        isTranslating = true
        errorMessage = nil
        ticket = TranslatorEngine.shared.translateAdHoc(text: sourceText, preferredTarget: targetLanguage) { [weak self] result in
            guard let self, self.token == myToken else { return }
            self.isTranslating = false
            switch result {
            case .success(let payload):
                self.translatedText = payload.translated
                self.sourceCode = payload.sourceCode
                if let resolvedTarget = TranslationLanguage.find(code: payload.targetCode), resolvedTarget != .auto {
                    self.targetLanguage = resolvedTarget
                }
                let fitted = SelectionTranslatePopupView.measurePillSize(for: payload.translated)
                self.onContentResized?(fitted)
            case .failure(let err):
                self.errorMessage = err.localizedDescription
                let fitted = SelectionTranslatePopupView.measurePillSize(for: err.localizedDescription)
                self.onContentResized?(fitted)
            }
        }
    }
}

// MARK: - Pure Button-Free Liquid Glass Translation Pill (Matches System Pill + Dia ⌘C Glow)

public struct SelectionTranslatePopupView: View {
    public static let initialSize = NSSize(width: 220, height: 52)
    public static let maxPopupWidth: CGFloat = 520.0
    public static let maxPopupHeight: CGFloat = 420.0

    public static func measurePillSize(for text: String) -> NSSize {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return initialSize }

        let font = NSFont.systemFont(ofSize: 14.0, weight: .medium)
        let padX: CGFloat = 44.0
        let padY: CGFloat = 28.0
        let maxTextWidth = maxPopupWidth - padX
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        let rect = (trimmed as NSString).boundingRect(
            with: NSSize(width: maxTextWidth, height: 4000),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attrs
        )
        let width = min(maxPopupWidth, max(160.0, ceil(rect.width) + padX))
        let naturalHeight = ceil(rect.height) + padY
        let height = min(maxPopupHeight, max(52.0, naturalHeight))
        return NSSize(width: width, height: height)
    }

    public static func needsScrolling(for text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let font = NSFont.systemFont(ofSize: 14.0, weight: .medium)
        let rect = (trimmed as NSString).boundingRect(
            with: NSSize(width: maxPopupWidth - 44.0, height: 4000),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        )
        return (ceil(rect.height) + 28.0) > maxPopupHeight
    }

    public static func cornerRadius(for size: NSSize) -> CGFloat {
        if size.height <= 68 {
            return size.height / 2.0
        }
        return min(size.height / 2.0, 22.0)
    }

    @ObservedObject public var state: SelectionTranslateState
    public let size: NSSize

    public init(state: SelectionTranslateState, size: NSSize = SelectionTranslatePopupView.initialSize) {
        self.state = state
        self.size = size
    }

    public var body: some View {
        let radius = Self.cornerRadius(for: size)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let isMultiLine = size.height > 64.0
        let scrollable = !state.isTranslating && state.errorMessage == nil && Self.needsScrolling(for: state.translatedText)

        ZStack {
            Group {
                if state.isTranslating {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(AppStrings.t("Перевожу…", "Translating…"))
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 12)
                } else if let err = state.errorMessage {
                    Text(err)
                        .font(.system(size: 13.0, weight: .medium))
                        .foregroundStyle(state.permissionNotice ? Color(nsColor: .controlAccentColor) : .secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 22)
                        .padding(.vertical, 12)
                        .onTapGesture {
                            if state.permissionNotice,
                               let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                } else if scrollable {
                    NativeScrollView(topFade: 14, bottomFade: 18) {
                        Text(state.translatedText)
                            .font(.system(size: 14.0, weight: .medium))
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .readingDirection(of: state.targetLanguage.code)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 14)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Text(state.translatedText)
                        .font(.system(size: 14.0, weight: .medium))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(isMultiLine ? .leading : .center)
                        .frame(maxWidth: .infinity, alignment: isMultiLine ? .leading : .center)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .readingDirection(of: state.targetLanguage.code)
                        .padding(.horizontal, 22)
                        .padding(.vertical, 13)
                }
            }

            // Dia-style luminous copy flash & sweeping light sheen on ⌘C
            if state.copyFlashActive {
                shape
                    .fill(Color(nsColor: .controlAccentColor).opacity(0.22))
                    .overlay {
                        GeometryReader { geo in
                            LinearGradient(
                                stops: [
                                    .init(color: .clear, location: 0.0),
                                    .init(color: Color.white.opacity(0.65), location: 0.5),
                                    .init(color: .clear, location: 1.0)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                            .frame(width: geo.size.width * 0.55)
                            .offset(x: geo.size.width * state.shimmerProgress)
                        }
                        .clipShape(shape)
                    }
                    .overlay(
                        shape
                            .strokeBorder(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(0.95),
                                        Color(nsColor: .controlAccentColor).opacity(0.95)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 2.0
                            )
                            .shadow(color: Color(nsColor: .controlAccentColor).opacity(0.85), radius: 10)
                    )
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .frame(width: size.width, height: size.height)
        .animation(.easeOut(duration: 0.16), value: state.copyFlashActive)
    }
}
