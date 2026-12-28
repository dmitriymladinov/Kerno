import Foundation
import os

/// English source text of a label. Interpolated values become {1}, {2}…, so one key in
/// Resources/Localization/<language>.lproj/Localizable.strings covers every value.
public struct Phrase: ExpressibleByStringInterpolation, Sendable {
    let key: String
    let values: [String]

    init(key: String) {
        self.key = key
        values = []
    }

    public init(stringLiteral value: String) { self.init(key: value) }

    public init(stringInterpolation: StringInterpolation) {
        key = stringInterpolation.key
        values = stringInterpolation.values
    }

    public struct StringInterpolation: StringInterpolationProtocol {
        var key = ""
        var values = [String]()

        public init(literalCapacity: Int, interpolationCount: Int) { key.reserveCapacity(literalCapacity + interpolationCount * 3) }
        public mutating func appendLiteral(_ literal: String) { key += literal }
        public mutating func appendInterpolation<T>(_ value: T) {
            values.append(String(describing: value))
            key += "{\(values.count)}"
        }
    }

    func text(in table: [String: String]) -> String {
        Self.fill(table[key] ?? key, values)
    }

    /// Goes through the template once, so a file name that contains "{2}" stays as it is.
    static func fill(_ template: String, _ values: [String]) -> String {
        guard !values.isEmpty else { return template }
        var out = ""
        var rest = template[...]
        while let open = rest.firstIndex(of: "{") {
            out += rest[..<open]
            let tail = rest[open...]
            if let close = tail.firstIndex(of: "}"),
               let number = Int(tail[tail.index(after: open)..<close]), values.indices.contains(number - 1) {
                out += values[number - 1]
                rest = tail[tail.index(after: close)...]
            } else {
                out += "{"
                rest = tail.dropFirst()
            }
        }
        return out + rest
    }
}

public enum AppStrings {
    /// Russian and English live in the code, the rest in Resources/Localization. English comes
    /// first: it is used when none of the system languages is in the list.
    public static let languages = ["en", "ru", "de", "es", "fr", "hi", "ja", "ko", "pt-BR", "zh-Hans"]

    private struct State: Sendable {
        var signature: [String]
        var language: String
        var locale: Locale
        var table: [String: String]
    }

    private static let state = OSAllocatedUnfairLock(
        initialState: makeState(preferences: Locale.preferredLanguages, resources: Bundle.main.resourceURL)
    )

    public static var language: String { state.withLock { $0.language } }
    /// The language of the interface with the region of the system, for numbers and dates.
    public static var locale: Locale { state.withLock { $0.locale } }
    public static var isRussian: Bool { language == "ru" }

    /// Follows the language order from System Settings, including a choice made for Kerno only.
    static func bestLanguage(for preferences: [String]) -> String {
        Bundle.preferredLocalizations(from: languages, forPreferences: preferences).first ?? languages[0]
    }

    /// Re-reads the system language. Returns true when the visible text has to be rebuilt.
    @discardableResult
    static func refresh(preferences: [String] = Locale.preferredLanguages,
                        resources: URL? = Bundle.main.resourceURL) -> Bool {
        guard state.withLock({ $0.signature }) != signature(preferences) else { return false }
        let next = makeState(preferences: preferences, resources: resources)
        return state.withLock { current in
            let changed = current.language != next.language || current.locale != next.locale
            current = next
            return changed
        }
    }

    private static func signature(_ preferences: [String]) -> [String] {
        preferences + [Locale.current.identifier]
    }

    private static func makeState(preferences: [String], resources: URL?) -> State {
        let language = bestLanguage(for: preferences)
        var parts = Locale.Components(locale: .current)
        let own = Locale.Language.Components(identifier: language)
        parts.languageComponents.languageCode = own.languageCode
        parts.languageComponents.script = own.script
        let file = resources?.appendingPathComponent("\(language).lproj/Localizable.strings")
        let table = file.flatMap { try? NSDictionary(contentsOf: $0, error: ()) } as? [String: String]
        return State(signature: signature(preferences), language: language, locale: Locale(components: parts), table: table ?? [:])
    }

    public static func t(_ ru: String, _ en: Phrase) -> String {
        let (language, table) = state.withLock { ($0.language, $0.table) }
        return language == "ru" ? ru : en.text(in: table)
    }

    // MARK: - Counted nouns

    static func items(_ count: Int) -> String {
        counted(count, ru: ("объект", "объекта", "объектов"), one: "\(count) item", many: "\(count) items")
    }

    static func cacheFolders(_ count: Int) -> String {
        counted(count, ru: ("папка кэша", "папки кэша", "папок кэша"), one: "\(count) cache folder", many: "\(count) cache folders")
    }

    private static func counted(_ count: Int, ru: (String, String, String), one: Phrase, many: Phrase) -> String {
        let tens = count % 100, units = count % 10
        let noun = (11...14).contains(tens) ? ru.2 : units == 1 ? ru.0 : (2...4).contains(units) ? ru.1 : ru.2
        // French and Portuguese also use the singular for zero.
        let single = count == 1 || (count == 0 && ["fr", "pt-BR"].contains(language))
        return t("\(count) \(noun)", single ? one : many)
    }

    // MARK: - Numbers

    public static func formatBytes(_ bytes: Int64) -> String { bytesText(bytes, .file) }

    public static func formatMemoryBytes(_ bytes: Int64) -> String { bytesText(bytes, .memory) }

    // ByteCountFormatter keeps the language the app was started with; this one follows ours.
    private static func bytesText(_ bytes: Int64, _ style: ByteCountFormatStyle.Style) -> String {
        max(0, bytes).formatted(.byteCount(style: style, spellsOutZero: false).locale(locale))
            .replacingOccurrences(of: "кБ", with: "КБ")
            .replacingOccurrences(of: "kB", with: "KB")
    }

    public static func formatRate(_ bytesPerSecond: Double) -> String {
        let clamped = max(0, bytesPerSecond)
        func text(_ format: String, _ value: Double, _ unit: String) -> String {
            String(format: format, locale: locale, value) + " " + unit
        }
        if clamped < 1024 {
            return text("%.0f", clamped, t("Б/с", "B/s"))
        } else if clamped < 1024 * 1024 {
            return text("%.0f", clamped / 1024.0, t("КБ/с", "KB/s"))
        } else if clamped < 1024 * 1024 * 1024 {
            return text("%.1f", clamped / (1024.0 * 1024.0), t("МБ/с", "MB/s"))
        } else {
            return text("%.2f", clamped / (1024.0 * 1024.0 * 1024.0), t("ГБ/с", "GB/s"))
        }
    }

    public static func formatUptime(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let days = total / 86400
        let hours = (total % 86400) / 3600
        let minutes = (total % 3600) / 60
        if days > 0 {
            return t("\(days) д \(hours) ч", "\(days)d \(hours)h")
        }
        if hours > 0 {
            return t("\(hours) ч \(minutes) мин", "\(hours)h \(minutes)m")
        }
        return t("\(minutes) мин", "\(minutes)m")
    }
}
