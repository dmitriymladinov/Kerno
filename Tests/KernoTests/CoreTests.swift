import AppKit
import SwiftUI
import XCTest
@testable import KernoCore

final class CoreTests: XCTestCase {
    // 1. Verify macos skill requirement: full 22pt height & ZERO pixels with alpha == 0 (both template & live appearance)
    func testMenuBarIconHasFullHeightAndNoTransparentPixels() throws {
        let variants: [NSImage] = [
            StatusIconRenderer.makeTemplateIcon(cleaningActive: false, appearance: nil),
            StatusIconRenderer.makeTemplateIcon(cleaningActive: false, appearance: NSAppearance(named: .darkAqua)),
            StatusIconRenderer.makeTemplateIcon(cleaningActive: true, appearance: NSAppearance(named: .aqua))
        ]
        for icon in variants {
            XCTAssertEqual(icon.size.height, 22.0)
            XCTAssertEqual(icon.size.width, StatusIconRenderer.iconWidth)
            let bitmaps = icon.representations.compactMap { $0 as? NSBitmapImageRep }
            XCTAssertEqual(bitmaps.count, 2)

            for rep in bitmaps {
                var zeroAlphaCount = 0
                for y in 0..<rep.pixelsHigh {
                    for x in 0..<rep.pixelsWide {
                        if let color = rep.colorAt(x: x, y: y), color.alphaComponent == 0 {
                            zeroAlphaCount += 1
                        }
                    }
                }
                XCTAssertEqual(zeroAlphaCount, 0)
            }
        }
    }

    // 2. Verify all tabs share exact fixed size
    @MainActor
    func testAllMainPanelTabsHaveIdenticalFixedSize() {
        XCTAssertEqual(MainPanelTab.allCases, [.mixer, .system, .disk, .translator, .settings])
        let actions = MainPanelActions(
            activateApp: { _ in },
            toggleLaunchAtLogin: { false },
            readLaunchAtLogin: { false },
            quitApp: {}
        )
        for tab in MainPanelTab.allCases {
            let nav = MainPanelNavigationState(initialTab: tab, tabOrder: MainPanelTab.allCases)
            let host = NSHostingView(rootView: MainPanelView(navigation: nav, actions: actions))
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.fittingSize.width, JouleStyle.panelWidth, accuracy: 0.5, "Tab \(tab) width mismatch")
            XCTAssertEqual(host.fittingSize.height, JouleStyle.panelHeight, accuracy: 0.5, "Tab \(tab) height mismatch")
        }

        // Verify tab order normalization, reordering, and default opening on the first tab
        XCTAssertEqual(
            MainPanelNavigationState.normalizedOrder(["translator", "translator", "unknown", "disk"]),
            [.translator, .disk, .mixer, .system, .settings]
        )
        let savedBefore = UserDefaults.standard.stringArray(forKey: MainPanelNavigationState.tabOrderDefaultsKey)
        defer {
            if let savedBefore {
                UserDefaults.standard.set(savedBefore, forKey: MainPanelNavigationState.tabOrderDefaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: MainPanelNavigationState.tabOrderDefaultsKey)
            }
        }
        let customNav = MainPanelNavigationState(tabOrder: [.translator, .mixer, .system, .disk])
        XCTAssertEqual(customNav.firstTab, .translator)
        XCTAssertEqual(customNav.selectedTab, .translator)
        customNav.moveTab(from: 2, to: 0)
        XCTAssertEqual(customNav.tabOrder, [.system, .translator, .mixer, .disk, .settings])
        XCTAssertEqual(customNav.firstTab, .system)
        let reloadedNav = MainPanelNavigationState()
        XCTAssertEqual(reloadedNav.tabOrder, [.system, .translator, .mixer, .disk, .settings])
        XCTAssertEqual(reloadedNav.selectedTab, .system)
    }

    // 3. Verify PanelPlacement clamps cleanly within visible screen bounds
    @MainActor
    func testPanelPlacementClampsToScreen() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 875)
        let size = CGSize(width: 336, height: 472)
        let farRightButton = CGRect(x: 1410, y: 875, width: 24, height: 22)
        let frame = PanelPlacement.anchoredFrame(anchorRect: farRightButton, visibleScreen: screen, size: size)
        XCTAssertLessThanOrEqual(frame.maxX, screen.maxX - 8)
        XCTAssertGreaterThanOrEqual(frame.minX, screen.minX + 8)
        XCTAssertEqual(frame.size, size)

        // Verify selection popup anchors cleanly above text and clamps on screen
        let popSize = SelectionTranslatePopupView.initialSize
        let selRect = CGRect(x: 1300, y: 400, width: 120, height: 20)
        let pop = SelectionCapture.popupFrame(anchorRect: selRect, cursor: .zero, visibleScreen: screen, size: popSize)
        XCTAssertLessThanOrEqual(pop.maxX, screen.maxX - 12)
        XCTAssertGreaterThanOrEqual(pop.minY, selRect.maxY)
    }

    // 4. Verify AudioGainMath curve and soft-clipping limiter
    func testAudioGainAndSoftLimiter() {
        XCTAssertEqual(AudioGainMath.linearGain(for: 0.0), 0.0, accuracy: 0.0001)
        XCTAssertEqual(AudioGainMath.linearGain(for: 1.0), 1.0, accuracy: 0.0001)
        XCTAssertGreaterThan(AudioGainMath.linearGain(for: 2.0), 2.5)
        XCTAssertEqual(AudioGainMath.displayPercent(for: 0.8805), 88)
        XCTAssertEqual(AudioGainMath.displayPercent(for: 2.0), 200)

        for x in stride(from: Float(-10.0), through: Float(10.0), by: 0.25) {
            let y = AudioGainMath.softLimit(x)
            XCTAssertGreaterThanOrEqual(y, -1.0)
            XCTAssertLessThanOrEqual(y, 1.0)
        }
    }

    // 5. Verify Offline Translator language set, detection, and worker JSON parser
    @MainActor
    func testOfflineTranslatorLanguagesAndLogic() {
        XCTAssertEqual(Set(TranslationLanguage.common.map(\.code)), Set(AppStrings.languages + ["ro"]))
        #if arch(arm64)
        XCTAssertEqual(TranslationLanguage.all, TranslationLanguage.common + TranslationLanguage.additional)
        // The model understands these two but writes nonsense in them.
        XCTAssertEqual(Set(TranslationLanguage.all).subtracting(TranslationLanguage.targets).map(\.code).sorted(), ["pa", "zu"])
        #else
        XCTAssertEqual(TranslationLanguage.targets, TranslationLanguage.common, "Intel has models for these only")
        #endif
        XCTAssertEqual(TranslationLanguage.additional.count, 40)
        XCTAssertEqual(Set((TranslationLanguage.common + TranslationLanguage.additional).map(\.code)).count, 51)
        XCTAssertEqual(TranslationLanguage.sources.map(\.code), ["auto"] + TranslationLanguage.all.map(\.code))

        XCTAssertEqual(TranslatorLogic.detectLanguageCode(for: "Привет, как дела?"), "ru")
        XCTAssertEqual(TranslatorLogic.detectLanguageCode(for: "Bună ziua, mulțumesc!"), "ro")
        XCTAssertEqual(TranslatorLogic.detectLanguageCode(for: "salut"), "ro")
        XCTAssertEqual(TranslatorLogic.detectLanguageCode(for: "multumesc frumos"), "ro")
        XCTAssertEqual(TranslatorLogic.detectLanguageCode(for: "Good evening, how are you?"), "en")

        let ruFlip = TranslatorLogic.resolveDirection(text: "Привет мир", selectedSource: .auto, selectedTarget: .russian, home: .russian)
        XCTAssertEqual(ruFlip.sourceCode, "ru")
        XCTAssertEqual(ruFlip.targetCode, "en")

        let roToRu = TranslatorLogic.resolveDirection(text: "Bună seara", selectedSource: .auto, selectedTarget: .russian)
        XCTAssertEqual(roToRu.sourceCode, "ro")
        XCTAssertEqual(roToRu.targetCode, "ru")

        let parsed = TranslatorLogic.parseWorkerResponse("{\"id\":1,\"ok\":true,\"text\":\"Добрый вечер\"}")
        XCTAssertTrue(parsed.ok)
        XCTAssertEqual(parsed.text, "Добрый вечер")

        // Verify long multi-paragraph text scales generously without 5-line truncation
        let longText = """
        Поддержка пользовательских значков приложений или сохранение пользовательского значка Dock в macOS.

        Добавьте опцию в настройках OpenBot > Внешний вид > Цвет значка, чтобы загрузить пользовательский значок или оставить системную иконку macOS без перезаписи при каждом запуске приложения.
        """
        let longSize = SelectionTranslatePopupView.measurePillSize(for: longText)
        XCTAssertGreaterThan(longSize.height, 132, "Long multi-paragraph selection translation should grow beyond old 132pt cap")
        XCTAssertLessThanOrEqual(longSize.height, SelectionTranslatePopupView.maxPopupHeight)
    }

    @MainActor
    func testEveryInterfaceLanguageIsDetected() {
        let samples: [(String, [String])] = [
            ("de", ["hallo", "guten Tag", "Wie geht es dir?", "Können wir uns morgen treffen?"]),
            ("es", ["hola", "gracias", "¿Cómo estás?", "Mañana tenemos una reunión"]),
            ("fr", ["bonjour", "merci", "la fenêtre", "château", "Je suis fatigué"]),
            ("pt-BR", ["obrigado", "bom dia", "Olá", "Você está bem?"]),
            ("zh-Hans", ["你好", "会议", "明天我们开会", "請問車站在哪裡", "用 OpenBot 开会"]),
            ("ja", ["こんにちは", "東京", "会議は明日です", "MacBook Air を買った"]),
            ("ko", ["안녕하세요", "내일 만나요", "MacBook Air 샀어요"]),
            ("hi", ["नमस्ते", "कल मिलेंगे"]),
            ("ru", ["Привет", "Обнови macOS завтра"]),
            ("ro", ["în oraș", "Unde este gara", "multumesc frumos"]),
            // Words that other languages share must stay English.
            ("en", ["hello", "test", "ok", "no", "table", "message", "menu", "restaurant", "version 1.0", "Build failed"])
        ]
        for (code, texts) in samples {
            for text in texts {
                for languages in [TranslationLanguage.common, TranslationLanguage.common + TranslationLanguage.additional] {
                    XCTAssertEqual(TranslatorLogic.detectLanguageCode(for: text, among: languages), code, text)
                }
            }
        }
        XCTAssertNil(TranslatorLogic.detectLanguageCode(for: "  \n"))
    }

    func testAdditionalLanguagesAreDetected() {
        let samples = [
            "it": "Buongiorno, come stai oggi?", "nl": "Goedemorgen, hoe gaat het met je?", "pl": "Dzień dobry, jak się masz?",
            "uk": "Доброго ранку, як у тебе справи?", "cs": "Dobré ráno, jak se dnes máš?", "sk": "Dobré ráno, ako sa dnes máš?",
            "sl": "Danes je zelo lepo vreme, zato gremo na sprehod", "hr": "Danas je jako lijepo vrijeme i idemo u šetnju",
            "sr": "Данас је веома лепо време и идемо у шетњу", "bg": "Днес времето е много хубаво и отиваме на разходка",
            "el": "Καλημέρα, τι κάνεις;", "hu": "Jó reggelt, hogy vagy ma?", "sv": "God morgon, hur mår du idag?",
            "da": "Godmorgen, hvordan har du det i dag?", "no": "God morgen, hvordan har du det i dag? Jeg skal ikke på jobb",
            "fi": "Hyvää huomenta, mitä sinulle kuuluu?", "is": "Góðan daginn, hvernig hefur þú það?",
            "et": "Täna on väga ilus ilm ja me läheme jalutama", "lv": "Šodien ir ļoti jauks laiks", "lt": "Šiandien yra labai gražus oras",
            "ca": "Bon dia, com estàs avui? Què vols fer?", "tr": "Günaydın, bugün nasılsın?", "ar": "صباح الخير، كيف حالك اليوم؟",
            "he": "בוקר טוב, מה שלומך היום?", "fa": "صبح بخیر، امروز چطوری؟", "ur": "صبح بخیر، آپ آج کیسے ہیں؟",
            "bn": "সুপ্রভাত, আপনি কেমন আছেন?", "mr": "शुभ सकाळ, आज तुम्ही कसे आहात?", "gu": "સુપ્રભાત, તમે કેમ છો?",
            "pa": "ਸ਼ੁਭ ਸਵੇਰ, ਤੁਸੀਂ ਕਿਵੇਂ ਹੋ?", "ta": "காலை வணக்கம், எப்படி இருக்கிறீர்கள்?", "te": "శుభోదయం, మీరు ఎలా ఉన్నారు?",
            "kn": "ಶುಭೋದಯ, ನೀವು ಹೇಗಿದ್ದೀರಿ?", "ml": "സുപ്രഭാതം, സുഖമാണോ?", "th": "สวัสดีตอนเช้า คุณเป็นอย่างไรบ้าง",
            "vi": "Chào buổi sáng, hôm nay bạn thế nào?", "id": "Selamat pagi, apa kabar kamu hari ini?",
            "fil-PH": "Magandang umaga, kumusta ka ngayon?", "sw": "Habari za asubuhi, leo ni siku nzuri sana",
            "zu": "Sawubona, unjani namhlanje? Ngiyabonga kakhulu"
        ]
        XCTAssertEqual(Set(samples.keys), Set(TranslationLanguage.additional.map(\.code)))
        let all = TranslationLanguage.common + TranslationLanguage.additional
        let common = Set(TranslationLanguage.common.map(\.code))
        for (code, text) in samples {
            XCTAssertEqual(TranslatorLogic.detectLanguageCode(for: text, among: all), code, text)
            // An Intel Mac must never get a language that it has no model for.
            XCTAssertTrue(common.contains(TranslatorLogic.detectLanguageCode(for: text, among: TranslationLanguage.common) ?? ""), text)
        }
    }

    #if arch(arm64)
    @MainActor
    func testSourceOnlyLanguageIsNeverATarget() {
        let engine = TranslatorEngine.shared
        let (source, target) = (engine.sourceLanguage, engine.targetLanguage)
        defer { engine.clear(); engine.sourceLanguage = source; engine.targetLanguage = target }
        engine.clear()
        engine.targetLanguage = .english
        engine.sourceLanguage = TranslationLanguage.find(code: "zu")!
        XCTAssertFalse(engine.canSwapLanguages)
        engine.swapLanguages()
        XCTAssertEqual(engine.targetLanguage, .english)
        engine.sourceLanguage = .russian
        XCTAssertTrue(engine.canSwapLanguages)

        let defaults = UserDefaults(suiteName: "kerno.source-only")!
        defer { defaults.removePersistentDomain(forName: "kerno.source-only") }
        defaults.set("zu", forKey: "target")
        XCTAssertEqual(TranslatorLogic.savedTarget("target", in: defaults), .home)
    }
    #endif

    @MainActor
    func testAdditionalLanguagesInTheMenu() {
        XCTAssertEqual(TranslationLanguage.others(in: TranslationLanguage.common), [])
        let others = TranslationLanguage.others(in: TranslationLanguage.common + TranslationLanguage.additional)
        XCTAssertEqual(Set(others), Set(TranslationLanguage.additional))
        for (first, second) in zip(others, others.dropFirst()) {
            XCTAssertNotEqual(first.displayName.localizedStandardCompare(second.displayName), .orderedDescending)
        }
    }

    /// A voice of another language would read nonsense, so the button is hidden instead.
    @MainActor
    func testVoiceMatchesTheLanguage() {
        for code in ["fa", "et", "zu", "gu", "pl", "no", "fr", "zh-Hans"] {
            guard let voice = TranslatorEngine.voice(for: code) else { continue }
            XCTAssertTrue(voice.language.hasPrefix(code == "no" ? "nb" : String(code.prefix(2))), "\(code): \(voice.language)")
        }
        XCTAssertEqual(TranslatorEngine.voice(for: "fr")?.language, "fr-FR")
    }

    @MainActor
    func testTranslationLanguageCodesAndFallbackTarget() {
        for code in AppStrings.languages { XCTAssertEqual(TranslationLanguage.find(code: code)?.code, code) }
        XCTAssertEqual(TranslationLanguage.find(code: "pt-PT"), .portuguese)
        XCTAssertEqual(TranslationLanguage.find(code: "zh-CN"), .chinese)
        XCTAssertEqual(TranslationLanguage.find(code: "auto"), .auto)
        #if arch(arm64)
        XCTAssertEqual(TranslationLanguage.find(code: "pl-PL")?.nameEN, "Polish")
        XCTAssertEqual(TranslationLanguage.find(code: "fil")?.code, "fil-PH")
        #else
        XCTAssertNil(TranslationLanguage.find(code: "pl"))
        #endif
        XCTAssertNil(TranslationLanguage.find(code: "kk"))

        // A text that is already in the target language goes to the interface language, or to English.
        XCTAssertEqual(TranslationLanguage.russian.alternative(home: .russian), .english)
        XCTAssertEqual(TranslationLanguage.english.alternative(home: .russian), .russian)
        XCTAssertEqual(TranslationLanguage.german.alternative(home: .russian), .russian)
        XCTAssertEqual(TranslationLanguage.german.alternative(home: .german), .english)
        XCTAssertEqual(TranslationLanguage.english.alternative(home: .english), .russian)
        let direction = TranslatorLogic.resolveDirection(text: "Wie geht es dir?", selectedSource: .auto, selectedTarget: .japanese, home: .russian)
        XCTAssertEqual(direction.sourceCode, "de")
        XCTAssertEqual(direction.targetCode, "ja")
    }

    @MainActor func testSavedTranslationLanguagesSurviveLaunch() throws {
        let suite = "kerno.tests.translator.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertNil(TranslatorLogic.savedLanguage("translator.source", in: defaults))
        XCTAssertEqual(TranslatorLogic.savedTarget("translator.target", in: defaults), .home)
        defaults.set("ro", forKey: "translator.target")
        XCTAssertEqual(TranslatorLogic.savedTarget("translator.target", in: defaults), .romanian)
        defaults.set("auto", forKey: "translator.target")
        XCTAssertEqual(TranslatorLogic.savedTarget("translator.target", in: defaults), .home)

        // Starting the engine must not write over the choices that are already saved.
        let keys = ["translator.source", "translator.target", "translator.selectionTarget"]
        let before = keys.map { UserDefaults.standard.string(forKey: $0) }
        _ = TranslatorEngine.shared
        XCTAssertEqual(keys.map { UserDefaults.standard.string(forKey: $0) }, before)
    }

    /// The app, the worker and the installer keep their own lists; they must name the same languages.
    func testWorkerAndInstallerKnowEveryLanguage() throws {
        let resources = LocalizationTests.root.appendingPathComponent("Resources")
        let worker = try String(contentsOf: resources.appendingPathComponent("offline_translate_worker.py"), encoding: .utf8)
        let setup = try String(contentsOf: resources.appendingPathComponent("setup_offline_translator.sh"), encoding: .utf8)
        for language in TranslationLanguage.common + TranslationLanguage.additional {
            XCTAssertTrue(worker.contains("\"\(language.code)\": \"\(language.nameEN)\""), language.code)
        }
        XCTAssertEqual(OfflineModelFiles.pairNames.count, 20)
        for pair in OfflineModelFiles.pairNames { XCTAssertTrue(setup.contains(" \(pair)-"), pair) }
    }

    #if arch(arm64)
    /// Foreign alphabets and endless repetitions are what goes wrong in the rarer languages.
    func testWorkerTellsAlphabetsAndRepetitions() throws {
        let check = """
        import sys
        sys.dont_write_bytecode = True
        sys.path.insert(0, sys.argv[1])
        import offline_translate_worker as w
        assert w.WIDELY_SPOKEN == set(sys.argv[2].split(","))
        assert w.scripts_of("Hello α µ º é 👍 1") == set()
        assert w.scripts_of("«мир» ਸ") == {"CYRILLIC", "GURMUKHI"}
        assert w.is_stuck("na maji katikaonyesha katikaonyesha katikaonyesha katikaonyesha", "water")
        assert not w.is_stuck("ha ha ha ha", "ha ha ha ha")
        assert not w.is_stuck("The meeting was moved to Friday, and Friday it is.", "")
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-c", check, LocalizationTests.root.appendingPathComponent("Resources").path,
                             TranslationLanguage.common.map(\.code).joined(separator: ",")]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }
    #endif

    // 6. Verify Keyboard Cleaning Mode 5x Escape unlock counter
    func testEscapeSequence() {
        var escapes = EscapeSequence()
        escapes.press(53, at: 1.0)
        XCTAssertEqual(escapes.progress, 1)
        escapes.press(12, at: 1.2)
        XCTAssertEqual(escapes.progress, 0, "Another key starts the sequence over")

        for i in 0..<4 { escapes.press(53, at: 2.0 + Double(i)) }
        XCTAssertFalse(escapes.isComplete)
        escapes.press(53, at: 6.0)
        XCTAssertTrue(escapes.isComplete, "One press a second is quick enough")

        escapes.restart()
        for i in 0..<8 { escapes.press(53, at: 20.0 + Double(i) * 3) }
        XCTAssertFalse(escapes.isComplete, "Scattered presses never unlock")
    }

    // 6b. The GPU figure ignores a lone burst, follows a lasting load and returns to exactly 0
    func testGPULoadFilter() {
        var filter = GPULoadFilter()
        for i in 0..<3 { XCTAssertEqual(filter.add(2, at: Double(i)), 2) }
        XCTAssertEqual(filter.add(90, at: 3), 2, "A lone burst is outvoted")
        XCTAssertEqual(filter.add(2, at: 4), 2)

        var figure = 0.0
        for i in 5..<12 { figure = filter.add(60, at: Double(i)) }
        XCTAssertEqual(figure, 60, accuracy: 0.5, "A lasting load is shown in full")
        for i in 12..<24 { figure = filter.add(0, at: Double(i)) }
        XCTAssertEqual(figure, 0, "Idle is exactly zero")

        XCTAssertEqual(filter.add(40, at: 500), 10, "After a pause the first reading counts for little")
        XCTAssertEqual(GPULoadFilter().adding(.nan), 0)
        XCTAssertEqual(GPULoadFilter().adding(500), 100)

        XCTAssertEqual(TelemetryEngine.gpuClientOwner("pid 437, WindowServer")?.pid, 437)
        XCTAssertEqual(TelemetryEngine.gpuClientOwner("pid 437, WindowServer")?.name, "WindowServer")
        XCTAssertNil(TelemetryEngine.gpuClientOwner("WindowServer"))
    }

    // 7. Verify Clipboard deduplication, single-line collapse, and shortcut parsing
    func testClipboardDeduplicationAndShortcuts() {
        let pinned = ClipboardEntry(kind: .text, text: "Keep me", isPinned: true)
        let multi = ClipboardEntry(kind: .text, text: "Line one\nLine two\tthree")
        XCTAssertEqual(multi.previewLine, "Line one Line two three")

        var list = ClipboardDeduplicator.insert(multi, into: [pinned], limit: 2)
        list = ClipboardDeduplicator.insert(ClipboardEntry(kind: .text, text: "Beta"), into: list, limit: 2)
        XCTAssertEqual(list.count, 3)
        XCTAssertEqual(list[0].text, "Keep me")
        XCTAssertEqual(ShortcutBinding.parse("command:11", fallback: .defaultClipboard).displayText, "⌘B")
        XCTAssertEqual(ShortcutBinding.parse("control+command:11", fallback: .defaultQuickPanel).displayText, "⌃⌘B")
        XCTAssertTrue(ClipboardEntry.kindDisplayLabel(kind: .files, filePaths: ["/tmp/shot.png"]).contains("PNG"))
        XCTAssertTrue(ClipboardEntry.kindDisplayLabel(kind: .files, filePaths: ["/tmp/clip.mp4"]).contains("MPEG-4"))

        let now = Date()
        XCTAssertEqual(ClipboardEntry.shortRelativeTime(for: now.addingTimeInterval(-15), now: now), AppStrings.t("сейчас", "now"))
        XCTAssertEqual(ClipboardEntry.shortRelativeTime(for: now.addingTimeInterval(-5 * 60), now: now), AppStrings.t("5м", "5m"))
        XCTAssertEqual(ClipboardEntry.shortRelativeTime(for: now.addingTimeInterval(-2 * 3600), now: now), AppStrings.t("2ч", "2h"))
        XCTAssertEqual(ClipboardEntry.shortRelativeTime(for: now.addingTimeInterval(-3 * 86400), now: now), AppStrings.t("3д", "3d"))
        XCTAssertFalse(ClipboardEntry(kind: .text, text: "Hello").spotlightTypeLabel.contains("·"))
        XCTAssertEqual(ClipboardVault.adaptivePollInterval(idleSeconds: 2).interval, 0.65, accuracy: 0.001)
        XCTAssertEqual(ClipboardVault.adaptivePollInterval(idleSeconds: 30).interval, 1.50, accuracy: 0.001)
        XCTAssertEqual(ClipboardVault.adaptivePollInterval(idleSeconds: 120).interval, 2.50, accuracy: 0.001)
    }

    // 7b. Verify built-in brightness reading, clamshell lid sensor, and minimal sudoers rule formatting
    func testBrightnessAndSudoersRule() {
        let brightness = BuiltInDisplayBrightness.current()
        XCTAssertNotNil(brightness)
        if let b = brightness {
            XCTAssertGreaterThanOrEqual(b, 0.0)
            XCTAssertLessThanOrEqual(b, 1.0)
        }
        // MacBook lid sensor should be readable via IOPMrootDomain
        XCTAssertNotNil(ClamshellLidMonitor.isLidClosed())

        let valid = PowerStayAwakeService.sudoersRuleLine(for: "alice_1")
        XCTAssertEqual(valid, "alice_1 ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0")
        XCTAssertNil(PowerStayAwakeService.sudoersRuleLine(for: "alice; rm -rf /"))
        XCTAssertNil(PowerStayAwakeService.sudoersRuleLine(for: ""))
    }

    // 7c. Verify two-phase Hold-Space preview choreography (backdrop leads first, photo reveals after delay)
    //     and automatic dismissal when a source file is missing on disk.
    @MainActor
    func testClipboardPreviewStaggersBackdropBeforePhoto() async throws {
        // Create a real tiny 4x4 PNG so full preview decodes cleanly
        let tmpURL = FileManager.default.temporaryDirectory.appendingPathComponent("kerno_test_preview_\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tmpURL) }
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        let pngData = rep.representation(using: .png, properties: [:])!
        try pngData.write(to: tmpURL)

        let controller = ClipboardPreviewController()
        let validEntry = ClipboardEntry(kind: .files, filePaths: [tmpURL.path])
        controller.hoveredImageEntry = validEntry
        XCTAssertTrue(controller.beginSpacePreview())
        XCTAssertTrue(controller.backdropVisible, "Dark backdrop must activate immediately on frame 0")
        XCTAssertFalse(controller.photoVisible, "Photo container must remain hidden until backdrop leads in")

        // Moving within the lead-in must not leave the second image permanently hidden.
        let nextEntry = ClipboardEntry(kind: .files, filePaths: [tmpURL.path])
        controller.hoveredImageEntry = nextEntry
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(controller.previewImageEntryID, nextEntry.id)
        XCTAssertTrue(controller.photoVisible, "Photo container should reveal after lead-in delay")
        XCTAssertNotNil(controller.previewImage, "Decoded image should be loaded")

        controller.endSpacePreview()
        XCTAssertFalse(controller.backdropVisible)
        XCTAssertFalse(controller.photoVisible)
        XCTAssertFalse(controller.isPreviewing)

        // Missing/deleted file should cleanly dismiss instead of spinning forever
        let missingEntry = ClipboardEntry(kind: .files, filePaths: ["/tmp/kerno_definitely_missing_\(UUID().uuidString).png"])
        controller.hoveredImageEntry = missingEntry
        XCTAssertTrue(controller.beginSpacePreview())
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertFalse(controller.isPreviewing, "Missing image file should dismiss cleanly without hanging")
    }

    // 7d. Verify zero-spawn native TelemetryEngine process/memory/SMART sampling and mode gating
    @MainActor
    func testNativeTelemetrySamplingAndModeGating() async throws {
        TelemetryEngine.shared.setMode(.off)
        TelemetryEngine.shared.sampleNow(includeProcesses: true)
        for _ in 0..<30 {
            if !TelemetryEngine.shared.snapshot.topMemoryApps.isEmpty && TelemetryEngine.shared.snapshot.diskHardware != nil {
                break
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        let snap = TelemetryEngine.shared.snapshot
        XCTAssertGreaterThan(snap.memoryTotalBytes, 0)
        XCTAssertGreaterThan(snap.memoryUsedBytes, 0)
        XCTAssertNotNil(snap.diskHardware, "Cached static disk hardware should populate")
        XCTAssertFalse(snap.volumes.isEmpty, "Volumes should populate on full sample")
        XCTAssertFalse(snap.topMemoryApps.isEmpty, "Native libproc reader should find running GUI apps")
        if let topMem = snap.topMemoryApps.first {
            XCTAssertGreaterThan(topMem.memoryBytes, 0, "Top app memory footprint should be > 0")
        }

        // Verify EMA smoothing and strict tenths-based app ranking
        XCTAssertEqual(TelemetrySmoothing.ema(previous: nil, current: 20.0, alpha: 0.4), 20.0, accuracy: 0.0001)
        XCTAssertEqual(TelemetrySmoothing.ema(previous: 10.0, current: 20.0, alpha: 0.4), 14.0, accuracy: 0.0001)
        XCTAssertEqual(TelemetrySmoothing.ema(previous: 0.04, current: 0.0, alpha: 0.5), 0.0, accuracy: 0.0001)

        // Verify Activity Monitor memory-used parity (accounts for Apple Silicon SoC/GPU RAM outside vm.pages)
        let gb: Int64 = 1024 * 1024 * 1024
        let usedAM = TelemetrySmoothing.computeActivityMonitorUsedBytes(
            totalBytes: 16 * gb,
            appBytes: Int64(5.91 * Double(gb)),
            wiredBytes: Int64(1.83 * Double(gb)),
            compressedBytes: Int64(1.14 * Double(gb)),
            cachedBytes: Int64(5.54 * Double(gb)),
            freeExcludingSpeculativeBytes: Int64(0.68 * Double(gb))
        )
        XCTAssertEqual(Double(usedAM) / Double(gb), 9.78, accuracy: 0.02, "Memory used should match Activity Monitor's 9.78 GB")

        // Verify SystemSnapshot suppresses idle no-op publishes (prevents Liquid Glass redraws at idle)
        var s1 = SystemSnapshot()
        s1.cpuTotalPercent = 1.1
        s1.gpuPercent = 1.2
        s1.uptimeSeconds = 3600
        s1.memoryUsedBytes = 9 * gb
        var s2 = s1
        s2.cpuTotalPercent = 1.3
        s2.gpuPercent = 1.4
        s2.uptimeSeconds = 3602
        s2.memoryUsedBytes = 9 * gb + 2 * 1024 * 1024
        XCTAssertFalse(s2.hasVisibleChange(comparedTo: s1), "Sub-display drift should not trigger a Glass redraw")
        s2.cpuTotalPercent = 2.1
        XCTAssertTrue(s2.hasVisibleChange(comparedTo: s1), "Visible integer CPU change must publish")
        XCTAssertTrue(
            TelemetrySmoothing.rankByMetric(
                lhsMetric: 0.26, rhsMetric: 0.24,
                lhsTieBytes: 100_000_000, rhsTieBytes: 2_000_000_000,
                lhsName: "Telegram", rhsName: "Dia"
            ),
            "0.3% (0.26) must strictly outrank 0.2% (0.24) even when the 0.2% app uses more RAM"
        )
        XCTAssertFalse(
            TelemetrySmoothing.rankByMetric(
                lhsMetric: 0.24, rhsMetric: 0.26,
                lhsTieBytes: 2_000_000_000, rhsTieBytes: 100_000_000,
                lhsName: "Dia", rhsName: "Telegram"
            )
        )
        XCTAssertTrue(
            TelemetrySmoothing.rankByMetric(
                lhsMetric: 0.30, rhsMetric: 0.30,
                lhsTieBytes: 900_000_000, rhsTieBytes: 300_000_000,
                lhsName: "Dia", rhsName: "Telegram"
            ),
            "Equal displayed percentages should break ties by memory footprint"
        )
        TelemetryEngine.shared.setMode(.off)
    }

    // 8. Visual render + live OFFLINE translation + NVMe SMART verification
    @MainActor
    func testVisualSnapshotsIfRequested() async throws {
        guard let outDir = ProcessInfo.processInfo.environment["KERNO_SNAPSHOT_DIR"], !outDir.isEmpty else {
            return
        }
        let dirURL = URL(fileURLWithPath: outDir, isDirectory: true)
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        AudioEngine.shared.start()
        TelemetryEngine.shared.sampleNow(includeProcesses: true)
        try? await Task.sleep(for: .milliseconds(450))
        TelemetryEngine.shared.sampleNow(includeProcesses: true)
        TranslatorEngine.shared.sourceLanguage = .auto
        TranslatorEngine.shared.targetLanguage = .romanian
        TranslatorEngine.shared.sourceText = "Добрый вечер, переводчик работает полностью локально."
        TranslatorEngine.shared.translateImmediately()

        let popupState = SelectionTranslateState()
        popupState.start(text: "Good evening, this popup translates locally.")

        // Also verify short greeting regression ("привет" MUST translate to Hello/Hi, never "How are you?")
        let greetingResult = await withCheckedContinuation { (cont: CheckedContinuation<String, Never>) in
            TranslatorEngine.shared.translateAdHoc(text: "привет", preferredTarget: .english, recordInHistory: false) { res in
                switch res {
                case .success(let payload): cont.resume(returning: payload.translated)
                case .failure: cont.resume(returning: "")
                }
            }
        }
        for _ in 0..<60 {
            if !TranslatorEngine.shared.translatedText.isEmpty && !popupState.translatedText.isEmpty {
                break
            }
            try? await Task.sleep(for: .milliseconds(100))
        }

        let greetingLower = greetingResult.lowercased()
        XCTAssertTrue(greetingLower.contains("hello") || greetingLower.contains("hi"), "Unexpected greeting translation: \(greetingResult)")
        XCTAssertFalse(greetingLower.contains("how are you"), "Greeting hallucinated: \(greetingResult)")
        XCTAssertFalse(TranslatorEngine.shared.translatedText.isEmpty, "Offline RU->RO translation should succeed")
        XCTAssertFalse(TranslatorEngine.shared.translatedText.contains("▁"), "No SentencePiece markers should remain")
        XCTAssertFalse(popupState.translatedText.isEmpty, "Selection popup offline translation should succeed")
        XCTAssertNotNil(TelemetryEngine.shared.snapshot.diskHardware, "Disk hardware info should always be populated")

        let actions = MainPanelActions(
            activateApp: { _ in },
            toggleLaunchAtLogin: { true },
            readLaunchAtLogin: { true },
            quitApp: {}
        )

        func render<V: View>(_ view: V, size: NSSize, cornerRadius: CGFloat = 16, filename: String) {
            let framed = ZStack {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color(nsColor: NSColor(calibratedWhite: 0.17, alpha: 0.96)))
                view
            }
            .frame(width: size.width, height: size.height)
            .environment(\.colorScheme, .dark)

            let host = NSHostingView(rootView: framed)
            host.appearance = NSAppearance(named: .darkAqua)
            host.frame = NSRect(origin: .zero, size: size)
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: dirURL.appendingPathComponent(filename))
            }
        }

        let mainSize = NSSize(width: JouleStyle.panelWidth, height: JouleStyle.panelHeight)
        for tab in MainPanelTab.allCases {
            let nav = MainPanelNavigationState(initialTab: tab)
            render(MainPanelView(navigation: nav, actions: actions), size: mainSize, filename: "v2_tab_\(tab.rawValue).png")
        }
        render(
            VStack(spacing: 0) {
                HStack {
                    Spacer(minLength: 0)
                    JouleCapsuleBar(
                        items: MainPanelTab.allCases.map { CapsuleSegmentItem(id: $0, symbol: $0.symbolName, label: $0.title) },
                        selection: .constant(.translator),
                        fillWidth: false,
                        slotWidth: MainPanelView.tabSlotWidth,
                        pillHeight: 24,
                        iconSize: 12.0
                    )
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, JouleStyle.contentInset)
                .padding(.bottom, 10)

                TranslatorTabView(initialShowHistory: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

                JouleDivider().padding(.top, 6).padding(.bottom, 8)
                HStack(spacing: 8) {
                    AccentCircleButton(symbol: "cup.and.saucer.fill", isActive: false, size: 28, width: 56, iconSize: 12.5) {}
                    AccentCircleButton(symbol: "macbook", isActive: false, size: 28, width: 56, iconSize: 12.5) {}
                    Spacer(minLength: 0)
                    JouleLaunchAtLoginButton(isOn: true, tooltip: "") {}
                    JoulePowerQuitButton(tooltip: "") {}
                }
                .padding(.horizontal, JouleStyle.contentInset)
            }
            .padding(.horizontal, JouleStyle.outerPadding)
            .padding(.top, JouleStyle.topPadding)
            .padding(.bottom, JouleStyle.bottomPadding)
            .frame(width: mainSize.width, height: mainSize.height),
            size: mainSize,
            filename: "v2_tab_translator_history.png"
        )

        render(
            ClipboardPanelView(onDismiss: {}, onTranslateText: { _ in }),
            size: ClipboardPanelView.panelSize,
            cornerRadius: ClipboardPanelView.cornerRadius,
            filename: "v2_panel_clipboard.png"
        )
        let nowSnap = Date()
        let sampleEntries: [ClipboardEntry] = [
            ClipboardEntry(kind: .text, text: "ssh prod@kerno.local -p 2222", sourceBundleID: "com.apple.Terminal", copiedAt: nowSnap.addingTimeInterval(-900), isPinned: true),
            ClipboardEntry(kind: .text, text: "https://developer.apple.com/design", sourceBundleID: "com.apple.Safari", copiedAt: nowSnap.addingTimeInterval(-7200), isPinned: true),
            ClipboardEntry(kind: .files, filePaths: ["/tmp/CleanShot 2026-12-25.png"], sourceBundleID: "com.apple.finder", copiedAt: nowSnap.addingTimeInterval(-3600), isPinned: true),
            ClipboardEntry(kind: .text, text: "API_TOKEN_LOCAL_DEV=49281", sourceBundleID: "com.microsoft.VSCode", copiedAt: nowSnap.addingTimeInterval(-86400), isPinned: true),
            ClipboardEntry(kind: .text, text: "Отчёт по кварталу Q4 2026", sourceBundleID: "com.apple.Notes", copiedAt: nowSnap.addingTimeInterval(-172800), isPinned: true),
            ClipboardEntry(kind: .files, filePaths: ["/tmp/CleanShot 2026-12-25 at 15.30.53@2x.png"], sourceBundleID: "com.apple.finder", copiedAt: nowSnap.addingTimeInterval(-25)),
            ClipboardEntry(kind: .text, text: "Список задач на вечер: проверить буфер и собрать релиз", sourceBundleID: "com.apple.Notes", copiedAt: nowSnap.addingTimeInterval(-12 * 60)),
            ClipboardEntry(kind: .files, filePaths: ["/tmp/CleanShot 2026-12-25 at 13.16.36.mp4"], sourceBundleID: "com.apple.finder", copiedAt: nowSnap.addingTimeInterval(-2 * 3600)),
            ClipboardEntry(kind: .text, text: "swift build -Xswiftc -strict-concurrency=complete", sourceBundleID: "com.apple.Terminal", copiedAt: nowSnap.addingTimeInterval(-26 * 3600))
        ]
        render(
            ClipboardPanelView(entriesOverride: sampleEntries, onDismiss: {}, onTranslateText: { _ in }),
            size: ClipboardPanelView.panelSize,
            cornerRadius: ClipboardPanelView.cornerRadius,
            filename: "v2_panel_clipboard_pinned.png"
        )
        render(
            QuickPanelView(
                nav: QuickPanelNavigationState(),
                onDismiss: {},
                onStartKeyboardCleaning: {},
                onOpenClipboard: {},
                onOpenTranslator: {}
            ),
            size: QuickPanelView.barSize,
            cornerRadius: 39,
            filename: "v3_panel_quick_bar.png"
        )
        let pillSize = SelectionTranslatePopupView.measurePillSize(for: popupState.translatedText)
        let pillRadius = SelectionTranslatePopupView.cornerRadius(for: pillSize)
        render(
            SelectionTranslatePopupView(state: popupState, size: pillSize),
            size: pillSize,
            cornerRadius: pillRadius,
            filename: "v4_selection_pill.png"
        )
        // Also render the Dia-style ⌘C luminous flash state!
        popupState.copyFlashActive = true
        popupState.shimmerProgress = 0.25
        render(
            SelectionTranslatePopupView(state: popupState, size: pillSize),
            size: pillSize,
            cornerRadius: pillRadius,
            filename: "v4_selection_pill_flash.png"
        )

        // Also render a multi-paragraph selection translation proving zero "..." truncation
        let longPopupState = SelectionTranslateState()
        longPopupState.translatedText = """
        Поддержка пользовательских значков приложений или сохранение пользовательского значка Dock в macOS.

        Добавьте опцию в настройках OpenBot > Внешний вид > Цвет значка, чтобы загрузить пользовательский значок или оставить системную иконку macOS без перезаписи при каждом запуске.
        """
        let longPillSize = SelectionTranslatePopupView.measurePillSize(for: longPopupState.translatedText)
        let longPillRadius = SelectionTranslatePopupView.cornerRadius(for: longPillSize)
        render(
            SelectionTranslatePopupView(state: longPopupState, size: longPillSize),
            size: longPillSize,
            cornerRadius: longPillRadius,
            filename: "v4_selection_pill_long.png"
        )

        for entry in TranslatorEngine.shared.recentHistory where entry.sourceText == "Добрый вечер, переводчик работает полностью локально." || entry.sourceText == "Good evening, this popup translates locally." {
            TranslatorEngine.shared.deleteHistory(entry)
        }
        TranslatorEngine.shared.shutdown()
    }
}

private extension GPULoadFilter {
    func adding(_ percent: Double) -> Double {
        var copy = self
        return copy.add(percent, at: 0)
    }
}
