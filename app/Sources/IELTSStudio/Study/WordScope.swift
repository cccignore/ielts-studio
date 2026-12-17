import Foundation

/// 每日背词的范围。默认只背真题原文里反复出现的词，不背整本词库。
enum WordScope: String, CaseIterable, Identifiable {
    case frequent, withBasic, all

    var id: String { rawValue }
    var title: String {
        switch self {
        case .frequent: return "真题高频"
        case .withBasic: return "真题高频 + 基础词"
        case .all: return "全部内置词"
        }
    }
    var detail: String {
        switch self {
        case .frequent:
            return "在 \(Self.minUnits) 篇及以上听力原文或阅读文章里出现的词，加上听力答案里出现过的词，不含基础词。"
        case .withBasic: return "真题高频词，再加上同样高频的基础词。"
        case .all: return "内置的全部雅思词汇，按词库顺序学。"
        }
    }

    static let key = "wordScope"
    static var current: WordScope {
        UserDefaults.standard.string(forKey: key).flatMap(WordScope.init) ?? .frequent
    }

    /// 至少在这么多篇原文里出现才算高频
    static let minUnits = 4

    struct Freq: Equatable {
        var units = 0
        var answers = 0
        var score: Int { units + 2 * answers }
    }

    static func isBasic(_ item: StudyWord) -> Bool { item.topic == "基础常用" }

    /// 词库里有些词条只是另一个词的复数，统计时归到单数，背词时不单独出现
    static func isPluralEntry(_ item: StudyWord) -> Bool {
        item.meaning.hasPrefix("pl.") || item.meaning.contains("（复数）")
    }

    /// 原文里的词形到词库词条：原形、英美另一种拼法、常见的复数和动词变化
    struct Lookup {
        private var forms: [String: String] = [:]

        init(_ bank: WordBank) {
            for item in bank.entries where !WordScope.isPluralEntry(item) {
                forms[item.word] = item.word
                if !item.alternate.isEmpty, forms[item.alternate] == nil { forms[item.alternate] = item.word }
            }
        }

        func headword(_ token: String) -> String? {
            if let w = forms[token] { return w }
            var candidates: [String] = []
            if token.hasSuffix("ies") { candidates.append(String(token.dropLast(3)) + "y") }
            if token.hasSuffix("es") { candidates.append(String(token.dropLast(2))) }
            if token.hasSuffix("s") { candidates.append(String(token.dropLast())) }
            if token.hasSuffix("ied") { candidates.append(String(token.dropLast(3)) + "y") }
            if token.hasSuffix("ed") { candidates += [String(token.dropLast(2)), String(token.dropLast())] }
            if token.hasSuffix("ing") { candidates += [String(token.dropLast(3)), String(token.dropLast(3)) + "e"] }
            if token.count > 4, token.hasSuffix("ed") || token.hasSuffix("ing") {
                let stem = token.hasSuffix("ed") ? token.dropLast(2) : token.dropLast(3)
                if stem.count > 2, let last = stem.last, stem.dropLast().last == last {
                    candidates.append(String(stem.dropLast()))
                }
            }
            for c in candidates where c.count > 1 {
                if let w = forms[c] { return w }
            }
            return nil
        }
    }

    static func tokens(_ text: String) -> [String] {
        let plain = text.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        return plain.lowercased().split { !($0.isASCII && $0.isLetter) }.map(String.init)
    }

    /// 每个词出现在几篇原文里、几道听力答案里
    static func count(units: [(unit: String, text: String)], answers: [String], bank: WordBank) -> [String: Freq] {
        let lookup = Lookup(bank)
        var out: [String: Freq] = [:]
        for u in units {
            for w in Set(tokens(u.text).compactMap(lookup.headword)) { out[w, default: Freq()].units += 1 }
        }
        for a in answers {
            for w in Set(tokens(a).compactMap(lookup.headword)) { out[w, default: Freq()].answers += 1 }
        }
        return out
    }

    /// 内置了例句和拆分提示的场景词，范围内先学这些
    static var curated: Set<String> { Set(WordFocus.guides.keys).union(WordExample.bundled.keys) }

    /// 按范围排好的新词顺序：first 里的词在前，其余按真题出现次数从多到少。
    /// 没有题库统计时用核心词，按词库顺序。
    static func pool(_ scope: WordScope, freq: [String: Freq]?, bank: WordBank, first: Set<String> = []) -> [String] {
        if scope == .all { return bank.entries.map(\.word) }
        let entries = bank.entries.filter { !isPluralEntry($0) && (scope == .withBasic || !isBasic($0)) }
        guard let freq, !freq.isEmpty else {
            return entries.filter { $0.topic != "拓展词汇" }.map(\.word)
        }
        let order = Dictionary(uniqueKeysWithValues: bank.entries.enumerated().map { ($1.word, $0) })
        return entries.compactMap { item -> (word: String, early: Bool, score: Int)? in
            guard let f = freq[item.word], f.units >= minUnits || f.answers > 0 else { return nil }
            return (item.word, first.contains(item.word), f.score)
        }
        .sorted { a, b in
            if a.early != b.early { return a.early }
            if a.early { return order[a.word, default: 0] < order[b.word, default: 0] }
            return a.score != b.score ? a.score > b.score : order[a.word, default: 0] < order[b.word, default: 0]
        }
        .map(\.word)
    }

    private static var cache: (token: String, freq: [String: Freq])?
    private static let lock = NSLock()

    static func cached(revision: Int) -> [String: Freq]? {
        lock.lock(); defer { lock.unlock() }
        guard let cache, cache.token == token(revision) else { return nil }
        return cache.freq
    }

    private static func token(_ revision: Int) -> String { "\(BankStore.fileIdentity() ?? "")-\(revision)" }

    /// 在后台读题库统计，结果按题库版本缓存。没有题库时返回 nil。
    static func frequencies(revision: Int, path: String = Paths.bankDB.path) async -> [String: Freq]? {
        if let hit = cached(revision: revision) { return hit }
        let worker = Task.detached(priority: .utility) { () -> [String: Freq]? in
            guard FileManager.default.fileExists(atPath: path),
                  let store = try? BankStore(readOnlyAt: path), store.isReady else { return nil }
            let units = store.articleTexts()
            guard !units.isEmpty else { return nil }
            let answers = store.answerRows(channel: "listening").map(\.answer)
            return count(units: units, answers: answers, bank: .shared)
        }
        guard let freq = await worker.value else { return nil }
        remember(freq, revision: revision)
        return freq
    }

    private static func remember(_ freq: [String: Freq], revision: Int) {
        lock.lock(); defer { lock.unlock() }
        cache = (token(revision), freq)
    }
}
