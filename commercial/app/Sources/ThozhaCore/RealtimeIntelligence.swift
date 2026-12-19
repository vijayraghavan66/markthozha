import Foundation

// Thozha Predictive Intelligence Engine (REALTIME_BROWSER_ARCHITECTURE.md §8).
// Design adapted from Freefall (MIT, github.com/walidboulanouar/freefall @67d3757):
// instant-command table + connector rejection (instant.py), change-gated frames
// (FrameGate.swift), exactly-once tool IDs (SeenCommands.swift). Swift reimplementation.

// MARK: - Canonical, language-independent actions

public enum CanonicalAction: Equatable, Hashable, Sendable {
    case scroll(ScrollDir), back, forward, reload, stop
    case nextTab, previousTab, newTab, closeTab, reopenTab
    case play, pause, mute, unmute
    case zoomIn, zoomOut, zoomReset
    case find(String)
    case selectAll

    public enum ScrollDir: String, Sendable { case up, down, top, bottom }

    /// Arguments for the existing `browser_control` executor — the single execution path.
    public var browserControlParams: [String: Any] {
        switch self {
        case .scroll(let d):
            switch d { case .top: return ["action": "scroll", "to": "top"]; case .bottom: return ["action": "scroll", "to": "bottom"]
            default: return ["action": "scroll", "direction": d.rawValue] }
        case .back: return ["action": "back"]
        case .forward: return ["action": "forward"]
        case .reload: return ["action": "reload"]
        case .stop: return ["action": "stop"]
        case .nextTab: return ["action": "next_tab"]
        case .previousTab: return ["action": "previous_tab"]
        case .newTab: return ["action": "new_tab"]
        case .closeTab: return ["action": "close_tab"]
        case .reopenTab: return ["action": "reopen_tab"]
        case .play: return ["action": "media", "op": "play"]
        case .pause: return ["action": "media", "op": "pause"]
        case .mute: return ["action": "media", "op": "mute"]
        case .unmute: return ["action": "media", "op": "unmute"]
        case .zoomIn: return ["action": "zoom", "direction": "in"]
        case .zoomOut: return ["action": "zoom", "direction": "out"]
        case .zoomReset: return ["action": "zoom", "direction": "reset"]
        case .find(let q): return ["action": "find", "text": q]
        case .selectAll: return ["action": "select_all"]
        }
    }

    /// Stable fingerprint used by the arbiter to dedupe local vs. model execution.
    public var fingerprint: String {
        let p = browserControlParams
        return Self.fingerprint(params: p)
    }

    public static func fingerprint(params p: [String: Any]) -> String {
        let action = (p["action"] as? String ?? "").lowercased()
        let keys = ["direction", "to", "op", "text", "keys", "url", "query", "tab", "id", "index", "value"]
        var parts = [action]
        for k in keys { if let v = p[k] { parts.append("\(k)=\(String(describing: v).lowercased())") } }
        // Scroll default direction is down.
        if action == "scroll", p["direction"] == nil, p["to"] == nil { parts.append("direction=down") }
        return parts.joined(separator: "|")
    }

    /// Safe to run without model reasoning: reversible, non-consequential, no data leaves the page.
    public var isSideEffectFree: Bool {
        switch self { case .closeTab: return false; default: return true }
    }
}

// MARK: - Unicode normalization + script/language detection

public enum TextNormalizer {
    /// NFKC, case-fold, strip diacritics on Latin only (keeps Indic matras intact), collapse punctuation/space.
    public static func normalize(_ s: String) -> String {
        var t = s.precomposedStringWithCompatibilityMapping.lowercased()
        if detectScript(t) == .latin { t = t.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil) }
        let scalars = t.unicodeScalars.map { u -> Character in
            if CharacterSet.punctuationCharacters.contains(u) || CharacterSet.symbols.contains(u) { return " " }
            // Keep combining marks (Indic vowel signs), letters, digits.
            return Character(u)
        }
        return String(scalars).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    public enum Script: String, Sendable { case latin, tamil, devanagari, telugu, malayalam, kannada, bengali, arabic, han, kana, hangul, cyrillic, other }

    public static func detectScript(_ s: String) -> Script {
        var counts: [Script: Int] = [:]
        for u in s.unicodeScalars where u.properties.isAlphabetic {
            let v = u.value
            let sc: Script
            switch v {
            case 0x41...0x24F: sc = .latin
            case 0x0B80...0x0BFF: sc = .tamil
            case 0x0900...0x097F: sc = .devanagari
            case 0x0C00...0x0C7F: sc = .telugu
            case 0x0D00...0x0D7F: sc = .malayalam
            case 0x0C80...0x0CFF: sc = .kannada
            case 0x0980...0x09FF: sc = .bengali
            case 0x0600...0x06FF, 0x0750...0x077F: sc = .arabic
            case 0x3040...0x30FF: sc = .kana
            case 0x4E00...0x9FFF: sc = .han
            case 0xAC00...0xD7AF, 0x1100...0x11FF: sc = .hangul
            case 0x0400...0x04FF: sc = .cyrillic
            default: sc = .other
            }
            counts[sc, default: 0] += 1
        }
        return counts.max(by: { $0.value < $1.value })?.key ?? .other
    }

    /// Best-effort BCP-47 guess from script (+ NaturalLanguage-free heuristics). Used only to label
    /// the user's current language for responses; never to restrict what is accepted.
    public static func languageHint(_ s: String) -> String? {
        switch detectScript(s) {
        case .tamil: return "ta"; case .devanagari: return "hi"; case .telugu: return "te"; case .malayalam: return "ml"
        case .kannada: return "kn"; case .bengali: return "bn"; case .arabic: return "ar"; case .han: return "zh"
        case .kana: return "ja"; case .hangul: return "ko"; case .cyrillic: return "ru"
        case .latin, .other: return nil
        }
    }

    public static func isRightToLeft(_ s: String) -> Bool { detectScript(s) == .arabic || s.unicodeScalars.contains { (0x0590...0x05FF).contains($0.value) } }
}

// MARK: - Multilingual reflex engine

/// Deterministic local command recognizer. Matches only whole utterances (after stripping polite
/// fillers) against an extensible multilingual table; anything compound or unknown returns nil
/// so Gemini reasons about it. Never executes — it only classifies.
public struct ReflexEngine: Sendable {
    public struct Match: Equatable, Sendable {
        public let action: CanonicalAction
        public let phrase: String
        public let language: String   // dictionary language tag of the matching phrase
    }

    /// language tag → canonical action → phrases (already normalized form).
    public typealias Dictionary = [String: [(CanonicalAction, [String])]]

    public private(set) var table: [String: (CanonicalAction, String)] = [:]
    public private(set) var fillers: Set<String>
    public private(set) var connectors: Set<String>

    public init(dictionary: Dictionary = ReflexEngine.builtIn, fillers: Set<String> = ReflexEngine.builtInFillers,
                connectors: Set<String> = ReflexEngine.builtInConnectors) {
        self.fillers = Set(fillers.map(TextNormalizer.normalize))
        self.connectors = Set(connectors.map(TextNormalizer.normalize))
        for (lang, rows) in dictionary { for (a, phrases) in rows { for p in phrases { table[TextNormalizer.normalize(p)] = (a, lang) } } }
    }

    /// Adds user/locale phrases at runtime (extensibility without code changes).
    public mutating func extend(language: String, action: CanonicalAction, phrases: [String]) {
        for p in phrases { table[TextNormalizer.normalize(p)] = (action, language) }
    }

    public func match(_ utterance: String) -> Match? {
        let n = TextNormalizer.normalize(utterance)
        guard !n.isEmpty, n.count <= 60 else { return nil }
        var words = n.split(separator: " ").map(String.init)
        // Strip leading/trailing fillers ("please", "thozha", "konjam", "bitte", "s'il te plaît").
        while let f = words.first, fillers.contains(f) { words.removeFirst() }
        while let l = words.last, fillers.contains(l) { words.removeLast() }
        let core = words.joined(separator: " ")
        // Exact lexicon commands may contain a preposition that also appears in the
        // connector set ("scroll to top", "go to next tab"). Preserve those exact
        // commands; reject connectors only when they extend beyond a known phrase.
        if let exact = exactMatch(core) { return exact }
        if words.contains(where: { connectors.contains($0) }) { return nil }
        return payloadMatch(core)
    }

    private func exactMatch(_ core: String) -> Match? {
        if let (a, lang) = table[core] { return Match(action: a, phrase: core, language: lang) }
        // Scripts without spaces (zh/ja): try exact match after removing all spaces.
        let compact = core.replacingOccurrences(of: " ", with: "")
        if compact != core, let (a, lang) = table[compact] { return Match(action: a, phrase: compact, language: lang) }
        return nil
    }

    private func payloadMatch(_ core: String) -> Match? {
        // "find X" families: prefix match, payload is the remainder.
        for p in ["find ", "search page for ", "page la thedu ", "suche nach "] where core.hasPrefix(p) {
            let q = String(core.dropFirst(p.count)).trimmingCharacters(in: .whitespaces)
            if !q.isEmpty, q.count <= 40 { return Match(action: .find(q), phrase: p, language: "mul") }
        }
        return nil
    }

    // MARK: Confidence-aware classification

    /// Result of classifying a whole utterance. Only `.command` with `.high` confidence may run locally.
    public enum Classification: Equatable, Sendable {
        public enum Confidence: String, Sendable { case high, medium }
        /// Unambiguous, whole-utterance local command.
        case command(Match, Confidence)
        /// Names an operation but omits a required argument ("scroll", "zoom", "switch tab" with no direction).
        /// Never guessed: the model asks one short question or uses context.
        case underspecified(verb: String)
        /// Multiple steps or a connector; route to the model.
        case compound
        /// Nothing locally known (open-ended, contextual reference, question): route to the model.
        case unknown
    }

    /// Verbs that are meaningless without a direction/argument. Bare forms are underspecified in any language.
    public static let underspecifiedVerbs: Set<String> = Set([
        "scroll", "scroll pannu", "zoom", "zoom pannu", "move", "go", "switch", "switch tab", "tab", "scroll karo", "desplazar", "defiler", "scrollen",
        "ஸ்க்ரோல்", "டேப்", "स्क्रॉल", "स्क्रॉल करो", "टैब", "スクロール", "滚动", "스크롤",
    ].map(TextNormalizer.normalize))

    /// Words that mark a self-correction; only the part after the last marker is the user's intent
    /// ("scroll down, no, up" → "up"; "keezha po illa mela po" → "mela po").
    public static let correctionMarkers: Set<String> = Set([
        "no", "nope", "actually", "sorry", "instead", "i mean", "illa", "illai", "venam", "vendam", "nahi", "nahin", "matlab",
        "இல்லை", "இல்ல", "வேண்டாம்", "नहीं", "मतलब", "non", "nein", "sino", "いや", "아니",
    ].map(TextNormalizer.normalize))

    /// Strips a leading self-correction: returns the text after the last correction marker, if any.
    public func afterCorrection(_ utterance: String) -> (text: String, corrected: Bool) {
        let words = TextNormalizer.normalize(utterance).split(separator: " ").map(String.init)
        var cut: Int?
        for i in words.indices {
            if Self.correctionMarkers.contains(words[i]) { cut = i + 1 }
            if i + 1 < words.count, Self.correctionMarkers.contains(words[i] + " " + words[i + 1]) { cut = i + 2 }
        }
        guard let cut, cut < words.count else { return (words.joined(separator: " "), false) }
        return (words[cut...].joined(separator: " "), true)
    }

    public func classify(_ utterance: String) -> Classification {
        let (text, corrected) = afterCorrection(utterance)
        var words = text.split(separator: " ").map(String.init)
        guard !words.isEmpty, text.count <= 60 else { return .unknown }
        while let f = words.first, fillers.contains(f) { words.removeFirst() }
        while let l = words.last, fillers.contains(l) { words.removeLast() }
        let core = words.joined(separator: " ")
        if Self.underspecifiedVerbs.contains(core) { return .underspecified(verb: core) }
        let hasConnector = words.contains(where: { connectors.contains($0) })
        guard let m = exactMatch(core) ?? (hasConnector ? nil : payloadMatch(core)) else {
            return hasConnector ? .compound : .unknown
        }
        // A one-word direction alone ("down", "up", "top") after a correction is still explicit; a bare
        // one-word phrase without a correction is accepted only if it is not the prefix of another command.
        if !corrected, hasConflictingContinuation(text, for: m.action) { return .underspecified(verb: core) }
        return .command(m, corrected || core.contains(" ") || !core.unicodeScalars.allSatisfy({ $0.isASCII }) ? .high : .medium)
    }

    /// An exact local phrase is not yet safe to commit when a known longer phrase
    /// beginning with the same words maps to a different action (e.g. "scroll" vs
    /// "scroll up", or "back" vs "back to top"). Let the transcript continue; if it
    /// remains only the ambiguous prefix, it falls back to the model instead of acting.
    func hasConflictingContinuation(_ utterance: String, for action: CanonicalAction) -> Bool {
        var words = TextNormalizer.normalize(utterance).split(separator: " ").map(String.init)
        while let first = words.first, fillers.contains(first) { words.removeFirst() }
        while let last = words.last, fillers.contains(last) { words.removeLast() }
        let phrase = words.joined(separator: " ")
        guard !phrase.isEmpty else { return false }
        let prefix = phrase + " "
        return table.contains { $0.key.hasPrefix(prefix) && $0.value.0 != action }
    }

    /// Whole-utterance "stop" in any built-in language. Latches the arbiter until the user speaks again.
    public static let stopPhrases: Set<String> = Set([
        "stop", "stop it", "stop everything", "cancel", "wait", "hold on", "nirutthu", "niruthu", "podhum", "pothum",
        "நிறுத்து", "போதும்", "ruko", "bas", "रुको", "बस", "para", "detente", "arrete", "stopp", "halt", "توقف", "停", "停止", "止めて", "멈춰",
    ].map(TextNormalizer.normalize))

    public func isStop(_ utterance: String) -> Bool {
        var w = TextNormalizer.normalize(utterance).split(separator: " ").map(String.init)
        while let f = w.first, fillers.contains(f) { w.removeFirst() }
        while let l = w.last, fillers.contains(l) { w.removeLast() }
        return Self.stopPhrases.contains(w.joined(separator: " "))
    }

    /// Whether a partial transcript could still become a reflex command (cheap prefix test).
    public func couldBecomeReflex(_ partial: String) -> Bool {
        let n = TextNormalizer.normalize(partial)
        guard !n.isEmpty, n.count <= 60 else { return false }
        if n.split(separator: " ").contains(where: { connectors.contains(String($0)) }) { return false }
        return table.keys.contains { $0.hasPrefix(n) || n.hasPrefix($0) }
    }

    public static let shared = ReflexEngine()

    public static let builtInConnectors: Set<String> = [
        "and", "or", "then", "after", "to", "with", "but", "also", "while",
        "appuram", "apram", "aprom", "piragu", "aparam", "aur", "phir", "fir", "tarvata", "pinne", "nantara", "ya", "பின்னர்",
        "et", "puis", "und", "dann", "y", "luego", "despues", "و", "然后", "和", "그리고", "それから",
        "அப்புறம்", "பிறகு", "மற்றும்", "அல்லது", "அழுத்தி", "திறந்து", "और", "फिर", "या",
    ]
    public static let builtInFillers: Set<String> = [
        "please", "pls", "thozha", "hey", "ok", "okay", "now", "just", "can you", "could you",
        "konjam", "konja", "da", "di", "pa", "ma", "seekiram", "zara", "jara", "thoda", "na", "ji", "bitte", "por favor", "stp", "svp",
        "கொஞ்சம்", "தோழா", "ज़रा", "जरा", "कृपया", "please", "請", "부탁해", "ください",
    ]

    /// Built-in starter dictionary. Language coverage here is *local* coverage only; the matrix in
    /// the architecture doc distinguishes provider-supported vs. locally-supported vs. tested.
    public static let builtIn: Dictionary = [
        "en": [
            (.scroll(.down), ["scroll down", "go down", "down", "page down", "move down"]),
            (.scroll(.up), ["scroll up", "go up", "up", "page up", "move up"]),
            (.scroll(.top), ["scroll to top", "go to top", "top", "back to top"]),
            (.scroll(.bottom), ["scroll to bottom", "go to bottom", "bottom"]),
            (.back, ["go back", "back", "previous page"]),
            (.forward, ["go forward", "forward", "next page"]),
            (.reload, ["reload", "refresh", "reload page", "refresh page", "reload the page", "refresh the page"]),
            (.stop, ["stop loading"]),
            (.nextTab, ["next tab", "go to next tab"]),
            (.previousTab, ["previous tab", "last tab", "go to previous tab"]),
            (.newTab, ["new tab", "open new tab", "open a new tab"]),
            (.closeTab, ["close tab", "close this tab", "close the tab"]),
            (.reopenTab, ["reopen tab", "reopen closed tab", "reopen the tab"]),
            (.play, ["play", "resume", "play video", "resume video", "play the video"]),
            (.pause, ["pause", "pause video", "pause the video"]),
            (.mute, ["mute", "mute video"]), (.unmute, ["unmute", "unmute video"]),
            (.zoomIn, ["zoom in", "bigger", "make it bigger"]), (.zoomOut, ["zoom out", "smaller", "make it smaller"]),
            (.zoomReset, ["reset zoom", "actual size"]),
            (.selectAll, ["select all"]),
        ],
        // Tanglish (romanized Tamil) and Tamil script.
        "ta": [
            (.scroll(.down), ["keezha po", "keela po", "kizhe po", "keezha", "keela", "scroll down pannu", "கீழ போ", "கீழே போ", "கீழே"]),
            (.scroll(.up), ["mela po", "mele po", "mela", "scroll up pannu", "மேல போ", "மேலே போ", "மேலே"]),
            (.back, ["pinnadi po", "pinnadi", "back po", "back pannu", "பின்னாடி போ", "பின்னாடி"]),
            (.forward, ["munnadi po", "munnadi", "முன்னாடி போ"]),
            (.reload, ["reload pannu", "refresh pannu", "திரும்ப ஏத்து"]),
            (.nextTab, ["adutha tab", "next tab ku po", "அடுத்த டேப்"]),
            (.previousTab, ["munthaya tab", "previous tab ku po", "முந்தைய டேப்"]),
            (.newTab, ["pudhu tab", "puthu tab", "new tab thora", "புது டேப்"]),
            (.closeTab, ["tab ah close pannu", "tab close pannu", "டேப் மூடு"]),
            (.play, ["play pannu", "odu", "ஓட்டு", "பிளே பண்ணு"]),
            (.pause, ["pause pannu", "niruthu", "நிறுத்து"]),
            (.zoomIn, ["perusa pannu", "zoom pannu", "பெருசா பண்ணு"]), (.zoomOut, ["chinnadha pannu", "சின்னதா பண்ணு"]),
        ],
        "hi": [
            (.scroll(.down), ["neeche jao", "niche jao", "neeche", "niche", "नीचे जाओ", "नीचे", "नीचे स्क्रॉल करो"]),
            (.scroll(.up), ["upar jao", "upar", "ऊपर जाओ", "ऊपर"]),
            (.back, ["peeche jao", "wapas jao", "पीछे जाओ", "वापस जाओ"]),
            (.forward, ["aage jao", "आगे जाओ"]),
            (.reload, ["refresh karo", "reload karo", "रिफ्रेश करो"]),
            (.nextTab, ["agla tab", "अगला टैब"]), (.previousTab, ["pichla tab", "पिछला टैब"]),
            (.newTab, ["naya tab", "नया टैब", "नया टैब खोलो"]), (.closeTab, ["tab band karo", "टैब बंद करो"]),
            (.play, ["chalao", "play karo", "चलाओ", "प्ले करो"]), (.pause, ["roko", "pause karo", "रोको", "पॉज़ करो", "पॉज करो"]),
        ],
        "te": [
            (.scroll(.down), ["kindiki vellu", "కిందికి వెళ్ళు", "కిందకు"]), (.scroll(.up), ["paiki vellu", "పైకి వెళ్ళు"]),
            (.back, ["venakki vellu", "వెనక్కి వెళ్ళు"]),
        ],
        "ml": [
            (.scroll(.down), ["thazhe po", "താഴെ പോ", "താഴേക്ക്"]), (.scroll(.up), ["mukalil po", "മുകളിൽ പോ"]),
            (.back, ["purakil po", "പുറകിലേക്ക്"]),
        ],
        "kn": [(.scroll(.down), ["kelage hogu", "ಕೆಳಗೆ ಹೋಗು"]), (.scroll(.up), ["mele hogu", "ಮೇಲೆ ಹೋಗು"]), (.back, ["hinde hogu", "ಹಿಂದೆ ಹೋಗು"])],
        "bn": [(.scroll(.down), ["niche jao", "নিচে যাও"]), (.scroll(.up), ["upore jao", "উপরে যাও"]), (.back, ["pichone jao", "পিছনে যাও"])],
        "mr": [(.scroll(.down), ["khali ja", "खाली जा"]), (.scroll(.up), ["var ja", "वर जा"]), (.back, ["mage ja", "मागे जा"])],
        "es": [
            (.scroll(.down), ["baja", "bajar", "desplazar hacia abajo", "abajo"]), (.scroll(.up), ["sube", "subir", "arriba"]),
            (.back, ["atras", "volver", "regresa"]), (.forward, ["adelante"]), (.reload, ["recargar", "actualizar"]),
            (.nextTab, ["siguiente pestana"]), (.previousTab, ["pestana anterior"]), (.newTab, ["nueva pestana"]),
            (.closeTab, ["cerrar pestana"]), (.play, ["reproducir"]), (.pause, ["pausa", "pausar"]),
        ],
        "fr": [
            (.scroll(.down), ["descends", "descendre", "defile vers le bas", "en bas"]), (.scroll(.up), ["monte", "monter", "en haut"]),
            (.back, ["retour", "reviens"]), (.forward, ["avance", "suivant"]), (.reload, ["recharger", "actualiser"]),
            (.nextTab, ["onglet suivant"]), (.previousTab, ["onglet precedent"]), (.newTab, ["nouvel onglet"]),
            (.closeTab, ["fermer l onglet", "ferme l onglet"]), (.play, ["lecture", "joue"]), (.pause, ["pause"]),
        ],
        "de": [
            (.scroll(.down), ["runter", "nach unten", "runterscrollen"]), (.scroll(.up), ["hoch", "nach oben"]),
            (.back, ["zuruck", "zurueck"]), (.forward, ["vorwarts", "weiter"]), (.reload, ["neu laden", "aktualisieren"]),
            (.nextTab, ["nachster tab"]), (.previousTab, ["vorheriger tab"]), (.newTab, ["neuer tab"]),
            (.closeTab, ["tab schliessen"]), (.play, ["abspielen"]), (.pause, ["anhalten"]),
        ],
        "ar": [
            (.scroll(.down), ["انزل", "للأسفل", "مرر للأسفل"]), (.scroll(.up), ["اصعد", "للأعلى"]),
            (.back, ["رجوع", "ارجع"]), (.reload, ["تحديث"]), (.newTab, ["علامة تبويب جديدة"]), (.pause, ["إيقاف مؤقت"]),
        ],
        "zh": [
            (.scroll(.down), ["向下滚动", "往下", "向下"]), (.scroll(.up), ["向上滚动", "往上", "向上"]),
            (.back, ["返回", "后退"]), (.forward, ["前进"]), (.reload, ["刷新"]), (.nextTab, ["下一个标签"]),
            (.newTab, ["新标签页"]), (.closeTab, ["关闭标签页"]), (.play, ["播放"]), (.pause, ["暂停"]),
        ],
        "ja": [
            (.scroll(.down), ["下にスクロール", "下へ"]), (.scroll(.up), ["上にスクロール", "上へ"]),
            (.back, ["戻る", "戻って"]), (.forward, ["進む"]), (.reload, ["再読み込み", "更新"]),
            (.newTab, ["新しいタブ"]), (.closeTab, ["タブを閉じる"]), (.play, ["再生"]), (.pause, ["一時停止"]),
        ],
        "ko": [
            (.scroll(.down), ["아래로", "아래로 스크롤"]), (.scroll(.up), ["위로", "위로 스크롤"]),
            (.back, ["뒤로", "뒤로 가기"]), (.forward, ["앞으로"]), (.reload, ["새로고침"]),
            (.newTab, ["새 탭"]), (.closeTab, ["탭 닫기"]), (.play, ["재생"]), (.pause, ["일시정지"]),
        ],
    ]
}

// MARK: - Predictor (partial transcripts → prepared, side-effect-free intent)

/// Tracks the in-progress utterance. Preparation is pure classification; execution only happens
/// when `confirm` is called after the transcript has been stable (end-of-speech proxy).
public final class IntentPredictor: @unchecked Sendable {
    public struct Prepared: Equatable, Sendable {
        public let match: ReflexEngine.Match
        public let transcript: String
        public let preparedAt: UInt64
    }
    private let lock = NSLock()
    private var engine: ReflexEngine
    private var transcript = ""
    private var lastUpdate: UInt64 = 0
    private var prepared: Prepared?
    private var consumed = false
    public private(set) var discardedPredictions = 0
    private var classification: ReflexEngine.Classification = .unknown
    /// Monotonic preparation generation. Any change of predicted intent, correction, reset or
    /// cancellation bumps it; preparation work tagged with an older generation must be discarded.
    private var generation: UInt64 = 0
    /// Medium-confidence (bare one-word) commands need a longer quiet window before they may run.
    public var mediumConfidenceExtraNanos: UInt64 = 300_000_000

    public init(engine: ReflexEngine = ReflexEngine()) { self.engine = engine }

    /// Feed an incremental transcript fragment. Returns the current prepared intent (if any).
    /// Classification is confidence-aware: underspecified ("scroll"), compound and unknown utterances
    /// never produce a prepared local command; self-corrections replace the earlier intent.
    @discardableResult public func append(_ fragment: String, now: UInt64 = DispatchTime.now().uptimeNanoseconds) -> Prepared? {
        lock.withLock {
            transcript += fragment; lastUpdate = now
            let c = engine.classify(transcript)
            let m: ReflexEngine.Match? = { if case .command(let m, _) = c { return m }; return nil }()
            if prepared?.match != m {
                if prepared != nil { discardedPredictions += 1 }
                generation &+= 1
            }
            classification = c
            prepared = m.map { Prepared(match: $0, transcript: transcript, preparedAt: now) }
            return prepared
        }
    }

    /// Current classification of the in-progress utterance (for routing and telemetry; never executes).
    public var currentClassification: ReflexEngine.Classification { lock.withLock { classification } }
    /// Current preparation generation (see `generation`).
    public var currentGeneration: UInt64 { lock.withLock { generation } }
    /// True when preparation started under `generation` is still for the user's current intent.
    public func isCurrent(_ gen: UInt64) -> Bool { lock.withLock { gen == generation && !consumed } }

    /// Returns the prepared intent once if the transcript has been quiet for `stableFor`.
    public func confirmIfStable(stableFor: UInt64 = 350_000_000, now: UInt64 = DispatchTime.now().uptimeNanoseconds) -> Prepared? {
        lock.withLock {
            guard !consumed, let p = prepared, case .command(_, let confidence) = classification else { return nil }
            let required = stableFor &+ (confidence == .medium ? mediumConfidenceExtraNanos : 0)
            guard now >= lastUpdate &+ required else { return nil }
            guard !engine.hasConflictingContinuation(transcript, for: p.match.action) else { return nil }
            consumed = true
            return p
        }
    }

    /// Whether the current turn was executed locally (so the model's duplicate must be suppressed).
    public var consumedThisTurn: Bool { lock.withLock { consumed } }
    public var currentTranscript: String { lock.withLock { transcript } }

    /// New user turn or barge-in: drop everything.
    public func reset() {
        lock.withLock {
            if prepared != nil, !consumed { discardedPredictions += 1 }
            transcript = ""; prepared = nil; consumed = false; lastUpdate = 0
            classification = .unknown; generation &+= 1
        }
    }
}

// MARK: - Shared intent & execution arbiter (exactly-once)

/// One gate in front of the browser executor for every source (reflex, Gemini, agents).
/// Enforces: tool-ID idempotency, cross-source canonical dedupe within a window, and a
/// global stop latch after an explicit "stop" until new user speech.
public final class ExecutionArbiter: @unchecked Sendable {
    public enum Source: String, Sendable { case reflex, model, agent, text }
    public enum Decision: Equatable, Sendable {
        case execute
        case duplicate(previousSource: String)   // already done by another source within window
        case replay                              // same tool ID seen; return cached result
        case stopped                             // stop latch active
    }

    private let lock = NSLock()
    private var seenIDs: [String: [String: String]] = [:]   // id → cached scalar result
    private var idOrder: [String] = []
    private var recent: [(fp: String, source: Source, at: UInt64)] = []
    private var stopLatched = false
    private let window: UInt64
    public private(set) var suppressedDuplicates = 0

    public init(windowNanos: UInt64 = 4_000_000_000) { window = windowNanos }

    public func decide(toolID: String?, fingerprint: String, source: Source,
                       now: UInt64 = DispatchTime.now().uptimeNanoseconds) -> Decision {
        lock.withLock {
            if let id = toolID, !id.isEmpty, seenIDs[id] != nil { return .replay }
            if stopLatched { return .stopped }
            recent.removeAll { now &- $0.at > window }
            if let prior = recent.first(where: { $0.fp == fingerprint && $0.source != source }) {
                suppressedDuplicates += 1
                if let id = toolID, !id.isEmpty { remember(id, ["status": "duplicate_suppressed"]) }
                return .duplicate(previousSource: prior.source.rawValue)
            }
            recent.append((fingerprint, source, now))
            if let id = toolID, !id.isEmpty { remember(id, ["status": "running"]) }
            return .execute
        }
    }

    public func record(toolID: String, status: String) { lock.withLock { remember(toolID, ["status": status]) } }
    public func cached(_ toolID: String) -> [String: String]? { lock.withLock { seenIDs[toolID] } }

    public func latchStop() { lock.withLock { stopLatched = true } }
    /// New user speech releases the latch (Freefall: refuse tool calls until the user speaks again).
    public func userSpoke() { lock.withLock { stopLatched = false } }
    public var isStopped: Bool { lock.withLock { stopLatched } }

    private func remember(_ id: String, _ v: [String: String]) {
        if seenIDs[id] == nil { idOrder.append(id) }
        seenIDs[id] = v
        if idOrder.count > 256 { seenIDs.removeValue(forKey: idOrder.removeFirst()) }
    }
}

// MARK: - Monotonic latency instrumentation

public final class LatencyTrace: @unchecked Sendable {
    public enum Stage: String, CaseIterable, Sendable {
        case transcriptFirst, transcriptStable, intentResolved, dispatch, browserEffect, verified,
             toolCallArrived, toolResponse, firstAudio, cancelRequested, cancelCompleted,
             // Production intelligence pipeline (privacy: timestamps only, never transcript or page text).
             speechEnd, finalIntent, preparationStarted, preparationReady, contextAcquired, semanticMatched,
             modelRouted, actionAcknowledged, cancelAcknowledged
    }
    public static let shared = LatencyTrace()
    private let lock = NSLock()
    private var turn: [Stage: UInt64] = [:]
    private var turnID = UUID().uuidString
    private var reportSequence: UInt64 = 0
    private var actionSequence: UInt64 = 0
    private var samples: [String: [Double]] = [:]   // "a→b" → ms

    public init() {}

    // Gemini Live exposes partial transcription but not a client-side VAD timestamp here.
    // Start the observable latency clock at the first transcript fragment; do not label it speech start.
    public func begin(now: UInt64 = DispatchTime.now().uptimeNanoseconds) {
        lock.withLock { turnID = UUID().uuidString; reportSequence = 0; actionSequence = 0; turn = [.transcriptFirst: now] }
    }

    /// Start an independent executable action span in the current voice turn so a second
    /// browser tool call cannot inherit the first call's dispatch/effect timestamps.
    public func beginAction() {
        lock.withLock {
            var inputMarks: [Stage: UInt64] = [:]
            for stage in [Stage.transcriptFirst, .speechEnd, .transcriptStable, .intentResolved, .finalIntent, .preparationStarted, .preparationReady] {
                if let stamp = turn[stage] { inputMarks[stage] = stamp }
            }
            turn = inputMarks
            actionSequence &+= 1
        }
    }
    public func mark(_ s: Stage, now: UInt64 = DispatchTime.now().uptimeNanoseconds) {
        lock.withLock {
            guard turn[s] == nil else { return }
            turn[s] = now
            for from in [Stage.transcriptFirst, .speechEnd, .transcriptStable, .intentResolved, .preparationStarted, .dispatch, .toolCallArrived, .cancelRequested] where from != s {
                if let t0 = turn[from], now >= t0 {
                    let key = "\(from.rawValue)→\(s.rawValue)"
                    samples[key, default: []].append(Double(now - t0) / 1e6)
                    if samples[key]!.count > 500 { samples[key]!.removeFirst() }
                }
            }
        }
    }

    public struct Summary: Sendable { public let key: String; public let count: Int; public let p50: Double; public let p95: Double; public let p99: Double; public let max: Double }

    public func summary() -> [Summary] {
        lock.withLock {
            samples.keys.sorted().compactMap { k in
                let v = samples[k]!.sorted(); guard !v.isEmpty else { return nil }
                func pct(_ p: Double) -> Double { v[min(v.count - 1, Int((Double(v.count - 1) * p).rounded()))] }
                return Summary(key: k, count: v.count, p50: pct(0.5), p95: pct(0.95), p99: pct(0.99), max: v.last!)
            }
        }
    }

    public func reportLine() -> String {
        let correlation = lock.withLock { () -> String in
            reportSequence &+= 1
            let marks = turn.sorted { $0.key.rawValue < $1.key.rawValue }
                .map { "\($0.key.rawValue):\($0.value)" }.joined(separator: ",")
            return "turn_id=\(turnID) action_seq=\(actionSequence) event_seq=\(reportSequence) stage_ns=\(marks)"
        }
        let summaries = summary().map {
            String(format: "%@ n=%d p50=%.0fms p95=%.0fms p99=%.0fms max=%.0fms", $0.key, $0.count, $0.p50, $0.p95, $0.p99, $0.max)
        }.joined(separator: "; ")
        return correlation + (summaries.isEmpty ? "" : " " + summaries)
    }
}

// MARK: - Visual budget around the vendored Freefall FrameGate

/// Wraps the vendored `FrameGate` (ThirdParty/FreefallFrameGate.swift) with a minimum interval and
/// a per-minute frame budget, so visual context to Gemini Live is change-gated and bounded.
public struct VisualFrameBudget: Sendable {
    public var minIntervalNanos: UInt64
    public var maxFramesPerMinute: Int
    private var sentTimes: [UInt64] = []
    private var lastSent: UInt64 = 0

    public init(minIntervalNanos: UInt64 = 1_000_000_000, maxFramesPerMinute: Int = 20) {
        self.minIntervalNanos = minIntervalNanos; self.maxFramesPerMinute = maxFramesPerMinute
    }

    /// `changed` comes from `FrameGate.feed(...) != nil`.
    public mutating func admit(changed: Bool, now: UInt64 = DispatchTime.now().uptimeNanoseconds) -> Bool {
        guard changed else { return false }
        guard lastSent == 0 || now &- lastSent >= minIntervalNanos else { return false }
        sentTimes.removeAll { now &- $0 >= 60_000_000_000 }
        guard sentTimes.count < maxFramesPerMinute else { return false }
        sentTimes.append(now); lastSent = now
        return true
    }
}

// MARK: - Provider budget (quota accounting, backoff, retry limits)

public final class ProviderBudget: @unchecked Sendable {
    public enum Consumer: String, Sendable { case live, agent, vision, planner }
    public static let shared = ProviderBudget()
    private let lock = NSLock()
    private var windowStart: UInt64 = 0
    private var used: [Consumer: Int] = [:]
    private var backoffUntil: UInt64 = 0
    private var consecutiveFailures = 0
    private var inflight: Set<String> = []
    public var perMinute: [Consumer: Int] = [.live: 120, .agent: 20, .vision: 30, .planner: 30]

    public init() {}

    public enum Verdict: Equatable, Sendable { case allow, backoff(seconds: Double), overBudget, duplicateInFlight }

    public func request(_ c: Consumer, key: String? = nil, now: UInt64 = DispatchTime.now().uptimeNanoseconds) -> Verdict {
        lock.withLock {
            if now < backoffUntil { return .backoff(seconds: Double(backoffUntil - now) / 1e9) }
            if now &- windowStart >= 60_000_000_000 { windowStart = now; used = [:] }
            if let k = key { if inflight.contains(k) { return .duplicateInFlight }; inflight.insert(k) }
            guard used[c, default: 0] < perMinute[c, default: 30] else { if let k = key { inflight.remove(k) }; return .overBudget }
            used[c, default: 0] += 1
            return .allow
        }
    }

    public func finish(key: String?, rateLimited: Bool = false, failed: Bool = false, now: UInt64 = DispatchTime.now().uptimeNanoseconds) {
        lock.withLock {
            if let k = key { inflight.remove(k) }
            if rateLimited || failed {
                consecutiveFailures += 1
                let secs = min(60.0, pow(2.0, Double(consecutiveFailures)) * (rateLimited ? 2 : 0.5))
                backoffUntil = now + UInt64(secs * 1e9)
            } else { consecutiveFailures = 0 }
        }
    }

    /// Retry policy: at most one retry, never for consequential actions.
    public static func mayRetry(attempt: Int, consequential: Bool) -> Bool { !consequential && attempt < 1 }
}
