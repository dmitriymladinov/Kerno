import AppKit
import AVFoundation
import Foundation
import os

// MARK: - Model Download Progress

/// How much of the language model is on the disk and how long the rest will take.
public struct ModelDownloadProgress: Equatable, Sendable {
    public private(set) var done: Int64 = 0
    public private(set) var total: Int64 = 0
    private var samples: [Sample] = []

    private struct Sample: Equatable, Sendable {
        let time: TimeInterval
        let done: Int64
    }

    /// Data reaches the disk in bursts, so the speed is an average over this many seconds.
    private static let window: TimeInterval = 60
    private static let minimumSpan: TimeInterval = 5

    public init() {}

    /// Reads "PROGRESS:<bytes ready>:<bytes in total>" from the setup script.
    static func parse(_ line: String) -> (done: Int64, total: Int64)? {
        let parts = line.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "PROGRESS",
              let done = Int64(parts[1]), let total = Int64(parts[2]), done >= 0, total > 0 else { return nil }
        return (min(done, total), total)
    }

    mutating func add(done newDone: Int64, total newTotal: Int64, at time: TimeInterval) {
        total = newTotal
        // Temporary files come and go; the bar never moves back.
        done = min(newTotal, max(done, newDone))
        samples.append(Sample(time: time, done: done))
        while samples.count > 2, time - samples[1].time >= Self.window { samples.removeFirst() }
    }

    public var fraction: Double { total > 0 ? Double(done) / Double(total) : 0 }

    /// 100% appears only when everything is here.
    public var percent: Int { Int(fraction * 100) }

    /// Unknown at the start and while nothing arrives.
    public var secondsLeft: TimeInterval? {
        guard let first = samples.first, let last = samples.last, done < total,
              last.time - first.time >= Self.minimumSpan, last.done > first.done else { return nil }
        return Double(total - done) * (last.time - first.time) / Double(last.done - first.done)
    }

    public var sizeText: String {
        let ready = AppStrings.formatBytes(done), all = AppStrings.formatBytes(total)
        return AppStrings.t("\(ready) из \(all)", "\(ready) of \(all)")
    }

    public var timeText: String {
        if done >= total { return AppStrings.t("Почти готово…", "Almost ready…") }
        guard let seconds = secondsLeft else { return AppStrings.t("Считаем время…", "Estimating time…") }
        if seconds < 60 { return AppStrings.t("Осталось меньше минуты", "Less than a minute left") }
        let time = AppStrings.formatUptime((seconds / 60).rounded(.up) * 60)
        return AppStrings.t("Осталось около \(time)", "About \(time) left")
    }
}

// MARK: - Supported Offline Languages

public struct TranslationLanguage: Identifiable, Hashable, Codable, Sendable {
    public let code: String
    public let nameRU: String
    public let nameEN: String
    public let shortCode: String

    public var id: String { code }
    public var displayName: String { AppStrings.t(nameRU, Phrase(key: nameEN)) }

    public static let auto = TranslationLanguage(code: "auto", nameRU: "Авто", nameEN: "Auto", shortCode: "AUTO")
    public static let russian = TranslationLanguage(code: "ru", nameRU: "Русский", nameEN: "Russian", shortCode: "RU")
    public static let english = TranslationLanguage(code: "en", nameRU: "Английский", nameEN: "English", shortCode: "EN")
    public static let romanian = TranslationLanguage(code: "ro", nameRU: "Румынский", nameEN: "Romanian", shortCode: "RO")

    public static let german = TranslationLanguage(code: "de", nameRU: "Немецкий", nameEN: "German", shortCode: "DE")
    public static let spanish = TranslationLanguage(code: "es", nameRU: "Испанский", nameEN: "Spanish", shortCode: "ES")
    public static let french = TranslationLanguage(code: "fr", nameRU: "Французский", nameEN: "French", shortCode: "FR")
    public static let portuguese = TranslationLanguage(code: "pt-BR", nameRU: "Португальский", nameEN: "Portuguese", shortCode: "PT")
    public static let chinese = TranslationLanguage(code: "zh-Hans", nameRU: "Китайский", nameEN: "Chinese", shortCode: "ZH")
    public static let japanese = TranslationLanguage(code: "ja", nameRU: "Японский", nameEN: "Japanese", shortCode: "JA")
    public static let korean = TranslationLanguage(code: "ko", nameRU: "Корейский", nameEN: "Korean", shortCode: "KO")
    public static let hindi = TranslationLanguage(code: "hi", nameRU: "Хинди", nameEN: "Hindi", shortCode: "HI")

    /// Every interface language plus Romanian. The codes are the ones the model and AppStrings use.
    /// Both kinds of Mac have these; the small models for Intel know no others.
    public static let common: [TranslationLanguage] = [
        .russian, .english, .romanian, .german, .spanish, .french, .portuguese, .chinese, .japanese, .korean, .hindi
    ]

    /// Only the model for Apple Silicon knows these. They are already inside it and need no extra download.
    static let additional: [TranslationLanguage] = [
        TranslationLanguage(code: "it", nameRU: "Итальянский", nameEN: "Italian", shortCode: "IT"),
        TranslationLanguage(code: "nl", nameRU: "Нидерландский", nameEN: "Dutch", shortCode: "NL"),
        TranslationLanguage(code: "pl", nameRU: "Польский", nameEN: "Polish", shortCode: "PL"),
        TranslationLanguage(code: "uk", nameRU: "Украинский", nameEN: "Ukrainian", shortCode: "UK"),
        TranslationLanguage(code: "cs", nameRU: "Чешский", nameEN: "Czech", shortCode: "CS"),
        TranslationLanguage(code: "sk", nameRU: "Словацкий", nameEN: "Slovak", shortCode: "SK"),
        TranslationLanguage(code: "sl", nameRU: "Словенский", nameEN: "Slovenian", shortCode: "SL"),
        TranslationLanguage(code: "hr", nameRU: "Хорватский", nameEN: "Croatian", shortCode: "HR"),
        TranslationLanguage(code: "sr", nameRU: "Сербский", nameEN: "Serbian", shortCode: "SR"),
        TranslationLanguage(code: "bg", nameRU: "Болгарский", nameEN: "Bulgarian", shortCode: "BG"),
        TranslationLanguage(code: "el", nameRU: "Греческий", nameEN: "Greek", shortCode: "EL"),
        TranslationLanguage(code: "hu", nameRU: "Венгерский", nameEN: "Hungarian", shortCode: "HU"),
        TranslationLanguage(code: "sv", nameRU: "Шведский", nameEN: "Swedish", shortCode: "SV"),
        TranslationLanguage(code: "da", nameRU: "Датский", nameEN: "Danish", shortCode: "DA"),
        TranslationLanguage(code: "no", nameRU: "Норвежский", nameEN: "Norwegian", shortCode: "NO"),
        TranslationLanguage(code: "fi", nameRU: "Финский", nameEN: "Finnish", shortCode: "FI"),
        TranslationLanguage(code: "is", nameRU: "Исландский", nameEN: "Icelandic", shortCode: "IS"),
        TranslationLanguage(code: "et", nameRU: "Эстонский", nameEN: "Estonian", shortCode: "ET"),
        TranslationLanguage(code: "lv", nameRU: "Латышский", nameEN: "Latvian", shortCode: "LV"),
        TranslationLanguage(code: "lt", nameRU: "Литовский", nameEN: "Lithuanian", shortCode: "LT"),
        TranslationLanguage(code: "ca", nameRU: "Каталанский", nameEN: "Catalan", shortCode: "CA"),
        TranslationLanguage(code: "tr", nameRU: "Турецкий", nameEN: "Turkish", shortCode: "TR"),
        TranslationLanguage(code: "ar", nameRU: "Арабский", nameEN: "Arabic", shortCode: "AR"),
        TranslationLanguage(code: "he", nameRU: "Иврит", nameEN: "Hebrew", shortCode: "HE"),
        TranslationLanguage(code: "fa", nameRU: "Персидский", nameEN: "Persian", shortCode: "FA"),
        TranslationLanguage(code: "ur", nameRU: "Урду", nameEN: "Urdu", shortCode: "UR"),
        TranslationLanguage(code: "bn", nameRU: "Бенгальский", nameEN: "Bengali", shortCode: "BN"),
        TranslationLanguage(code: "mr", nameRU: "Маратхи", nameEN: "Marathi", shortCode: "MR"),
        TranslationLanguage(code: "gu", nameRU: "Гуджарати", nameEN: "Gujarati", shortCode: "GU"),
        TranslationLanguage(code: "pa", nameRU: "Панджаби", nameEN: "Punjabi", shortCode: "PA"),
        TranslationLanguage(code: "ta", nameRU: "Тамильский", nameEN: "Tamil", shortCode: "TA"),
        TranslationLanguage(code: "te", nameRU: "Телугу", nameEN: "Telugu", shortCode: "TE"),
        TranslationLanguage(code: "kn", nameRU: "Каннада", nameEN: "Kannada", shortCode: "KN"),
        TranslationLanguage(code: "ml", nameRU: "Малаялам", nameEN: "Malayalam", shortCode: "ML"),
        TranslationLanguage(code: "th", nameRU: "Тайский", nameEN: "Thai", shortCode: "TH"),
        TranslationLanguage(code: "vi", nameRU: "Вьетнамский", nameEN: "Vietnamese", shortCode: "VI"),
        TranslationLanguage(code: "id", nameRU: "Индонезийский", nameEN: "Indonesian", shortCode: "ID"),
        TranslationLanguage(code: "fil-PH", nameRU: "Филиппинский", nameEN: "Filipino", shortCode: "FIL"),
        TranslationLanguage(code: "sw", nameRU: "Суахили", nameEN: "Swahili", shortCode: "SW"),
        TranslationLanguage(code: "zu", nameRU: "Зулу", nameEN: "Zulu", shortCode: "ZU")
    ]

    /// The model understands these well but cannot write in them: it mixes in other languages and alphabets.
    static let readOnlyCodes: Set<String> = ["pa", "zu"]

    #if arch(arm64)
    static let all: [TranslationLanguage] = common + additional
    #else
    static let all: [TranslationLanguage] = common
    #endif
    public static let sources: [TranslationLanguage] = [.auto] + all
    public static let targets: [TranslationLanguage] = all.filter { !readOnlyCodes.contains($0.code) }

    /// The language of the interface: the natural one to translate into.
    public static var home: TranslationLanguage { find(code: AppStrings.language) ?? .english }

    /// Accepts regional codes too: "pt" and "pt-PT" give Portuguese, "zh-CN" gives Chinese.
    public static func find(code: String) -> TranslationLanguage? {
        func base(_ code: String) -> Substring { code.lowercased().prefix { $0 != "-" && $0 != "_" } }
        return sources.first { base($0.code) == base(code) }
    }

    /// Arabic, Hebrew, Persian and Urdu are written from right to left.
    public static func isRightToLeft(_ code: String) -> Bool { ["ar", "he", "fa", "ur"].contains(code) }

    /// The languages for the menu that stay out of its first level, in the alphabetical order of the interface.
    static func others(in items: [TranslationLanguage]) -> [TranslationLanguage] {
        items.filter { additional.contains($0) }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    /// Where to translate a text that is already in this language.
    public func alternative(home: TranslationLanguage = .home) -> TranslationLanguage {
        if self != home { return home }
        return self == .english ? .russian : .english
    }
}

public struct TranslationHistoryEntry: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let sourceText: String
    public let translatedText: String
    public let sourceCode: String
    public let targetCode: String
    public let timestamp: Date

    public init(
        id: UUID = UUID(),
        sourceText: String,
        translatedText: String,
        sourceCode: String,
        targetCode: String,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.sourceText = sourceText
        self.translatedText = translatedText
        self.sourceCode = sourceCode
        self.targetCode = targetCode
        self.timestamp = timestamp
    }
}

// MARK: - Pure Offline Language Detection & Direction Logic (Unit-Tested)

public enum TranslatorLogic {
    /// The user's saved choice. Read as an initial value: an assignment in `init` runs `didSet` and overwrites it.
    static func savedLanguage(_ key: String, in defaults: UserDefaults = .standard) -> TranslationLanguage? {
        defaults.string(forKey: key).flatMap(TranslationLanguage.find(code:))
    }

    /// A target is never "Auto". Without a saved choice it is the interface language.
    static func savedTarget(_ key: String, in defaults: UserDefaults = .standard) -> TranslationLanguage {
        guard let saved = savedLanguage(key, in: defaults), TranslationLanguage.targets.contains(saved) else { return .home }
        return saved
    }

    /// Detects the dominant supported language on the Mac itself.
    public static func detectLanguageCode(for text: String) -> String? {
        detectLanguageCode(for: text, among: TranslationLanguage.all)
    }

    static func detectLanguageCode(for text: String, among languages: [TranslationLanguage]) -> String? {
        LanguageDetector.detect(text, supported: Set(languages.map(\.code)))
    }

    /// Resolves effective offline (source, target) pair.
    public static func resolveDirection(
        text: String,
        selectedSource: TranslationLanguage,
        selectedTarget: TranslationLanguage,
        home: TranslationLanguage = .home
    ) -> (sourceCode: String, targetCode: String, detectedCode: String?) {
        let detected = detectLanguageCode(for: text)
        guard selectedSource == .auto else {
            return (selectedSource.code, selectedTarget.code, detected)
        }
        let resolvedSource = detected ?? selectedTarget.alternative(home: home).code
        if resolvedSource == selectedTarget.code {
            return (resolvedSource, selectedTarget.alternative(home: home).code, detected)
        }
        return (resolvedSource, selectedTarget.code, detected)
    }

    public static func parseWorkerResponse(_ line: String) -> (ok: Bool, text: String?, error: String?) {
        guard let data = line.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (false, nil, "Invalid worker JSON")
        }
        let ok = (json["ok"] as? Bool) ?? false
        return (ok, json["text"] as? String, json["error"] as? String)
    }
}

/// Lets a newer request drop an older one that still waits for the model.
public final class TranslationTicket: Sendable {
    private let cancelled = OSAllocatedUnfairLock<Bool>(initialState: false)
    public var isCancelled: Bool { cancelled.withLock { $0 } }
    public func cancel() { cancelled.withLock { $0 = true } }
}

/// Checks that the weights are complete. A cancelled download leaves only the small config files.
enum OfflineModelFiles {
    /// Folders of the small models for Intel Macs: every language to English and back.
    static let pairNames: [String] = TranslationLanguage.common.filter { $0 != .english }.flatMap { language in
        let code = ["pt-BR": "pb", "zh-Hans": "zh"][language.code] ?? language.code
        return ["en_\(code)", "\(code)_en"]
    }

    static func isComplete(at dir: URL) -> Bool {
        let fm = FileManager.default
        func has(_ name: String) -> Bool { fm.fileExists(atPath: dir.appendingPathComponent(name).path) }
        guard has("config.json") else { return false }
        if has("model.safetensors") { return true }
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("model.safetensors.index.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let map = json["weight_map"] as? [String: String], !map.isEmpty else { return false }
        return Set(map.values).allSatisfy(has)
    }
}

// MARK: - Persistent Local Offline Worker Bridge (Zero Internet)

private final class OfflineWorkerBridge: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.kerno.offline-translator", qos: .userInitiated)
    private struct ProcHandles {
        var process: Process?
        var stdinHandle: FileHandle?
        var stdoutHandle: FileHandle?
        var isShutDown = false
    }
    private let procLock = OSAllocatedUnfairLock<ProcHandles>(initialState: ProcHandles())
    private var stdoutBuffer = Data()
    private var nextID: Int = 1
    private var idleShutdownWork: DispatchWorkItem?
    private static let idleShutdownDelay: TimeInterval = 300.0

    private static var runtimeBaseURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport.appendingPathComponent("com.kerno.app/offline-translator", isDirectory: true)
    }

    private func resolvePythonPath() -> String? {
        let fm = FileManager.default
        let base = Self.runtimeBaseURL
        let models = base.appendingPathComponent("models")
        let mlxPy = base.appendingPathComponent("mlx-venv/bin/python").path
        if fm.isExecutableFile(atPath: mlxPy)
            && OfflineModelFiles.isComplete(at: models.appendingPathComponent("translategemma_4b_4bit")) {
            return mlxPy
        }
        let legacyPy = base.appendingPathComponent("venv/bin/python").path
        if fm.isExecutableFile(atPath: legacyPy) {
            return legacyPy
        }
        return nil
    }

    var isInstalled: Bool {
        let fm = FileManager.default
        let base = Self.runtimeBaseURL
        let models = base.appendingPathComponent("models")
        let mlxPy = base.appendingPathComponent("mlx-venv/bin/python").path
        if fm.isExecutableFile(atPath: mlxPy)
            && OfflineModelFiles.isComplete(at: models.appendingPathComponent("translategemma_4b_4bit")) {
            return true
        }
        let py = base.appendingPathComponent("venv/bin/python").path
        guard fm.isExecutableFile(atPath: py) else { return false }
        return OfflineModelFiles.pairNames.allSatisfy {
            fm.fileExists(atPath: models.appendingPathComponent("\($0)/model/model.bin").path)
        }
    }

    private func resolveWorkerScriptPath() -> String {
        if let bundled = Bundle.main.path(forResource: "offline_translate_worker", ofType: "py") {
            return bundled
        }
        return Self.runtimeBaseURL.appendingPathComponent("worker.py").path
    }

    private func rescheduleIdleShutdownLocked() {
        idleShutdownWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.stopLocked()
        }
        idleShutdownWork = work
        queue.asyncAfter(deadline: .now() + Self.idleShutdownDelay, execute: work)
    }

    func warmUp() {
        queue.async { [weak self] in
            guard let self else { return }
            if self.ensureStarted() {
                self.rescheduleIdleShutdownLocked()
            }
        }
    }

    func translate(text: String, src: String, dst: String, ticket: TranslationTicket,
                   completion: @escaping @Sendable (Result<String, Error>) -> Void) {
        queue.async { [weak self] in
            // A superseded request must not make the newer one wait for the model.
            guard let self, !ticket.isCancelled else { return }
            self.idleShutdownWork?.cancel()
            defer { self.rescheduleIdleShutdownLocked() }

            for attempt in 0..<2 {
                guard self.ensureStarted() else {
                    completion(.failure(NSError(
                        domain: "KernoTranslator",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: AppStrings.t(
                            "Локальные модели перевода не найдены.",
                            "Offline translation models are not installed."
                        )]
                    )))
                    return
                }
                let (stdin, stdout) = self.procLock.withLock { ($0.stdinHandle, $0.stdoutHandle) }
                guard let stdin, let stdout else {
                    if attempt == 0 { self.stopLocked(); continue }
                    completion(.failure(NSError(domain: "KernoTranslator", code: 1)))
                    return
                }

                let reqID = self.nextID
                self.nextID += 1
                let payload: [String: Any] = ["id": reqID, "src": src, "dst": dst, "text": text]
                guard let data = try? JSONSerialization.data(withJSONObject: payload),
                      var lineData = Optional(data) else {
                    completion(.failure(NSError(domain: "KernoTranslator", code: 2)))
                    return
                }
                lineData.append(0x0A)
                do {
                    try stdin.write(contentsOf: lineData)
                } catch {
                    self.stopLocked()
                    if attempt == 0 { continue }
                    completion(.failure(error))
                    return
                }

                // Only guards against a hung worker, so it leaves plenty of time for a long text.
                let limit = 180 + Double(text.count) * 0.1
                guard let responseLine = self.readLine(from: stdout, timeout: limit) else {
                    self.stopLocked()
                    if attempt == 0 { continue }
                    completion(.failure(NSError(domain: "KernoTranslator", code: 3, userInfo: [
                        NSLocalizedDescriptionKey: AppStrings.t("Локальный переводчик перезапускается…", "Local translator restarting…")
                    ])))
                    return
                }

                let parsed = TranslatorLogic.parseWorkerResponse(responseLine)
                if parsed.ok, let translated = parsed.text {
                    completion(.success(translated))
                } else {
                    // Start clean next time: a worker that could not load the model never retries.
                    self.stopLocked()
                    completion(.failure(NSError(domain: "KernoTranslator", code: 4, userInfo: [
                        NSLocalizedDescriptionKey: parsed.error ?? AppStrings.t("Ошибка локального перевода", "Local translation error")
                    ])))
                }
                return
            }
        }
    }

    private static func terminateAndReap(_ process: Process?) {
        guard let p = process else { return }
        if p.isRunning {
            p.terminate()
        }
        DispatchQueue.global(qos: .utility).async {
            let deadline = ProcessInfo.processInfo.systemUptime + 2.0
            while p.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
                usleep(50_000)
            }
            if p.isRunning {
                kill(p.processIdentifier, SIGKILL)
            }
            p.waitUntilExit()
        }
    }

    /// Terminates the child worker for good, without waiting behind a blocked readLine() on `queue`.
    /// The pipes stay open here: `queue` may be using them, and they close with their last reference.
    func stop() {
        let handles = procLock.withLock { h -> ProcHandles in
            let copy = h
            h = ProcHandles(isShutDown: true)
            return copy
        }
        Self.terminateAndReap(handles.process)
        queue.async { [weak self] in
            self?.idleShutdownWork?.cancel()
            self?.idleShutdownWork = nil
            self?.stdoutBuffer.removeAll(keepingCapacity: false)
        }
    }

    private func ensureStarted() -> Bool {
        let (alreadyRunning, isShutDown) = procLock.withLock { h in
            (h.process?.isRunning == true, h.isShutDown)
        }
        if isShutDown { return false }
        if alreadyRunning { return true }
        stopLocked()

        let base = Self.runtimeBaseURL
        guard let pythonPath = resolvePythonPath() else { return false }
        let workerPath = resolveWorkerScriptPath()
        let modelsPath = base.appendingPathComponent("models").path
        guard FileManager.default.fileExists(atPath: workerPath) else {
            return false
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: pythonPath)
        proc.arguments = [workerPath, modelsPath]
        var env = ProcessInfo.processInfo.environment
        env["PYTHONUNBUFFERED"] = "1"
        env["CT2_VERBOSE"] = "0"
        env["HF_HUB_OFFLINE"] = "1"
        env["TRANSFORMERS_OFFLINE"] = "1"
        env["TOKENIZERS_PARALLELISM"] = "false"
        proc.environment = env

        let inPipe = Pipe()
        let outPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice

        do {
            try proc.run()
        } catch {
            return false
        }

        // Without this, writing to a worker that has just died kills the whole app with SIGPIPE.
        _ = fcntl(inPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

        let accepted = procLock.withLock { h -> Bool in
            if h.isShutDown { return false }
            h.process = proc
            h.stdinHandle = inPipe.fileHandleForWriting
            h.stdoutHandle = outPipe.fileHandleForReading
            return true
        }
        guard accepted else {
            Self.terminateAndReap(proc)
            return false
        }
        self.stdoutBuffer.removeAll(keepingCapacity: true)

        // Wait for initial {"ready": true} handshake
        guard let readyLine = readLine(from: outPipe.fileHandleForReading, timeout: 120),
              readyLine.contains("\"ready\"") else {
            stopLocked()
            return false
        }
        return true
    }

    /// Reads one line. Returns nil when the worker is gone, fails or stays silent for too long.
    private func readLine(from handle: FileHandle, timeout: TimeInterval) -> String? {
        let fd = handle.fileDescriptor
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var chunk = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            if let newline = stdoutBuffer.firstIndex(of: 0x0A) {
                let line = String(data: stdoutBuffer[stdoutBuffer.startIndex..<newline], encoding: .utf8)
                stdoutBuffer.removeSubrange(stdoutBuffer.startIndex...newline)
                return line
            }
            let left = deadline - ProcessInfo.processInfo.systemUptime
            guard left > 0 else { return nil }
            var request = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&request, 1, Int32(min(left, 3600) * 1000) + 1)
            if ready == 0 || (ready < 0 && errno == EINTR) { continue }
            guard ready > 0 else { return nil }
            let count = read(fd, &chunk, chunk.count)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { return nil }
            stdoutBuffer.append(contentsOf: chunk[0..<count])
        }
    }

    private func stopLocked() {
        let handles = procLock.withLock { h -> ProcHandles in
            let copy = h
            h = ProcHandles(isShutDown: copy.isShutDown)
            return copy
        }
        try? handles.stdinHandle?.close()
        try? handles.stdoutHandle?.close()
        Self.terminateAndReap(handles.process)
        stdoutBuffer.removeAll(keepingCapacity: false)
    }
}

// MARK: - Observable 100% Offline Translator Engine

@MainActor
public final class TranslatorEngine: ObservableObject {
    public static let shared = TranslatorEngine()

    @Published public var sourceText: String = "" {
        didSet {
            if !suppressAutoTranslate {
                scheduleDebouncedTranslation()
            }
        }
    }
    @Published public private(set) var translatedText: String = ""
    @Published public var sourceLanguage: TranslationLanguage = TranslatorLogic.savedLanguage("translator.source") ?? .auto {
        didSet {
            UserDefaults.standard.set(sourceLanguage.code, forKey: "translator.source")
            if !suppressAutoTranslate {
                translateImmediately()
            }
        }
    }
    @Published public var targetLanguage: TranslationLanguage = TranslatorLogic.savedTarget("translator.target") {
        didSet {
            UserDefaults.standard.set(targetLanguage.code, forKey: "translator.target")
            if !suppressAutoTranslate {
                translateImmediately()
            }
        }
    }
    /// Dedicated target language always used when translating highlighted text via ⌃⌘T.
    @Published public var selectionTargetLanguage: TranslationLanguage = TranslatorLogic.savedTarget("translator.selectionTarget") {
        didSet {
            UserDefaults.standard.set(selectionTargetLanguage.code, forKey: "translator.selectionTarget")
        }
    }
    @Published public private(set) var effectiveTargetCode: String = "ru"
    @Published public private(set) var detectedLanguageCode: String?
    @Published public private(set) var isTranslating: Bool = false
    @Published public private(set) var errorMessage: String?
    @Published public private(set) var copiedFeedback: Bool = false
    @Published public private(set) var recentHistory: [TranslationHistoryEntry] = []
    @Published public private(set) var isOfflineInstalled: Bool = false
    @Published public private(set) var isInstallingOffline: Bool = false
    @Published public private(set) var installStageText: String = ""
    @Published public private(set) var installError: String?
    /// Known only while the language model itself is downloading.
    @Published public private(set) var installProgress: ModelDownloadProgress?

    private var suppressAutoTranslate = false
    private var debounceTask: Task<Void, Never>?
    private var copyFeedbackTask: Task<Void, Never>?
    private var requestToken: Int = 0
    private var activeTicket: TranslationTicket?
    private var installToken = 0
    private lazy var synthesizer = AVSpeechSynthesizer()
    private var spokenLanguages: [String: Bool] = [:]
    private let worker = OfflineWorkerBridge()
    private let installProcLock = OSAllocatedUnfairLock<Process?>(initialState: nil)
    private let historyURL: URL
    private let historySaveQueue = DispatchQueue(label: "com.kerno.translator-history-io", qos: .utility)
    private static let maxHistoryCount = 40

    private init() {
        self.historyURL = HistoryStore.shared.directory.appendingPathComponent("TranslationHistory.json")

        effectiveTargetCode = targetLanguage.code
        self.isOfflineInstalled = worker.isInstalled
        loadHistoryFromDisk()
    }

    public var isOfflineReady: Bool {
        worker.isInstalled
    }

    public func refreshOfflineStatus() {
        let installed = worker.isInstalled
        if isOfflineInstalled != installed {
            isOfflineInstalled = installed
        }
    }

    public func warmUp() {
        refreshOfflineStatus()
        guard isOfflineInstalled else { return }
        worker.warmUp()
    }

    /// Runs the bundled offline-translator setup script once to download the local model (~2.1 GB on Apple Silicon).
    public func installOfflineModels() {
        guard !isInstallingOffline else { return }
        guard let scriptPath = Bundle.main.path(forResource: "setup_offline_translator", ofType: "sh") else {
            installError = AppStrings.t(
                "Скрипт установки модели не найден в пакете приложения.",
                "Model installer script not found in app bundle."
            )
            return
        }
        let workerSrc = Bundle.main.path(forResource: "offline_translate_worker", ofType: "py") ?? ""
        isInstallingOffline = true
        installError = nil
        installProgress = nil
        installStageText = AppStrings.t("Подготовка локальной среды…", "Preparing local runtime…")

        installToken += 1
        let token = installToken
        let lock = installProcLock
        Task.detached(priority: .userInitiated) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/bash")
            proc.arguments = workerSrc.isEmpty ? [scriptPath] : [scriptPath, workerSrc]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = pipe

            lock.withLock { $0 = proc }
            do {
                try proc.run()
            } catch {
                lock.withLock { if $0 === proc { $0 = nil } }
                let msg = error.localizedDescription
                await MainActor.run {
                    let eng = TranslatorEngine.shared
                    guard eng.installToken == token else { return }
                    eng.isInstallingOffline = false
                    eng.installStageText = ""
                    eng.installError = msg
                }
                return
            }

            // Cancelled before the script had started.
            if await MainActor.run(body: { TranslatorEngine.shared.installToken != token }) {
                Self.terminateTree(proc)
            }

            try? pipe.fileHandleForWriting.close()
            let readHandle = pipe.fileHandleForReading
            var buffer = Data()
            var lastErrorLine = ""

            while true {
                let chunk = readHandle.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let nl = buffer.firstIndex(of: 0x0A) {
                    let lineData = buffer.subdata(in: 0..<nl)
                    buffer.removeSubrange(0...nl)
                    let line = String(decoding: lineData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !line.isEmpty else { continue }
                    if let bytes = ModelDownloadProgress.parse(line) {
                        await MainActor.run {
                            let eng = TranslatorEngine.shared
                            guard eng.installToken == token else { return }
                            var progress = eng.installProgress ?? ModelDownloadProgress()
                            progress.add(done: bytes.done, total: bytes.total, at: ProcessInfo.processInfo.systemUptime)
                            eng.installProgress = progress
                        }
                    } else if line.hasPrefix("STAGE:") {
                        let stage = String(line.dropFirst(6))
                        let label: String
                        switch stage {
                        case "python":
                            label = AppStrings.t("Шаг 1 из 3 · Загрузка Python 3.12…", "Step 1 of 3 · Downloading Python 3.12…")
                        case "runtime":
                            label = AppStrings.t("Шаг 2 из 3 · Установка переводчика…", "Step 2 of 3 · Installing the translator…")
                        case "model":
                            label = AppStrings.t("Шаг 3 из 3 · Загрузка языков…", "Step 3 of 3 · Downloading languages…")
                        case "done":
                            label = AppStrings.t("Готово!", "Ready!")
                        default:
                            label = stage
                        }
                        await MainActor.run {
                            let eng = TranslatorEngine.shared
                            guard eng.installToken == token else { return }
                            eng.installStageText = label
                            eng.installProgress = nil
                        }
                    } else {
                        lastErrorLine = line
                    }
                }
            }

            proc.waitUntilExit()
            lock.withLock { if $0 === proc { $0 = nil } }
            let ok = (proc.terminationStatus == 0)
            let errDetail = lastErrorLine

            await MainActor.run {
                let eng = TranslatorEngine.shared
                // A cancelled install must not report an error or disturb a newer one.
                guard eng.installToken == token else { return }
                eng.isInstallingOffline = false
                eng.installStageText = ""
                eng.installProgress = nil
                eng.refreshOfflineStatus()
                if ok && eng.isOfflineInstalled {
                    eng.installError = nil
                    eng.errorMessage = nil
                    eng.warmUp()
                    if !eng.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        eng.translateImmediately()
                    }
                } else {
                    eng.installError = errDetail.isEmpty
                        ? AppStrings.t("Не удалось установить модель. Проверьте интернет и попробуйте снова.", "Failed to install model. Check internet connection and retry.")
                        : errDetail
                }
            }
        }
    }

    /// Stops the script together with the downloads it started; a plain terminate leaves them running.
    private nonisolated static func terminateTree(_ proc: Process) {
        guard proc.isRunning else { return }
        let children = ProcessList.descendants(of: proc.processIdentifier)
        proc.terminate()
        for pid in children { kill(pid, SIGTERM) }
    }

    public func cancelOfflineInstall() {
        installToken += 1
        let proc = installProcLock.withLock { p -> Process? in
            let current = p
            p = nil
            return current
        }
        if let proc { Self.terminateTree(proc) }
        if isInstallingOffline { isInstallingOffline = false }
        if !installStageText.isEmpty { installStageText = "" }
        if installProgress != nil { installProgress = nil }
    }

    /// Translates arbitrary text offline without mutating the main Translator tab state (used by selection popup).
    @discardableResult
    public func translateAdHoc(
        text: String,
        preferredTarget: TranslationLanguage? = nil,
        recordInHistory: Bool = true,
        completion: @escaping @MainActor @Sendable (Result<(translated: String, sourceCode: String, targetCode: String), Error>) -> Void
    ) -> TranslationTicket {
        let ticket = TranslationTicket()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ticket }
        let target = preferredTarget ?? selectionTargetLanguage
        let dir = TranslatorLogic.resolveDirection(
            text: trimmed,
            selectedSource: .auto,
            selectedTarget: target
        )
        worker.translate(text: trimmed, src: dir.sourceCode, dst: dir.targetCode, ticket: ticket) { result in
            Task { @MainActor in
                switch result {
                case .success(let translated):
                    if recordInHistory {
                        self.appendHistory(
                            sourceText: trimmed,
                            translatedText: translated,
                            sourceCode: dir.sourceCode,
                            targetCode: dir.targetCode
                        )
                    }
                    completion(.success((translated, dir.sourceCode, dir.targetCode)))
                case .failure(let err):
                    completion(.failure(err))
                }
            }
        }
        return ticket
    }

    public func clearHistory() {
        recentHistory.removeAll()
        saveHistoryToDisk()
    }

    public func deleteHistory(_ entry: TranslationHistoryEntry) {
        recentHistory.removeAll { $0.id == entry.id }
        saveHistoryToDisk()
    }

    private func appendHistory(sourceText: String, translatedText: String, sourceCode: String, targetCode: String) {
        let trimmedSrc = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDst = translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSrc.isEmpty, !trimmedDst.isEmpty else { return }

        if recentHistory.first?.sourceText == trimmedSrc && recentHistory.first?.targetCode == targetCode {
            return
        }
        recentHistory.removeAll { $0.sourceText == trimmedSrc && $0.targetCode == targetCode }
        let entry = TranslationHistoryEntry(
            sourceText: trimmedSrc,
            translatedText: trimmedDst,
            sourceCode: sourceCode,
            targetCode: targetCode,
            timestamp: Date()
        )
        recentHistory.insert(entry, at: 0)
        if recentHistory.count > Self.maxHistoryCount {
            recentHistory.removeLast(recentHistory.count - Self.maxHistoryCount)
        }
        saveHistoryToDisk()
    }

    private func loadHistoryFromDisk() {
        guard let decoded = HistoryStore.shared.decode([TranslationHistoryEntry].self, from: historyURL) else { return }
        recentHistory = Array(decoded.prefix(Self.maxHistoryCount))
        if !HistoryStore.isSealed(at: historyURL) { saveHistoryToDisk() }
    }

    private func saveHistoryToDisk() {
        let snapshot = recentHistory
        let url = historyURL
        historySaveQueue.async {
            if let data = try? JSONEncoder().encode(snapshot) { try? HistoryStore.shared.write(data, to: url) }
        }
    }

    public func shutdown() {
        debounceTask?.cancel()
        copyFeedbackTask?.cancel()
        cancelOfflineInstall()
        worker.stop()
        historySaveQueue.sync {}
    }

    /// Ignores the answer to the current request and drops it if the model has not started on it.
    private func abandonRequest() {
        requestToken += 1
        activeTicket?.cancel()
        activeTicket = nil
    }

    /// An answer that is still on its way must not appear under an empty field.
    private func resetForEmptySource() {
        abandonRequest()
        translatedText = ""
        detectedLanguageCode = nil
        errorMessage = nil
        isTranslating = false
    }

    private var resolvedSourceLanguage: TranslationLanguage {
        guard sourceLanguage == .auto else { return sourceLanguage }
        if let det = detectedLanguageCode, let lang = TranslationLanguage.find(code: det), lang != .auto { return lang }
        return targetLanguage.alternative()
    }

    /// False for a source language that the model cannot write in.
    public var canSwapLanguages: Bool { TranslationLanguage.targets.contains(resolvedSourceLanguage) }

    public func swapLanguages() {
        let resolvedSource = resolvedSourceLanguage
        guard TranslationLanguage.targets.contains(resolvedSource) else { return }
        let prevTarget = TranslationLanguage.find(code: effectiveTargetCode) ?? targetLanguage
        let prevOutput = translatedText.trimmingCharacters(in: .whitespacesAndNewlines)

        suppressAutoTranslate = true
        sourceLanguage = prevTarget
        targetLanguage = resolvedSource
        effectiveTargetCode = resolvedSource.code
        if !prevOutput.isEmpty {
            sourceText = prevOutput
        }
        suppressAutoTranslate = false
        translateImmediately()
    }

    public func pasteFromClipboard() {
        if let text = NSPasteboard.general.string(forType: .string), !text.isEmpty {
            suppressAutoTranslate = true
            sourceText = text
            suppressAutoTranslate = false
            translateImmediately()
        }
    }

    public func copyTranslation() {
        let trimmed = translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(trimmed, forType: .string)
        copiedFeedback = true
        copyFeedbackTask?.cancel()
        copyFeedbackTask = Task {
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            self.copiedFeedback = false
        }
    }

    /// macOS has no voice for some languages, such as Persian or Estonian.
    public var canSpeakTranslation: Bool {
        if let known = spokenLanguages[effectiveTargetCode] { return known }
        let known = Self.voice(for: effectiveTargetCode) != nil
        spokenLanguages[effectiveTargetCode] = known
        return known
    }

    static func voice(for code: String) -> AVSpeechSynthesisVoice? {
        func base(_ code: String) -> Substring { code.prefix { $0 != "-" } }
        let tag = ["fr": "fr-FR", "no": "nb-NO"][code] ?? code
        // For an unknown language macOS offers a voice of the same region, which reads nonsense.
        guard let voice = AVSpeechSynthesisVoice(language: tag), base(voice.language) == base(tag) else { return nil }
        return voice
    }

    public func speakTranslation() {
        let trimmed = translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
            return
        }
        guard let voice = Self.voice(for: effectiveTargetCode) else { return }
        let utterance = AVSpeechUtterance(string: trimmed)
        utterance.voice = voice
        synthesizer.speak(utterance)
    }

    public func clear() {
        debounceTask?.cancel()
        suppressAutoTranslate = true
        sourceText = ""
        suppressAutoTranslate = false
        resetForEmptySource()
    }

    public func restoreHistory(_ entry: TranslationHistoryEntry) {
        debounceTask?.cancel()
        abandonRequest()
        suppressAutoTranslate = true
        if let src = TranslationLanguage.find(code: entry.sourceCode) {
            sourceLanguage = src
        }
        if let dst = TranslationLanguage.find(code: entry.targetCode), dst != .auto {
            targetLanguage = dst
        }
        sourceText = entry.sourceText
        suppressAutoTranslate = false
        translatedText = entry.translatedText
        effectiveTargetCode = entry.targetCode
        detectedLanguageCode = entry.sourceCode
        errorMessage = nil
        isTranslating = false
    }

    public func translateImmediately() {
        debounceTask?.cancel()
        let text = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            resetForEmptySource()
            return
        }
        runTranslation(text: text)
    }

    private func scheduleDebouncedTranslation() {
        debounceTask?.cancel()
        let text = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            resetForEmptySource()
            return
        }
        debounceTask = Task {
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled else { return }
            self.runTranslation(text: text)
        }
    }

    private func runTranslation(text: String) {
        abandonRequest()
        let token = requestToken
        let ticket = TranslationTicket()
        activeTicket = ticket
        let dir = TranslatorLogic.resolveDirection(
            text: text,
            selectedSource: sourceLanguage,
            selectedTarget: targetLanguage
        )
        effectiveTargetCode = dir.targetCode
        detectedLanguageCode = dir.detectedCode
        isTranslating = true
        errorMessage = nil

        worker.translate(text: text, src: dir.sourceCode, dst: dir.targetCode, ticket: ticket) { result in
            Task { @MainActor in
                guard self.requestToken == token else { return }
                self.isTranslating = false
                switch result {
                case .success(let translated):
                    self.translatedText = translated
                    self.errorMessage = nil
                    self.appendHistory(
                        sourceText: text,
                        translatedText: translated,
                        sourceCode: self.sourceLanguage == .auto ? dir.sourceCode : self.sourceLanguage.code,
                        targetCode: dir.targetCode
                    )
                case .failure(let err):
                    self.errorMessage = err.localizedDescription
                }
            }
        }
    }
}
