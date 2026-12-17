import AVFoundation
import CoreServices
import Foundation
import NaturalLanguage

// MARK: - 单词本数据

struct VocabItem: Identifiable, Hashable {
    var key: String
    var word: String
    var phonetic: String?
    var brief: String?
    var definition: String?
    var note: String
    var due: Date
    var interval: Double
    var reps: Int
    var lapses: Int
    var mastered: Bool
    var createdAt: Date
    var sourceCount: Int
    var channels: Set<String>
    var kinds: Set<String>
    var id: String { key }

    var isNew: Bool { reps == 0 && lapses == 0 }
    var isDue: Bool { !mastered && due <= Date() }
    var entry: Lexicon.Entry? { definition.flatMap(Lexicon.parse) }
}

extension VocabItem {
    static func reviewQueue(_ items: [VocabItem], limit: Int) -> [VocabItem] {
        let due = items.filter(\.isDue)
        let old = due.filter { !$0.isNew }.sorted { $0.due < $1.due }
        let fresh = due.filter(\.isNew).sorted { $0.createdAt < $1.createdAt }
        return Array((old + fresh).prefix(limit))
    }
}

struct VocabSource: Identifiable, Hashable {
    enum Kind: String, CaseIterable {
        case text, answer, question, dictation, manual
        var label: String {
            switch self {
            case .text: return "原文"
            case .answer: return "答案词"
            case .question: return "题目"
            case .dictation: return "听写漏词"
            case .manual: return "手动添加"
            }
        }
        var symbol: String {
            switch self {
            case .text: return "text.quote"
            case .answer: return "key.fill"
            case .question: return "questionmark.bubble"
            case .dictation: return "waveform"
            case .manual: return "pencil"
            }
        }
    }

    var id: Int64
    var key: String
    var form: String
    var unitId: String
    var channel: String
    var title: String
    var part: String
    var qNumber: String
    var sentenceIndex: Int
    var sentence: String
    var kind: Kind
    var audioStart: Double?
    var audioEnd: Double?
    var at: Date
}

/// 从做题界面收集一个词时带上的上下文
struct VocabCapture {
    var text: String
    var sentence: String?
    var unitId: String = ""
    var channel: String = ""
    var title: String = ""
    var part: String = ""
    var qNumber: String = ""
    var sentenceIndex: Int = -1
    var kind: VocabSource.Kind = .text
    var audioStart: Double?
    var audioEnd: Double?
}

/// 收词后的提示内容
struct VocabAdded: Identifiable, Equatable {
    let id = UUID()
    var key: String
    var word: String
    var phonetic: String?
    var brief: String?
    var isNew: Bool
    var sourceId: Int64?
    /// 哪个界面收的词，只在那个界面弹提示
    var scope = ""
    var undoable: Bool { !key.isEmpty }
}

// MARK: - 离线词典（系统词典，默认是牛津英汉）

enum Lexicon {
    struct Entry: Hashable {
        var headword: String
        var phonetic: String?
        var raw: String
        var blocks: [Block]
        var brief: String
    }

    struct Block: Hashable {
        var pos: String
        var senses: [Sense]
    }

    struct Sense: Hashable {
        var label: String?
        var gloss: String
        var examples: [Example]
    }

    struct Example: Hashable {
        var en: String
        var zh: String
    }

    private static var cache: [String: String?] = [:]
    private static let lock = NSLock()

    /// 系统词典的原始释义文本
    static func raw(_ term: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        if let hit = cache[term] { return hit }
        let ns = term as NSString
        let text = DCSCopyTextDefinition(nil, term as CFString, CFRangeMake(0, ns.length))?.takeRetainedValue() as String?
        cache[term] = text
        return text
    }

    /// 查词：跟随 “→ leaf” 这类变形指引
    static func lookup(_ term: String) -> Entry? {
        var t = term
        for _ in 0..<3 {
            guard let r = raw(t), let e = parse(r) else { return nil }
            if e.blocks.isEmpty, let target = crossRef(r), target.lowercased() != t.lowercased() {
                t = target
                continue
            }
            return e
        }
        return nil
    }

    private static func crossRef(_ raw: String) -> String? {
        guard let r = raw.range(of: "→ ") else { return nil }
        var target = String(raw[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        target = target.replacingOccurrences(of: #"\s+[A-Z]$"#, with: "", options: .regularExpression)
        target = target.replacingOccurrences(of: #"\s*\d+$"#, with: "", options: .regularExpression)
        return target.isEmpty ? nil : target
    }

    private static let posNames: [(String, String)] = [
        ("transitive and intransitive verb", "v."), ("transitive verb", "vt."), ("intransitive verb", "vi."),
        ("phrasal verb", "phr."), ("modal verb", "v."), ("auxiliary verb", "aux."), ("verb", "v."),
        ("plural noun", "n."), ("proper noun", "n."), ("noun", "n."),
        ("adjective", "adj."), ("adverb", "adv."), ("preposition", "prep."), ("conjunction", "conj."),
        ("pronoun", "pron."), ("exclamation", "int."), ("abbreviation", "abbr."), ("determiner", "det."),
        ("prefix", "pref."), ("suffix", "suf."), ("numeral", "num."),
    ]

    static func parse(_ raw: String) -> Entry? {
        let pieces = raw.components(separatedBy: " | ")
        guard let head = pieces.first?.trimmingCharacters(in: .whitespaces), !head.isEmpty else { return nil }
        let headword = head.replacingOccurrences(of: #"\s+\d+$"#, with: "", options: .regularExpression)
        var phonetic: String?
        var body = raw
        if pieces.count >= 3 {
            phonetic = britishPhonetic(pieces[1])
            // 正文里还会夹着 “plural analyses | əˈnælɪsiːz |” 这样的音标段，奇数段是音标
            body = pieces[2...].enumerated().filter { $0.offset % 2 == 0 }.map(\.element).joined(separator: " ")
        } else if pieces.count == 2 {
            body = pieces[1]
        }
        body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        var blocks: [Block] = []
        if body.rangeOfCharacter(from: .han) != nil {
            for chunk in split(body, pattern: #"(?:^|\s)[A-H]\.\s"#) {
                var rest = chunk.trimmingCharacters(in: .whitespaces)
                var pos = ""
                for (name, abbr) in posNames where rest.lowercased().hasPrefix(name) {
                    pos = abbr
                    rest = String(rest.dropFirst(name.count)).trimmingCharacters(in: .whitespaces)
                    break
                }
                var senses: [Sense] = []
                for s in split(rest, pattern: #"[\x{2460}-\x{2473}]"#) {
                    if let sense = parseSense(s) { senses.append(sense) }
                }
                if !senses.isEmpty { blocks.append(Block(pos: pos, senses: senses)) }
            }
        }
        return Entry(headword: headword, phonetic: phonetic, raw: raw, blocks: blocks, brief: brief(blocks))
    }

    private static func britishPhonetic(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespaces)
        if let r = t.range(of: #"BrE\s+([^,|]+?)(?:,\s*AmE|$)"#, options: .regularExpression) {
            let v = t[r].replacingOccurrences(of: "BrE", with: "")
                .replacingOccurrences(of: #",\s*AmE$"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ",")))
            return v.isEmpty ? nil : "/\(v)/"
        }
        return t.isEmpty ? nil : "/\(t)/"
    }

    private static func parseSense(_ s: String) -> Sense? {
        let parts = s.components(separatedBy: "▸").map { $0.trimmingCharacters(in: .whitespaces) }
        guard var gloss = parts.first.map(stripPinyin) else { return nil }
        var label: String?
        // 开头的英文说明，如 “(instil, pervade)”“Cooking”“uncountable”
        if let r = gloss.range(of: #"^[^\p{Han}«‹“]+"#, options: .regularExpression) {
            let l = gloss[r].trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ";")))
            if !l.isEmpty, gloss[r.upperBound...].contains(where: \.isHan) {
                label = l.trimmingCharacters(in: CharacterSet(charactersIn: "()"))
                gloss = String(gloss[r.upperBound...])
            }
        }
        gloss = gloss.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ";")))
        let examples: [Example] = parts.dropFirst().compactMap { ex in
            let e = stripPinyin(ex).trimmingCharacters(in: .whitespaces)
            guard !e.isEmpty else { return nil }
            if let i = e.firstIndex(where: { $0.isHan || $0 == "“" }) {
                return Example(en: e[..<i].trimmingCharacters(in: .whitespaces), zh: e[i...].trimmingCharacters(in: .whitespaces))
            }
            return Example(en: e, zh: "")
        }
        if examples.isEmpty && !gloss.contains(where: \.isHan) && !gloss.contains("=") { return nil }
        return Sense(label: label, gloss: gloss, examples: examples)
    }

    /// 列表里显示的一行简释，如 “vt. 使充满；浸泡”
    private static func brief(_ blocks: [Block]) -> String {
        var out: [String] = []
        var seen = Set<String>()
        for b in blocks.prefix(3) {
            var items: [String] = []
            for s in b.senses {
                for g in s.gloss.components(separatedBy: CharacterSet(charactersIn: ";；")) {
                    let zh = hanOnly(g)
                    if !zh.isEmpty, seen.insert(zh).inserted { items.append(zh) }
                }
                if items.count >= 4 { break }
            }
            if !items.isEmpty { out.append((b.pos.isEmpty ? "" : b.pos + " ") + items.prefix(4).joined(separator: "；")) }
        }
        // 释义只在例句里出现（如专有名词）时，取第一句例句的中文
        if out.isEmpty, let zh = blocks.first?.senses.first?.examples.first(where: { !$0.zh.isEmpty })?.zh {
            out.append(zh)
        }
        return out.joined(separator: "  ")
    }

    private static func hanOnly(_ s: String) -> String {
        var t = s.replacingOccurrences(of: #"«[^»]*»|‹[^›]*›|\([^)]*\)|\[[^\]]*\]?"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"[A-Za-z][A-Za-z'’\- ]*"#, with: "", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespaces.union(.punctuationCharacters).union(.symbols))
    }

    private static let toneMarks = Set("āáǎàēéěèīíǐìōóǒòūúǔùǖǘǚǜĀÁǍÀĒÉĚÈĪÍǏÌŌÓǑÒŪÚǓÙ")

    /// 去掉汉字后面的拼音（如 “使充满 shǐ chōngmǎn”）
    static func stripPinyin(_ s: String) -> String {
        guard let re = try? NSRegularExpression(pattern: #"(?<=[\p{Han}…”）])((?:\s+[A-Za-z\x{00C0}-\x{024F}…'’]+)+)"#) else { return s }
        let ns = s as NSString
        var out = s
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)).reversed() {
            let run = ns.substring(with: m.range(at: 1))
            if run.contains(where: { toneMarks.contains($0) }), let r = Range(m.range(at: 1), in: out) {
                out.removeSubrange(r)
            }
        }
        return out
    }

    private static func split(_ s: String, pattern: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [s] }
        let ns = s as NSString
        var out: [String] = []
        var last = 0
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out.append(ns.substring(with: NSRange(location: last, length: m.range.location - last)))
            last = m.range.location + m.range.length
        }
        out.append(ns.substring(from: last))
        return out.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    // MARK: 词形归并

    typealias Resolved = (key: String, word: String, entry: Entry?)
    private struct ResolvedBox { let value: Resolved? }
    private static var resolveCache: [String: ResolvedBox] = [:]
    private static var entryCache: [String: Entry?] = [:]
    private static let memoLock = NSLock()

    /// 把选中的文字整理成词条：单词取原形（结合所在句子判断词性），短语保持原样。结果按（文字，句子）缓存。
    static func resolve(_ selection: String, sentence: String?) -> Resolved? {
        let memoKey = selection + "\u{1}" + (sentence ?? "")
        memoLock.lock()
        if let hit = resolveCache[memoKey] { memoLock.unlock(); return hit.value }
        memoLock.unlock()
        let r = computeResolve(selection, sentence: sentence)
        memoLock.lock()
        if resolveCache.count > 4000 { resolveCache.removeAll(keepingCapacity: true) }
        resolveCache[memoKey] = ResolvedBox(value: r)
        memoLock.unlock()
        return r
    }

    private static func computeResolve(_ selection: String, sentence: String?) -> Resolved? {
        let t = clean(selection)
        guard !t.isEmpty, t.count <= 60, t.rangeOfCharacter(from: .letters) != nil else { return nil }
        let words = t.split(separator: " ")
        guard words.count <= 6 else { return nil }
        if words.count == 1 {
            var candidates = [t]
            if t.first?.isUppercase == true { candidates.append(t.lowercased()) }
            for c in candidates {
                if let e = cachedLookup(c) { return (key(e.headword), e.headword, e) }
            }
            // 词典里直接查不到时才取原形（NLTagger 比较慢）
            if !t.contains("-"), !t.contains("'"), let l = lemma(of: t, in: sentence) {
                if let e = cachedLookup(l) { return (key(e.headword), e.headword, e) }
                return (key(l), l, nil)
            }
            let w = candidates.last ?? t
            return (key(w), w, nil)
        }
        if let e = cachedLookup(t), e.headword.lowercased() == t.lowercased() {
            return (key(e.headword), e.headword, e)
        }
        return (key(t), t, nil)
    }

    /// lookup 的结果缓存（词条解析也有开销）
    static func cachedLookup(_ term: String) -> Entry? {
        memoLock.lock()
        if let hit = entryCache[term] { memoLock.unlock(); return hit }
        memoLock.unlock()
        let e = lookup(term)
        memoLock.lock()
        entryCache[term] = e
        memoLock.unlock()
        return e
    }

    private static let stopWords: Set<String> = ["a", "an", "the", "to", "of", "in", "on", "at", "for", "with", "by", "into",
                                                 "up", "out", "off", "over", "from", "and", "or", "be", "is", "are", "as", "it"]

    /// 短语在系统词典里没有独立词条时，去各个实词的词条例句里找，如 account 词条下的 “to take sth into account”
    static func phraseGloss(_ phrase: String) -> Example? {
        let words = clean(phrase).lowercased().split(separator: " ").map(String.init)
        guard words.count > 1 else { return nil }
        let filler = #"(?:\s+(?:sth|sb|sth/sb|sb/sth|one's|oneself|sth's|sb's))?"#
        let body = words.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: filler + #"\s+"#)
        guard let re = try? NSRegularExpression(pattern: #"\b"# + body + #"\b"#, options: [.caseInsensitive]) else { return nil }
        let content = words.filter { !stopWords.contains($0) }.sorted { $0.count > $1.count }
        for w in content {
            let base = lookup(w)
            for b in base?.blocks ?? [] {
                for sense in b.senses {
                    for ex in sense.examples where !ex.zh.isEmpty {
                        let ns = ex.en as NSString
                        if re.firstMatch(in: ex.en, range: NSRange(location: 0, length: ns.length)) != nil { return ex }
                    }
                }
            }
        }
        return nil
    }

    static func key(_ w: String) -> String {
        w.lowercased().replacingOccurrences(of: "’", with: "'")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func clean(_ s: String) -> String {
        let t = s.replacingOccurrences(of: "’", with: "'")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return t.trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.symbols).union(.whitespaces)
            .subtracting(CharacterSet(charactersIn: "-")))
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    static func lemma(of word: String, in sentence: String?) -> String? {
        let text = sentence?.isEmpty == false ? sentence! : word
        let tagger = NLTagger(tagSchemes: [.lemma])
        tagger.string = text
        var at = text.startIndex
        if let r = text.range(of: #"\b"# + NSRegularExpression.escapedPattern(for: word) + #"\b"#,
                              options: [.regularExpression, .caseInsensitive]) {
            at = r.lowerBound
        } else if text != word {
            return lemma(of: word, in: nil)
        }
        let (tag, _) = tagger.tag(at: at, unit: .word, scheme: .lemma)
        guard let l = tag?.rawValue, !l.isEmpty, l.lowercased() != word.lowercased() else { return nil }
        return l
    }
}

private extension Character {
    var isHan: Bool { unicodeScalars.contains { CharacterSet.han.contains($0) } }
}

private extension CharacterSet {
    static let han = CharacterSet(charactersIn: UnicodeScalar(0x4E00)!...UnicodeScalar(0x9FFF)!)
        .union(CharacterSet(charactersIn: UnicodeScalar(0x3400)!...UnicodeScalar(0x4DBF)!))
}

// MARK: - 朗读

final class Speaker {
    static let shared = Speaker()
    private let synth = AVSpeechSynthesizer()

    /// 拼写练习的朗读语速（设置里可调）
    static var practiceRate: Double {
        let v = UserDefaults.standard.double(forKey: "spellRate")
        return v > 0 ? v : 0.45
    }

    func say(_ text: String, rate: Float = 0.45) {
        // 调试截图时（-cdMute YES）不出声
        if UserDefaults.standard.bool(forKey: "cdMute") { return }
        synth.stopSpeaking(at: .immediate)
        let u = AVSpeechUtterance(string: text)
        u.voice = AVSpeechSynthesisVoice(language: "en-GB")
        u.rate = rate
        synth.speak(u)
    }

    /// 用 SSML 朗读（逐个读字母）；系统不接受这段 SSML 时读纯文本
    func say(ssml body: String, fallback: String, rate: Double) {
        if UserDefaults.standard.bool(forKey: "cdMute") { return }
        synth.stopSpeaking(at: .immediate)
        let u: AVSpeechUtterance
        if let s = AVSpeechUtterance(ssmlRepresentation: SSML.document(body, rate: rate)) {
            u = s
        } else {
            u = AVSpeechUtterance(string: fallback)
            u.rate = Float(rate)
        }
        u.voice = AVSpeechSynthesisVoice(language: "en-GB")
        synth.speak(u)
    }

    func stop() { synth.stopSpeaking(at: .immediate) }
}
