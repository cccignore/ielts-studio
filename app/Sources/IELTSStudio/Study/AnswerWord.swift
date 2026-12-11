import Foundation

/// 答案词：填空题里的单词和短语（不含选项字母、判断题、数字和日期）
enum AnswerWord {
    static func word(from key: String) -> String? {
        guard SpellingView.isSpellable(key) else { return nil }
        let first = key.split(separator: "|").first.map(String.init) ?? key
        // “(the) river” 取 “river”
        let w = first.replacingOccurrences(of: #"\([^)]*\)"#, with: "", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return w.isEmpty ? nil : w
    }

    static func capture(_ word: String, question q: Question, session: ExamSession, title: String) -> VocabCapture {
        var c = VocabCapture(text: word, sentence: nil)
        if let r = q.evidence, let doc = session.document {
            let ss = doc.sentences.filter { r.contains($0.index) }
            c.sentence = ss.map(\.text).joined(separator: " ")
            c.sentenceIndex = ss.first?.index ?? -1
            if session.isListening {
                c.audioStart = ss.first?.start
                c.audioEnd = ss.last?.end
            }
        }
        c.unitId = session.unit.id
        c.channel = session.unit.channel
        c.title = title
        c.part = session.summary?.partNo ?? session.unit.parts.first?.partNum ?? ""
        c.qNumber = q.qNumber
        c.kind = .answer
        return c
    }
}
