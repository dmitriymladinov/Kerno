import Foundation
import NaturalLanguage

/// Finds the language of a text on the Mac itself: by the alphabet, by telling letters and words,
/// and with the recognizer built into macOS. It only answers with one of the supported codes.
enum LanguageDetector {
    /// Alphabets that belong to a single supported language.
    private static let ownAlphabets: [(code: String, range: ClosedRange<UInt32>)] = [
        ("el", 0x0370...0x03FF), ("he", 0x0590...0x05FF), ("bn", 0x0980...0x09FF), ("pa", 0x0A00...0x0A7F),
        ("gu", 0x0A80...0x0AFF), ("ta", 0x0B80...0x0BFF), ("te", 0x0C00...0x0C7F), ("kn", 0x0C80...0x0CFF),
        ("ml", 0x0D00...0x0D7F), ("th", 0x0E00...0x0E7F)
    ]

    static func detect(_ text: String, supported: Set<String>) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var cyrillic = 0, latin = 0, kana = 0, han = 0, hangul = 0, devanagari = 0, arabic = 0
        var own = [String: Int]()
        for scalar in trimmed.unicodeScalars {
            switch scalar.value {
            case 0x41...0x5A, 0x61...0x7A, 0xC0...0x24F, 0x1E00...0x1EFF: latin += 1
            case 0x0400...0x04FF: cyrillic += 1
            case 0x0900...0x097F: devanagari += 1
            case 0x0600...0x06FF, 0x0750...0x077F, 0xFB50...0xFDFF, 0xFE70...0xFEFC: arabic += 1
            case 0x3041...0x30FF, 0xFF66...0xFF9D: kana += 1
            case 0x3400...0x4DBF, 0x4E00...0x9FFF: han += 1
            case 0x1100...0x11FF, 0x3130...0x318F, 0xAC00...0xD7AF: hangul += 1
            case 0x0370...0x0DFF, 0x0E00...0x0E7F:
                if let code = ownAlphabets.first(where: { $0.range.contains(scalar.value) })?.code, supported.contains(code) {
                    own[code, default: 0] += 1
                }
            default: break
            }
        }
        if !supported.contains("ar") { arabic = 0 }
        // One East Asian character says as much as several letters, so an app name
        // in Latin letters does not outweigh the sentence around it.
        let scripts = [("ru", cyrillic), ("hi", devanagari), ("ar", arabic), ("ko", hangul * 4), ("cjk", (kana + han) * 4)]
            + own.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        if let script = scripts.max(by: { $0.1 < $1.1 }), script.1 > latin {
            switch script.0 {
            case "cjk":
                if kana > 0 { return "ja" }
                return guesses(trimmed, [.simplifiedChinese, .traditionalChinese, .japanese]).first?.language == .japanese ? "ja" : "zh-Hans"
            case "ru": return cyrillicLanguage(trimmed, supported)
            case "ar": return arabicLanguage(trimmed, supported)
            case "hi": return devanagariLanguage(trimmed, supported)
            default: return script.0
            }
        }
        guard latin > 0 else { return "ru" }
        return latinLanguage(trimmed, supported)
    }

    // MARK: - Shared alphabets

    /// Common Ukrainian words without the letters "і", "ї", "є" and "ґ" that Russian and Bulgarian do not have.
    private static let ukrainianWords: Set<String> = [
        "що", "це", "цей", "щоб", "якщо", "дуже", "але", "або", "вже", "як", "був",
        "дякую", "добрий", "доброго", "ранку", "вона", "вони", "воно", "його", "чому", "зараз",
        "можна", "лише", "навколо", "ласка", "цього", "цьому"
    ]

    private static func cyrillicLanguage(_ text: String, _ supported: Set<String>) -> String {
        guard supported.contains("uk") else { return "ru" }
        let letters = Set(text.lowercased())
        if !letters.isDisjoint(with: "ђјљњћџ") { return "sr" }
        if !letters.isDisjoint(with: "іїєґ") { return "uk" }
        if !letters.isDisjoint(with: "ыэё") { return "ru" }
        let words = text.lowercased().split { !$0.isLetter }.map(String.init)
        if !ukrainianWords.isDisjoint(with: words) { return "uk" }
        // Longer Ukrainian texts have the letters or words above, so only Bulgarian is left to tell apart.
        // In Bulgarian "ъ" is a vowel; in Russian it stands only before "е", "ё", "ю" and "я".
        if text.range(of: "ъ(?![еёюя])", options: [.regularExpression, .caseInsensitive]) != nil { return "bg" }
        // Many short words are the same in both; Russian is the usual one.
        guard let best = guesses(text, [.russian, .bulgarian]).first, best.language == .bulgarian,
              best.value > (words.count < 4 ? 0.97 : 0.9) else { return "ru" }
        return "bg"
    }

    private static func arabicLanguage(_ text: String, _ supported: Set<String>) -> String {
        let letters = Set(text.unicodeScalars.map(\.value))
        if !letters.isDisjoint(with: [0x0679, 0x0688, 0x0691, 0x06BA, 0x06D2, 0x06C1, 0x06BE]) { return "ur" }
        // macOS never answers Persian here, but Arabic does not have these letters.
        if !letters.isDisjoint(with: [0x067E, 0x0686, 0x0698, 0x06A9, 0x06AF, 0x06CC]) {
            let words = Set(text.components(separatedBy: CharacterSet.letters.union(.nonBaseCharacters).inverted))
            return words.isDisjoint(with: ["کا", "کو", "کیا", "اور", "آپ"]) ? "fa" : "ur"
        }
        return "ar"
    }

    private static func devanagariLanguage(_ text: String, _ supported: Set<String>) -> String {
        guard supported.contains("mr") else { return "hi" }
        guard let best = guesses(text, [.hindi, .marathi]).first, best.language == .marathi, best.value > 0.9 else { return "hi" }
        return "mr"
    }

    // MARK: - Latin alphabet

    /// Among the first eleven languages these letters exist only in Romanian.
    private static let romanianLetters = CharacterSet(charactersIn: "ășțşţĂȘȚŞŢ")
    /// Turkish has "ş" and Vietnamese has "ă", so with them only these stay Romanian.
    private static let onlyRomanianLetters = CharacterSet(charactersIn: "șțţȘȚŢ")
    /// Common unambiguous Romanian words often typed without diacritics on standard keyboards.
    private static let romanianWords: Set<String> = [
        "salut", "buna", "multumesc", "mersi", "revedere", "dimineata", "seara", "noapte",
        "scuze", "bine", "foarte", "acasa", "pentru", "despre", "acum", "aici", "acolo",
        "unde", "cand", "cum", "faci", "rog", "frumos", "azi", "maine", "ieri", "prieten",
        "munca", "timp", "ziua", "nimic", "ceva", "toate", "doar", "daca", "poate", "trebuie"
    ]

    private static let firstLatin: [NLLanguage] = [.english, .romanian, .german, .spanish, .french, .portuguese]
    private static let moreLatin: [NLLanguage] = [
        .italian, .dutch, .polish, .czech, .slovak, .croatian, .hungarian, .swedish, .danish, .norwegian,
        .finnish, .icelandic, .catalan, .turkish, .vietnamese, .indonesian
    ]

    private static func latinLanguage(_ text: String, _ supported: Set<String>) -> String {
        let more = supported.contains("pl")
        if text.rangeOfCharacter(from: more ? onlyRomanianLetters : romanianLetters) != nil { return "ro" }

        let words = text.lowercased().components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }
        // Single-word or short Romanian phrases typed without diacritics (e.g. "salut", "ce faci", "multumesc")
        if !words.isEmpty && words.count <= 6 {
            let hits = words.filter { romanianWords.contains($0) }.count
            if hits > 0 && hits * 2 >= words.count { return "ro" }
        }

        if more {
            let found = guesses(text, firstLatin + moreLatin)
            let best = found.first
            // A sure guess of a widespread language needs more proof against it.
            let sure = best.map { firstLatin.contains($0.language) && $0.value > 0.9 } ?? false
            if let code = languageByWords(words, minimumShare: sure ? 0.35 : 0.18) { return code }
            // Neighbours such as Danish and Norwegian share the score, so it counts for all of them together.
            let score = found.filter { moreLatin.contains($0.language) }.reduce(0) { $0 + $1.value }
            if let best, moreLatin.contains(best.language),
               score > (words.count < 3 ? 0.9 : words.count < 6 ? 0.75 : 0.6) {
                if best.language == .danish || best.language == .norwegian { return danishOrNorwegian(words, best.language) }
                return best.language.rawValue
            }
        }

        let found = guesses(text, firstLatin)
        guard let best = found.first else { return "en" }
        // A word like "table" or "message" exists in several languages; English is the usual one.
        if best.value < 0.6, found.first(where: { $0.language == .english })?.value ?? 0 > 0.1 { return "en" }
        return best.language == .portuguese ? "pt-BR" : best.language.rawValue
    }

    /// The two are written almost alike, but these common words differ.
    private static func danishOrNorwegian(_ words: [String], _ guess: NLLanguage) -> String {
        let danish = words.filter { danishWords.contains($0) }.count
        let norwegian = words.filter { norwegianWords.contains($0) }.count
        if danish != norwegian { return danish > norwegian ? "da" : "no" }
        return guess == .danish ? "da" : "no"
    }

    private static let danishWords: Set<String> = [
        "af", "mig", "dig", "sig", "hvad", "nej", "efter", "noget", "nogle", "meget", "bliver", "blev", "uden", "mellem",
        "ud", "op", "nu", "tak", "godmorgen", "godaften", "goddag", "havde", "mere", "lige"
    ]
    private static let norwegianWords: Set<String> = [
        "av", "meg", "deg", "seg", "hva", "nei", "etter", "noe", "noen", "mye", "veldig", "blir", "ble", "uten", "mellom",
        "ut", "opp", "nå", "takk", "hadde", "mer"
    ]

    private struct WordList {
        let code: String
        /// Letters that no other supported language has.
        let letters: Set<Character>
        let prefixes: [String]
        let words: Set<String>
        /// Written without any marks above or below the letters.
        var plainLetters: Bool { ["sw", "zu", "fil-PH"].contains(code) }
    }

    /// macOS does not recognize these languages and takes them for their neighbours,
    /// so they are found by their own letters and most common words.
    private static let unrecognized: [WordList] = [
        WordList(code: "lv", letters: Set("āēīļķņģ"), prefixes: [], words: [
            "ir", "un", "ar", "par", "vai", "bet", "jūs", "labdien", "sveiki", "paldies", "lūdzu", "tas", "bija", "uz",
            "kā", "tā", "lai", "viņš", "mēs", "nav", "arī", "viņa", "pēc", "tikai", "tāpēc", "gan", "jā", "viņi", "tomēr",
            "savu", "līdz", "tika", "ļoti", "tās", "viņu", "pie", "vēl", "šī", "daudz", "visu", "gadā", "labi", "būtu",
            "pret", "mūsu", "tagad", "mani", "būs", "vairāk", "šeit", "esmu", "nekā", "viens", "varētu", "iespējams",
            "būt", "kāpēc", "kuru", "šajā", "viņam", "viņiem", "šodien", "kaut", "tev", "laikā", "kuras", "nebija",
            "izmantojot", "šķiet", "šīs", "teica", "vienkārši", "protams", "vien", "domāju", "manu", "atpakaļ", "cilvēki",
            "kopš", "patiešām", "gandrīz", "kurš", "vienmēr", "parasti", "kādu", "jūsu", "nedaudz", "laiku", "cilvēku",
            "joprojām", "viņus", "gadu", "starp"
        ]),
        WordList(code: "lt", letters: Set("ėųį"), prefixes: [], words: [
            "ir", "kad", "tai", "bet", "mes", "jūs", "už", "labas", "ačiū", "prašau", "tik", "dar", "kas", "jau", "į",
            "iš", "yra", "buvo", "kaip", "taip", "jis", "savo", "kai", "aš", "mano", "nuo", "dėl", "jie", "nes", "apie",
            "tačiau", "ką", "vis", "nors", "daugiau", "jų", "gali", "dabar", "jei", "jį", "čia", "turi", "būti", "prieš",
            "ant", "todėl", "prie", "būtų", "reikia", "gerai", "labai", "daug", "mūsų", "juos", "kurie", "tiesiog", "bus",
            "kuris", "metų", "arba", "kol", "atrodo", "nėra", "kurį", "mane", "šiandien", "tikrai", "turiu", "šį", "teigė",
            "kodėl", "štai", "šiuo", "galbūt", "kitų", "kuriuos", "jūsų", "vieną", "naudoti", "viskas", "tavo", "mus",
            "jeigu", "tą", "šiek", "kiek", "atsakė", "pagal", "vieno", "žinoma", "greitai", "taigi", "ši", "pradėjo",
            "laiko"
        ]),
        WordList(code: "et", letters: Set(""), prefixes: [], words: [
            "ja", "ei", "et", "kui", "ma", "on", "ka", "olen", "aitäh", "palun", "nende", "teie", "meil", "sa", "mu",
            "see", "oma", "mis", "aga", "seda", "selle", "siis", "nii", "mida", "ning", "välja", "tema", "minu", "kes",
            "ära", "kuidas", "nagu", "kõik", "või", "olid", "jaoks", "üle", "tagasi", "väga", "seega", "lihtsalt", "olnud",
            "üks", "nüüd", "mul", "ainult", "meie", "kuid", "ütles", "pärast", "mitte", "oleks", "siin", "olema", "neid",
            "pole", "midagi", "isegi", "aastal", "mille", "jah", "mulle", "täna", "teha", "palju", "sellest", "enne",
            "hea", "kunagi", "võib", "rohkem", "natuke", "mõned", "sest", "sisse", "juba", "eest", "maha", "kohta",
            "aasta", "selles", "kaks", "vastu", "poole", "miks", "muidugi", "saab", "oled", "üles", "kõige", "uuesti",
            "iga", "praegu", "kogu", "tere", "kokku", "keegi", "samuti", "aega", "siiski", "peab", "läbi", "aastat"
        ]),
        WordList(code: "sl", letters: Set(""), prefixes: [], words: [
            "je", "za", "bi", "ti", "ni", "sem", "kako", "med", "od", "do",
            "in", "ki", "pa", "so", "ko", "smo", "ter", "prosim", "dober", "jaz", "mi",
            "sta", "kjer", "kje", "kot", "vendar", "še", "lahko", "tudi", "bo", "jih", "nekaj", "kar",
            "bil", "vse", "če", "kaj", "več", "vedno", "ker", "tega", "saj", "zdaj", "bomo", "bolj", "torej", "zaradi",
            "prav", "tukaj", "nisem", "bodo", "nazaj", "vsi", "zelo", "medtem", "stran", "naj", "veliko", "danes", "glede",
            "zakaj", "skoraj", "časa", "seveda", "mogoče", "takoj", "hitro", "verjetno", "ampak", "brez", "preprosto",
            "koli", "delo", "preden", "vsaj", "čeprav", "popolnoma", "nikoli", "mar", "skupaj", "dolgo", "eno", "morda",
            "leto", "približno", "sploh", "gre", "svojo", "všeč", "začel", "dovolj", "vseh", "začela", "veš", "naprej",
            "trenutno", "čez", "niso", "storiti", "uspelo", "ljudje", "uporabi", "morem", "preveč", "imel"
        ]),
        WordList(code: "sw", letters: Set(""), prefixes: [], words: [
            "na", "ni", "la", "asante", "habari", "karibu", "tafadhali", "mimi", "wewe", "yeye", "sisi", "wao", "ambao",
            "sana", "ya", "wa", "kwa", "kuwa", "kwenye", "katika", "cha", "hivyo", "lakini", "kama", "zaidi", "hii",
            "kwamba", "vya", "yake", "hilo", "kutoka", "sasa", "pia", "sababu", "watu", "hiyo", "hata", "mwaka", "mara",
            "hali", "sehemu", "muda", "kila", "yangu", "kuhusu", "baada", "kazi", "kutumia", "wakati", "ambayo", "kisha",
            "siku", "huku", "kwanza", "ndiyo", "kawaida", "miaka", "wangu", "chini", "juu", "ikiwa", "kweli", "wake",
            "huo", "bado", "hivi", "hadi", "kufanya", "hapa", "kidogo", "hili", "alikuwa", "ilikuwa", "hicho", "kiwango",
            "kubwa", "kabisa", "alisema", "jambo", "fulani", "jinsi", "yao", "mmoja", "huu", "nini", "kitu", "vizuri",
            "hatua", "leo", "tofauti", "tena", "maisha", "mwisho", "nyingi", "tayari", "mtu", "pamoja", "bora", "nguvu"
        ]),
        WordList(code: "fil-PH", letters: Set(""), prefixes: [], words: [
            "sa", "na", "ko", "ako", "ikaw", "kami", "din", "lang", "salamat", "kumusta", "magandang", "opo", "ang", "ng",
            "mga", "ay", "ito", "hindi", "isang", "kung", "mo", "nang", "iyon", "lahat", "mula", "aking", "niya", "noong",
            "habang", "siya", "pag", "sila", "kong", "nito", "dahil", "kaya", "kanyang", "ngayon", "bagay", "ilang",
            "dito", "nila", "kailangan", "walang", "tao", "rin", "pang", "taon", "araw", "itong", "kanilang", "naman",
            "oo", "akong", "nasa", "tayo", "natin", "bagong", "gusto", "gamit", "akin", "lamang", "nag", "alam", "bago",
            "maraming", "dalawang", "kaniyang", "kapag", "tungkol", "mayroon", "saan", "kahit", "ibang", "namin", "loob",
            "paano", "talagang", "maaaring", "buong", "ngunit", "taong", "doon", "kasama", "sinabi", "tulad", "buhay",
            "ngayong", "sarili", "ayon", "siyang", "hanggang", "panahon", "maging", "kaysa", "bahagi", "pagkatapos"
        ]),
        WordList(code: "zu", letters: Set(""), prefixes: ["uku", "ngo", "nga", "ngi", "kwe", "ama", "izi", "isi", "aba", "umu", "nge", "kwa", "oku"], words: [
            "uma", "ngiyabonga", "sawubona", "unjani", "ngicela", "namhlanje", "le", "lo", "la", "nje", "futhi", "ukuthi",
            "kodwa", "kakhulu", "njengoba", "noma", "kanye", "lapho", "ukuba", "ngakho", "ukuze", "lokho", "manje",
            "lokhu", "isikhathi", "ku", "abantu", "ngo", "yebo", "yami", "ngokushesha", "ngemva", "yini", "kancane",
            "zonke", "izinto", "indawo", "ngenxa", "yonke", "kufanele", "ngaphandle", "lapha", "konke", "ngisho",
            "kuphela", "indlela", "kwe", "kusho", "ngicabanga", "ngoba", "phakathi", "empeleni", "cishe", "wonke",
            "kusukela", "kube", "ngempela", "ngaphambi", "phansi", "kahle", "amabili", "ngokuthi", "wami", "wabe",
            "umuntu", "wakhe", "ngayo", "namuhla", "bese", "kanjani", "khona", "eside", "endaweni", "ngendlela", "enye",
            "kungani", "kungenzeka", "mhlawumbe", "ngaphansi", "eziningi", "amandla", "bonke", "uyazi", "umsebenzi",
            "kuya", "kabusha", "ngonyaka", "ukwenza", "kokuba", "ezingu", "ngokuvamile", "kwami", "ingabe", "nge",
            "kusuka", "kanti"
        ])
    ]

    /// Croatian shares many words with Slovenian, but Slovenian has none of these.
    private static let croatianWords: Set<String> = [
        "i", "u", "su", "što", "koji", "koja", "koje", "kao", "ili", "nije", "će", "bio", "ako", "sve"
    ]

    private static func languageByWords(_ words: [String], minimumShare: Double) -> String? {
        guard !words.isEmpty else { return nil }
        let hasMarks = words.contains { $0.contains { !$0.isASCII && $0 != "ñ" } }
        var best: (code: String, hits: Int, sure: Bool)?
        for list in unrecognized {
            if list.plainLetters, hasMarks { continue }
            if list.code == "sl", !croatianWords.isDisjoint(with: words) { continue }
            var hits = 0, sure = false
            for word in words {
                if !list.letters.isDisjoint(with: word) { hits += 1; sure = true }
                else if list.words.contains(word) || (word.count > 5 && list.prefixes.contains(where: word.hasPrefix)) { hits += 1 }
            }
            if hits > best?.hits ?? 0 { best = (list.code, hits, sure) }
        }
        guard let best else { return nil }
        if best.sure { return best.code }
        // One matching word is enough only when there is hardly any other text.
        if words.count <= 3 { return best.hits * 2 > words.count && words.joined().count >= 4 ? best.code : nil }
        return best.hits >= 2 && Double(best.hits) / Double(words.count) >= minimumShare ? best.code : nil
    }

    // MARK: - macOS recognizer

    private static func guesses(_ text: String, _ languages: [NLLanguage]) -> [(language: NLLanguage, value: Double)] {
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = languages
        recognizer.processString(text)
        return recognizer.languageHypotheses(withMaximum: languages.count)
            .map { (language: $0.key, value: $0.value) }.sorted { $0.value > $1.value }
    }
}
