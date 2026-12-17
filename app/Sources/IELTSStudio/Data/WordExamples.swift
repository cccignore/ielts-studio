import Foundation

enum WordSentenceSource: String, CaseIterable, Identifiable {
    case claude, agy, local
    var id: String { rawValue }
    var provider: TutorProvider? { TutorProvider(rawValue: rawValue) }
    var label: String { provider?.title ?? "仅本地" }
}

struct WordExample: Codable, Equatable {
    let word: String
    let sentence: String
    let answer: String
    let translation: String
    var source = "内置例句"
    var transformationLabel: String?

    static func tokens(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter }.map(String.init)
    }
    var fingerprint: String { Self.tokens(sentence).joined(separator: " ") }
    var blank: String { blank(showInitial: true) }
    func blank(showInitial: Bool) -> String {
        sentence.replacingOccurrences(of: "\\b\(NSRegularExpression.escapedPattern(for: answer))\\b",
            with: (showInitial ? String(answer.prefix(1)) : "") + "_______", options: [.regularExpression, .caseInsensitive])
    }

    private static let variants = ["enrolment": "enrollment", "urbanisation": "urbanization",
                                   "curricula": "curriculums", "biassed": "biased"]
    func accepts(_ input: String, item: StudyWord) -> Bool {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if item.accepts(answer) { return item.accepts(text) }
        if text == answer || Self.variants[answer] == text || Self.variants[text] == answer { return true }
        guard !item.alternate.isEmpty, let suffix = Self.ending(of: answer, root: item.word) else { return false }
        return Self.ending(of: text, root: item.alternate) == suffix
    }

    private static func ending(of form: String, root: String) -> String? {
        guard !root.isEmpty else { return nil }
        if form == root { return "" }
        let consonantY = root.hasSuffix("y") && root.count > 1 && !"aeiou".contains(root.dropLast().last!)
        if consonantY {
            let base = String(root.dropLast())
            if form == base + "ies" { return "s" }
            if form == base + "ied" { return "ed" }
        } else {
            let es = ["s", "x", "z", "ch", "sh"].contains(where: root.hasSuffix)
            if form == root + (es ? "es" : "s") { return "s" }
            if form == root + (root.hasSuffix("e") ? "d" : "ed") { return "ed" }
        }
        let stem = root.hasSuffix("e") && !root.hasSuffix("ee") ? String(root.dropLast()) : root
        if form == stem + "ing" { return "ing" }
        return nil
    }

    static func isFamilyMember(_ input: String, of item: StudyWord) -> Bool {
        let token = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !token.isEmpty else { return false }
        return ending(of: token, root: item.word) != nil || ending(of: token, root: item.alternate) != nil
            || families[item.word]?.contains(where: { $0.answer == token || variants[$0.answer] == token }) == true
    }

    func valid(for item: StudyWord) -> Bool {
        let words = Self.tokens(sentence)
        let matches = words.filter { Self.isFamilyMember($0, of: item) }
        return word == item.word && matches == [answer] && (6...32).contains(words.count)
            && sentence.count <= 210 && !sentence.contains("_") && !sentence.contains("\n")
            && !sentence.contains("://") && blank != sentence && translation.count <= 120
            && translation.range(of: #"\p{Han}"#, options: .regularExpression) != nil
    }

    func similar(to other: WordExample) -> Bool {
        if fingerprint == other.fingerprint { return true }
        let a = Set(Self.tokens(sentence)), b = Set(Self.tokens(other.sentence))
        return a.intersection(b).count * 5 >= max(1, min(a.count, b.count)) * 4
    }

    static let bundled = load("Examples")
    static let families = load("Families")

    private static func load(_ file: String) -> [String: [WordExample]] {
        let items = WordBank.resource(file).split(separator: "\n").compactMap { line -> WordExample? in
            let f = line.split(separator: "\t").map(String.init)
            guard f.count == (file == "Families" ? 5 : 4) else { return nil }
            return WordExample(word: f[0], sentence: f[2], answer: f[1], translation: f[3],
                               transformationLabel: file == "Families" ? f[4] : nil)
        }
        return Dictionary(grouping: items, by: \.word)
    }

    static func dictionary(_ item: StudyWord) -> [WordExample] {
        let examples = Lexicon.lookup(item.word)?.blocks.flatMap(\.senses).flatMap(\.examples) ?? []
        return examples.compactMap { sample in
            let entry = WordExample(word: item.word, sentence: sample.en, answer: item.word,
                                    translation: sample.zh, source: "系统词典")
            return entry.valid(for: item) ? entry : nil
        }
    }

    private struct Generated: Decodable {
        let word: String
        let sentence: String
        let answer: String
        let translation: String
    }

    static func parse(_ raw: String, requested: [StudyWord], provider: TutorProvider) -> [WordExample] {
        guard raw.utf8.count < 100_000, let a = raw.firstIndex(of: "["), let b = raw.lastIndex(of: "]"), a < b,
              let rows = try? JSONSerialization.jsonObject(with: Data(raw[a...b].utf8)) as? [[String: Any]]
        else { return [] }
        var result = [WordExample]()
        for row in rows.prefix(60) {
            guard let data = try? JSONSerialization.data(withJSONObject: row),
                  let e = try? JSONDecoder().decode(Generated.self, from: data),
                  let word = requested.first(where: { $0.word == e.word }) else { continue }
            let item = WordExample(word: e.word, sentence: e.sentence, answer: e.answer.lowercased(),
                                   translation: e.translation, source: provider.title)
            guard item.valid(for: word), !result.contains(where: { $0.similar(to: item) }) else { continue }
            result.append(item)
        }
        return result
    }
}

extension StudyStore {
    func cachedExamples(_ word: String, available: Bool = false) throws -> [WordExample] {
        guard let db else { throw SQLiteDB.DBError.open("无法读取例句") }
        let rows = try db.query("SELECT * FROM word_sentences WHERE word=? " +
            (available ? "AND used IS NULL " : "") + "ORDER BY rowid", [word])
        return rows.compactMap { row in
            guard let en = row.string("sentence"), let answer = row.string("answer"),
                  let zh = row.string("translation"), let source = row.string("source") else { return nil }
            return WordExample(word: word, sentence: en, answer: answer, translation: zh, source: source)
        }
    }

    @discardableResult
    func cacheExamples(_ examples: [WordExample]) throws -> Int {
        guard let db else { throw SQLiteDB.DBError.open("无法写入例句") }
        var added = 0
        for e in examples {
            guard let item = WordBank.shared.byWord[e.word], e.valid(for: item),
                  try !cachedExamples(e.word).contains(where: { e.similar(to: $0) }) else { continue }
            added += try db.execute("""
                INSERT OR IGNORE INTO word_sentences(fingerprint,word,sentence,answer,translation,source)
                VALUES (?,?,?,?,?,?)
                """, [e.fingerprint, e.word, e.sentence, e.answer, e.translation, e.source])
        }
        return added
    }

    func nextExample(_ item: StudyWord, form: Bool = false) throws -> WordExample? {
        if form {
            try cacheExamples(WordExample.families[item.word] ?? [])
            try cacheExamples((WordExample.bundled[item.word] ?? []).filter { !item.accepts($0.answer) })
            if let changed = try cachedExamples(item.word, available: true).first(where: { !item.accepts($0.answer) }) {
                return changed
            }
            if WordExample.families[item.word] != nil { return nil }
        }
        if let cached = try cachedExamples(item.word, available: true).first { return cached }
        try cacheExamples(WordExample.bundled[item.word] ?? [])
        if let saved = try cachedExamples(item.word, available: true).first { return saved }
        try cacheExamples(WordExample.dictionary(item))
        return try cachedExamples(item.word, available: true).first
    }
}

/// Batch the current group and upcoming words. Only built-in dictionary text is sent.
@MainActor @Observable
final class ExampleGenerator {
    private var runner: TutorProcess?
    private var timeout: Task<Void, Never>?
    var status = ""

    func cancel() {
        timeout?.cancel()
        runner?.stop()
        runner = nil
        status = ""
    }

    func prepare(words: [String], source: WordSentenceSource, store: StudyStore) {
        cancel()
        guard let provider = source.provider else { status = "仅本地例句"; return }
        var seen = Set<String>()
        let items = words.filter { seen.insert($0).inserted }.compactMap { WordBank.shared.byWord[$0] }
            .filter { ((try? store.cachedExamples($0.word, available: true).count) ?? 0) < 2 }
            .prefix(10)
        guard !items.isEmpty else { status = "例句已就绪"; return }
        let task = TutorProcess()
        runner = task
        status = "\(provider.title) 正在准备例句…"
        let system = """
        Create short, natural IELTS vocabulary exercises. Return only a JSON array of objects with exactly four string fields:
        word (given headword), sentence (complete English sentence, NO blanks), answer (the one target token as used),
        translation (accurate simplified Chinese translation). For each word write TWO distinct scenarios and sentence
        structures, one everyday and one academic. 9-18 words each, accessible vocabulary, strong context clues.
        Use the target exactly once. Use the supplied sense. First use the base form. For the second sentence,
        prefer a regular verb inflection or a regular plural if natural. Never force a change of form.
        Never output any other words as targets. No tools or external sources.
        """
        let prompt = items.map { "\($0.word) | \($0.meaning) | \($0.phrase)" }.joined(separator: "\n")
        task.ask(provider, system: system, prompt: prompt, onText: { _ in }) { [weak self, weak task] output in
            guard let self, let task, runner === task else { return }
            timeout?.cancel()
            runner = nil
            let parsed = output.failed || output.stopped ? [] :
                WordExample.parse(output.text, requested: Array(items), provider: provider)
            let n = (try? store.cacheExamples(parsed)) ?? 0
            status = n > 0 ? "已备好 \(n) 条新例句" : "未生成新句，使用本地例句"
        }
        guard runner != nil else { return }
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
            self?.cancel()
            self?.status = "生成超时，使用本地例句"
        }
    }
}
