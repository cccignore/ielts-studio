import Foundation

/// Three linked gaps, then two *different* sentences for dictation.
struct WordScene: Codable, Equatable {
    let title: String
    let reading: [WordExample]
    let listening: [WordExample]
    let source: String

    var words: [String] { reading.map(\.word) }
    var lines: [WordExample] { reading + listening }
    var valid: Bool {
        guard !title.isEmpty, title.count <= 30, !title.contains("\n"),
              reading.count == 3, Set(words).count == 3, listening.count == 2,
              Set(listening.map(\.word)).count == 2, listening.allSatisfy({ words.contains($0.word) })
        else { return false }
        for (i, line) in lines.enumerated() {
            guard let item = WordBank.shared.byWord[line.word], line.valid(for: item),
                  !lines.prefix(i).contains(where: { line.similar(to: $0) }),
                  !line.sentence.contains("\r"), !line.sentence.contains("\t"),
                  line.sentence.range(of: #"\p{Han}"#, options: .regularExpression) == nil
            else { return false }
            // Do not give away a different gap in the visible text.
            if i < 3, words.contains(where: { other in
                other != line.word && WordExample.tokens(line.sentence).contains(other)
            }) { return false }
        }
        return true
    }

    static let bundled: [Self] = {
        let rows = WordBank.resource("Scenes").split(separator: "\n")
        return stride(from: 0, to: rows.count, by: 5).compactMap { start in
            let group = rows[start...].prefix(5).map { $0.split(separator: "\t").map(String.init) }
            guard group.count == 5, group.allSatisfy({ $0.count == 4 && $0.first == group[0].first }) else { return nil }
            let items = group.map { WordExample(word: $0[1], sentence: $0[2], answer: $0[1], translation: $0[3]) }
            let scene = Self(title: group[0][0], reading: Array(items.prefix(3)), listening: Array(items.suffix(2)),
                             source: "内置短文")
            return scene.valid ? scene : nil
        }
    }()

    private struct Response: Decodable {
        struct Line: Decodable {
            let word: String, sentence: String, answer: String, translation: String
        }
        let title: String, reading: [Line], listening: [Line]
    }

    static func parse(_ text: String, targets: [String], provider: TutorProvider) -> Self? {
        guard let result: Response = WordPracticeAI.decode(text) else { return nil }
        func example(_ line: Response.Line) -> WordExample {
            WordExample(word: line.word, sentence: line.sentence, answer: line.answer.lowercased(),
                        translation: line.translation, source: provider.title)
        }
        let scene = Self(title: result.title, reading: result.reading.map(example),
                         listening: result.listening.map(example), source: provider.title)
        guard Set(targets) == Set(scene.words), scene.valid else { return nil }
        return scene
    }
}

struct SentenceMatch {
    let reference: [WordDiff.Token]
    let typed: [WordDiff.Token]
    let percent: Int
    let targetCorrect: Bool

    init(_ line: WordExample, input: String) {
        let raw = WordDiff.words(String(input.prefix(500)))
        let item = WordBank.shared.byWord[line.word]
        // Accept the spelling variants supported by the same item in the cloze task.
        let canonical = raw.map { token -> String in
            guard let item, line.accepts(WordDiff.key(token), item: item) else { return token }
            return line.answer
        }
        let diff = WordDiff.compare(user: canonical.joined(separator: " "), reference: line.sentence)
        reference = diff.ref
        typed = diff.user.map { WordDiff.Token(id: $0.id, text: raw[$0.id], ok: $0.ok || WordDiff.key($0.text).isEmpty) }
        let expected = diff.ref.filter { !WordDiff.key($0.text).isEmpty }
        let actual = diff.user.filter { !WordDiff.key($0.text).isEmpty }
        let hits = expected.filter(\.ok).count
        percent = Int((Double(hits * 100) / Double(max(1, max(expected.count, actual.count)))).rounded())
        targetCorrect = expected.contains { $0.ok && WordDiff.key($0.text) == line.answer }
    }
}

struct SentenceFeedback: Codable, Equatable {
    let natural: Bool
    let revision: String
    let feedback: String
    let collocation: String

    static func parse(_ text: String, item: StudyWord) -> Self? {
        guard let reply: Self = WordPracticeAI.decode(text),
              (3...400).contains(reply.revision.count), (2...240).contains(reply.feedback.count),
              (2...90).contains(reply.collocation.count),
              reply.feedback.range(of: #"\p{Han}"#, options: .regularExpression) != nil,
              WordExample.tokens(reply.revision).contains(where: { WordExample.isFamilyMember($0, of: item) }),
              ![reply.revision, reply.feedback, reply.collocation].contains(where: { $0.contains("://") || $0.contains("\n") })
        else { return nil }
        return reply
    }
}

struct WordUseRound: Codable, Identifiable {
    let scene: WordScene
    var target: String
    var id = UUID().uuidString
    var version = 0
    var step = 0
    var elapsed = 0.0
    var spent = 0.0
    var checked = false
    var finished: Date?
    var gaps = ["", "", ""]
    var hints = false
    var dictations = ["", ""]
    var writing = ""
    var feedback: SentenceFeedback?
    var provider: String?
    var previousDraft: String?
    var stage: String { ["短文串词", "整句听写 1", "整句听写 2", "自主造句"][step] }
    var clip: WordExample? { (1...2).contains(step) ? scene.listening[step - 1] : nil }
    var gapMatches: [Bool] {
        zip(scene.reading, gaps).map { line, answer in
            guard let item = WordBank.shared.byWord[line.word] else { return false }
            return line.accepts(answer, item: item)
        }
    }
    var matches: [SentenceMatch] {
        zip(scene.listening, dictations).map { SentenceMatch($0, input: $1) }
    }
    var writingIssue: String? {
        let text = writing.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let item = WordBank.shared.byWord[target] else { return "未找到词条" }
        guard !text.isEmpty else { return "请写一句英文。" }
        let tokens = WordExample.tokens(text)
        guard tokens.contains(where: { WordExample.isFamilyMember($0, of: item) }) else {
            return "还没有找到 \(target) 或已收录的词形，请核对拼写。"
        }
        guard tokens.count >= 3, tokens.contains(where: { $0 != target }),
              text.count <= 400, text.range(of: #"\p{Han}"#, options: .regularExpression) == nil
        else { return "请用英文写一个完整句子，至少 3 个词，最多 400 个字符。" }
        return nil
    }
    var missed: [String] {
        var result = [String]()
        if step > 0 || checked {
            for (line, ok) in zip(scene.reading, gapMatches) where !ok { result.append(line.word) }
        }
        for (index, match) in matches.enumerated() where step > index + 1 || (checked && step == index + 1) {
            let word = scene.listening[index].word
            if !match.targetCorrect && !result.contains(word) { result.append(word) }
        }
        return result
    }
    var summary: String {
        let gaps = gapMatches.filter { $0 }.count
        let audio = matches.map { "\($0.percent)%" }.joined(separator: " / ")
        return "短文 \(gaps)/3\(hints ? "（看过提示）" : "") · 听写 \(audio) · \(feedback == nil ? "本地自查" : "AI 已批改")"
    }
}
