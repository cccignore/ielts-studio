import Foundation

struct StudyWord: Identifiable, Hashable {
    let word: String
    let meaning: String
    let topic: String
    let phrase: String
    let phonetic: String
    let alternate: String
    var id: String { word }

    func accepts(_ input: String) -> Bool {
        let answer = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !answer.isEmpty else { return false }
        if answer == word || answer == alternate { return true }
        // 英式和美式拼法都算对（-our/-or、-ise/-ize、-re/-er 等），和做题判分一致
        return SpellVariants.canonical(answer) == SpellVariants.canonical(word)
    }
}

/// Bundled independently from the synced questions and from the user's own notebook.
struct WordBank {
    let entries: [StudyWord]
    let byWord: [String: StudyWord]

    func search(_ term: String) -> [StudyWord] {
        let q = term.lowercased()
        var matches = [StudyWord](), others = [StudyWord]()
        for item in entries {
            if item.word.hasPrefix(q) || item.alternate.hasPrefix(q) {
                matches.append(item)
            } else if item.word.contains(q) || item.alternate.contains(q) ||
                        item.meaning.contains(q) || item.phrase.lowercased().contains(q) || item.topic.contains(q) {
                others.append(item)
            }
        }
        return matches.sorted { ($0.word.count, $0.word) < ($1.word.count, $1.word) } + others
    }

    static func resource(_ name: String) -> String {
        // The signed .app copies the folder directly. SwiftPM only creates a
        // module bundle for package builds and tests.
        let bundle = Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main : Bundle.module
        let file = bundle.url(forResource: name, withExtension: "tsv", subdirectory: "WordBank")
        return file.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    }

    static let shared = WordBank(tsv: resource("IELTS"))

    init(tsv: String) {
        var index = [String: StudyWord]()
        var words = [StudyWord]()
        for line in tsv.split(separator: "\n") {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count == 6, !f[0].isEmpty, !f[1].isEmpty, index[f[0]] == nil else { continue }
            let item = StudyWord(word: f[0], meaning: f[1], topic: f[2], phrase: f[3],
                                 phonetic: f[4], alternate: f[5] == "-" ? "" : f[5])
            index[item.word] = item
            words.append(item)
        }
        entries = words
        byWord = index
    }
}
