import AppKit
import SwiftUI
import XCTest
@testable import KernoCore

final class LocalizationTests: XCTestCase {
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let resources = root.appendingPathComponent("Resources/Localization")
    private static let translated = AppStrings.languages.filter { $0 != "en" && $0 != "ru" }

    override func tearDown() {
        AppStrings.refresh(preferences: ["restore"])
        AppStrings.refresh()
        super.tearDown()
    }

    private func use(_ language: String) {
        AppStrings.refresh(preferences: [language], resources: Self.resources)
        XCTAssertEqual(AppStrings.language, language)
    }

    private func table(_ language: String, _ file: String = "Localizable") throws -> [String: String] {
        let url = Self.resources.appendingPathComponent("\(language).lproj/\(file).strings")
        return try XCTUnwrap(NSDictionary(contentsOf: url, error: ()) as? [String: String], language)
    }

    // MARK: - Language choice

    func testLanguageFollowsSystemOrder() {
        let cases: [([String], String)] = [
            (["ru-MD", "en-GB"], "ru"), (["en-GB", "ru-MD"], "en"), (["de-AT"], "de"), (["es-419"], "es"),
            (["fr-CA"], "fr"), (["hi-IN"], "hi"), (["ja-JP"], "ja"), (["ko-KR"], "ko"), (["pt-BR"], "pt-BR"),
            (["pt-PT"], "pt-BR"), (["zh-Hans-CN"], "zh-Hans"), (["it-IT", "de-CH"], "de"), (["uk-UA", "ru-UA"], "ru"),
            (["it-IT"], "en"), ([], "en")
        ]
        for (system, expected) in cases {
            XCTAssertEqual(AppStrings.bestLanguage(for: system), expected, "\(system)")
        }
    }

    func testLanguageChangesWhileRunning() {
        use("de")
        XCTAssertEqual(AppStrings.t("Диск", "Disk"), "Speicher")
        XCTAssertFalse(AppStrings.refresh(preferences: ["de"], resources: Self.resources), "Nothing changed")
        XCTAssertTrue(AppStrings.refresh(preferences: ["ja"], resources: Self.resources))
        XCTAssertEqual(AppStrings.t("Диск", "Disk"), "ディスク")
        XCTAssertTrue(AppStrings.refresh(preferences: ["ru-MD"], resources: Self.resources))
        XCTAssertEqual(AppStrings.t("Диск", "Disk"), "Диск")
        XCTAssertTrue(AppStrings.refresh(preferences: ["it"], resources: Self.resources))
        XCTAssertEqual(AppStrings.t("Диск", "Disk"), "Disk")
    }

    // MARK: - Completeness

    /// Reads a Swift string literal that starts at `index` and returns its translation key.
    private func literal(_ text: [Character], _ index: inout Int) -> String {
        var key = "", count = 0
        index += 1
        while text[index] != "\"" {
            guard text[index] == "\\" else { key.append(text[index]); index += 1; continue }
            index += 1
            if text[index] == "(" {
                var depth = 1
                index += 1
                while depth > 0 {
                    if text[index] == "\"" { _ = literal(text, &index); continue }
                    if text[index] == "(" { depth += 1 } else if text[index] == ")" { depth -= 1 }
                    index += 1
                }
                count += 1
                key += "{\(count)}"
            } else {
                key.append(text[index] == "n" ? "\n" : text[index])
                index += 1
            }
        }
        index += 1
        return key
    }

    private func keysInCode() throws -> Set<String> {
        var keys = Set(([.auto] + TranslationLanguage.common + TranslationLanguage.additional).map(\.nameEN))
        let folder = Self.root.appendingPathComponent("Sources")
        let call = try NSRegularExpression(pattern: #"(?<!\w)t\(\s*(?=")|(?<!\w)(?:one|many): (?=")"#)
        for case let url as URL in try XCTUnwrap(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil))
        where url.pathExtension == "swift" {
            let source = try String(contentsOf: url, encoding: .utf8)
            for match in call.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
                let found = try XCTUnwrap(Range(match.range, in: source))
                let text = Array(source[found.upperBound...].prefix(4000))
                var index = 0
                var key = literal(text, &index)
                if source[found].hasPrefix("t") {
                    while text[index] == "," || text[index].isWhitespace { index += 1 }
                    guard text[index] == "\"" else { continue }
                    key = literal(text, &index)
                }
                keys.insert(key)
            }
        }
        return keys
    }

    private func placeholders(_ text: String) -> [String] {
        (1...9).flatMap { number in Array(repeating: "\(number)", count: text.components(separatedBy: "{\(number)}").count - 1) }
    }

    func testEveryTextIsTranslatedIntoEveryLanguage() throws {
        let keys = try keysInCode()
        XCTAssertGreaterThan(keys.count, 200)
        for language in Self.translated {
            let table = try table(language)
            XCTAssertEqual(keys.subtracting(table.keys).sorted(), [], "Not translated into \(language)")
            XCTAssertEqual(Set(table.keys).subtracting(keys).sorted(), [], "No longer used, \(language)")
            for (key, value) in table {
                XCTAssertFalse(value.trimmingCharacters(in: .whitespaces).isEmpty, "\(language): \(key)")
                XCTAssertEqual(placeholders(key), placeholders(value), "\(language): \(key)")
            }
        }
    }

    func testBuiltInDeviceNamesAreShortenedInEveryLanguage() {
        let names = ["MacBook Air Speakers", "Микрофон MacBook Air", "MacBook Air-Lautsprecher", "Altavoces del MacBook Air",
                     "Haut-parleurs MacBook Air", "MacBook Air स्पीकर", "MacBook Airのマイク", "MacBook Air 스피커",
                     "Alto-falantes (MacBook Air)", "MacBook Air扬声器"]
        for name in names {
            let device = AudioDeviceItem(id: 1, uid: "test", name: name, transportType: 0, isOutput: true, isInput: false)
            XCTAssertEqual(device.shortLabel, "MacBook Air", name)
        }
    }

    func testCleaningScreenTextsFitInEveryLanguage() throws {
        for language in AppStrings.languages {
            AppStrings.refresh(preferences: [language], resources: Self.resources)
            let width = PureBlackCleaningOverlayView.unlockButtonWidth
            XCTAssertLessThanOrEqual(width, 260, language)
            if language == "ru" || language == "en" { XCTAssertEqual(width, 176, language) }
            let text = AppStrings.t("Базовая блокировка · разрешить полную в «Универсальном доступе»",
                                    "Basic lock · allow full block in Accessibility")
            let font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
            // Only this strip of the black screen reacts to the pointer while it is locked.
            XCTAssertLessThan((text as NSString).size(withAttributes: [.font: font]).width, 480, language)
        }
    }

    func testPermissionTextsAndBundleLanguages() throws {
        let data = try Data(contentsOf: Self.root.appendingPathComponent("Info.plist"))
        let info = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(info["CFBundleLocalizations"] as? [String], AppStrings.languages)
        XCTAssertEqual(info["CFBundleDevelopmentRegion"] as? String, "en")
        let usage = info.filter { $0.key.hasSuffix("UsageDescription") }
        XCTAssertEqual(usage.count, 5)
        for language in AppStrings.languages {
            let texts = try table(language, "InfoPlist")
            XCTAssertEqual(Set(texts.keys), Set(usage.keys), language)
            if language == "en" { XCTAssertEqual(texts, usage as? [String: String]) }
        }
    }

    // MARK: - Values inside texts

    func testNamesWithBracesStayAsTheyAre() {
        XCTAssertEqual(Phrase.fill("{2}: {1}", ["a{2}", "b"]), "b: a{2}")
        XCTAssertEqual(Phrase.fill("{1} {x} {9", ["ok"]), "ok {x} {9")
        let name = "50% {1} %@"
        use("de")
        XCTAssertEqual(AppStrings.t("", "Restore \(name)"), "50% {1} %@ wiederherstellen")
    }

    func testCountedNouns() {
        let expected: [String: [String]] = [
            "ru": ["0 объектов", "1 объект", "3 объекта", "11 объектов", "21 объект"],
            "en": ["0 items", "1 item", "3 items", "11 items", "21 items"],
            "fr": ["0 élément", "1 élément", "3 éléments", "11 éléments", "21 éléments"],
            "pt-BR": ["0 item", "1 item", "3 itens", "11 itens", "21 itens"],
            "de": ["0 Objekte", "1 Objekt", "3 Objekte", "11 Objekte", "21 Objekte"]
        ]
        for (language, texts) in expected {
            use(language)
            XCTAssertEqual([0, 1, 3, 11, 21].map(AppStrings.items), texts)
        }
    }

    func testSizesFollowTheInterfaceLanguage() {
        use("ru")
        XCTAssertTrue(AppStrings.formatBytes(2_500_000).hasSuffix("МБ"), AppStrings.formatBytes(2_500_000))
        XCTAssertTrue(AppStrings.formatRate(3 * 1024 * 1024).hasSuffix(" МБ/с"))
        use("fr")
        XCTAssertTrue(AppStrings.formatBytes(2_500_000).hasSuffix("Mo"), AppStrings.formatBytes(2_500_000))
        XCTAssertTrue(AppStrings.formatRate(3 * 1024 * 1024).hasSuffix(" Mo/s"))
        use("en")
        XCTAssertTrue(AppStrings.formatBytes(2_500_000).hasSuffix("MB"), AppStrings.formatBytes(2_500_000))
        XCTAssertEqual(AppStrings.formatUptime(90_000), "1d 1h")
    }

    // MARK: - Pictures of every screen for a look by eye

    @MainActor
    func testEveryScreenInEveryLanguageIfRequested() async throws {
        guard let path = ProcessInfo.processInfo.environment["KERNO_LANGUAGE_SNAPSHOTS"] else { return }
        let folder = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        AudioEngine.shared.start()
        AudioEngine.shared.setPanelVisible(true)
        TelemetryEngine.shared.sampleNow(includeProcesses: true)
        try await Task.sleep(for: .milliseconds(600))
        TelemetryEngine.shared.sampleNow(includeProcesses: true)
        let only = ProcessInfo.processInfo.environment["KERNO_LANGUAGES"]?.split(separator: ",").map(String.init)

        func save(_ view: some View, _ size: NSSize, _ name: String, wait: Int = 60) async throws {
            let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height)
                .background(Color(nsColor: NSColor(white: 0.15, alpha: 1))).environment(\.colorScheme, .dark))
            host.appearance = NSAppearance(named: .darkAqua)
            host.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(wait))
            host.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name + ".png"))
            window.contentView = nil
            window.close()
        }

        let actions = MainPanelActions(activateApp: { _ in }, toggleLaunchAtLogin: { true }, readLaunchAtLogin: { true }, quitApp: {})
        let main = NSSize(width: JouleStyle.panelWidth, height: JouleStyle.panelHeight)
        let cleaner = SystemCleanerService.shared
        func ago(_ minutes: Double) -> Date { Date().addingTimeInterval(-minutes * 60) }
        let image = "/System/Library/Desktop Pictures/.thumbnails/Big Sur Coastline.heic"
        let entries = [
            ClipboardEntry(kind: .files, filePaths: [image], sourceBundleID: "com.apple.finder", copiedAt: ago(3)),
            ClipboardEntry(kind: .text, text: "Pinned text", sourceBundleID: "com.apple.Notes", copiedAt: ago(9), isPinned: true),
            ClipboardEntry(kind: .text, text: "swift build", sourceBundleID: "com.apple.Terminal", copiedAt: ago(0.2)),
            ClipboardEntry(kind: .text, text: "https://apple.com/mac", sourceBundleID: "com.apple.Safari", copiedAt: ago(150)),
            ClipboardEntry(kind: .files, filePaths: [image, "/Applications"], sourceBundleID: "com.apple.finder", copiedAt: ago(1500)),
            ClipboardEntry(kind: .files, filePaths: ["/tmp/kerno-absent.pdf"], sourceBundleID: "com.apple.Preview", copiedAt: ago(4400))
        ]

        for language in only ?? AppStrings.languages {
            use(language)
            for tab in MainPanelTab.allCases {
                try await save(MainPanelView(navigation: MainPanelNavigationState(initialTab: tab), actions: actions), main, "\(language)-\(tab.rawValue)")
            }
            try await save(ClipboardPanelView(entriesOverride: entries, onDismiss: {}, onTranslateText: { _ in }),
                           ClipboardPanelView.panelSize, "\(language)-clipboard", wait: 400)

            cleaner.panelDidClose()
            cleaner.scan()
            for _ in 0..<300 where cleaner.phase == .scanning { try await Task.sleep(for: .milliseconds(100)) }
            try await save(DiskTabView(initialShowCleaner: true).padding(JouleStyle.outerPadding), main, "\(language)-cleaner")
            func tool(_ mode: QuickToolMode) -> QuickPanelView {
                QuickPanelView(nav: QuickPanelNavigationState(activeTool: mode), onDismiss: {}, onStartKeyboardCleaning: {},
                               onOpenClipboard: {}, onOpenTranslator: {})
            }
            try await save(tool(.cleaner), QuickPanelView.toolSize, "\(language)-quickcleaner")
            try await save(tool(.uninstaller), QuickPanelView.toolSize, "\(language)-uninstaller", wait: 700)
            try await save(PureBlackCleaningOverlayView(service: KeyboardLockService.shared, buttonWidth: PureBlackCleaningOverlayView.unlockButtonWidth, buttonHeight: 40,
                                                        bottomOffset: 30, onUnlock: {}, onRequestFullAccess: {}),
                           NSSize(width: 400, height: 140), "\(language)-overlay")
            let notice = SelectionTranslateState()
            let message = AppStrings.t("Разрешите Kerno в «Универсальном доступе» (нажмите)", "Allow Kerno in Accessibility (click to open)")
            notice.showNotice(message, isPermission: true)
            let pill = SelectionTranslatePopupView.measurePillSize(for: message)
            try await save(SelectionTranslatePopupView(state: notice, size: pill), pill, "\(language)-notice")
        }
        cleaner.panelDidClose()
        AudioEngine.shared.setPanelVisible(false)
    }
}
