import Foundation

/// Practice suggestions, independent of the publisher's topic and the user's FSRS state.
enum WordUse: String {
    case listening = "听力必拼", production = "写作口语", reading = "阅读高频", recognition = "阅读识别"
}

enum WordFocus {
    static let guides: [String: (paraphrase: String, chunks: String)] = {
        var result = [String: (String, String)]()
        for line in WordBank.resource("Focus").split(separator: "\n") {
            let f = line.split(separator: "\t").map(String.init)
            if f.count == 3 { result[f[0]] = (f[1], f[2]) }
        }
        return result
    }()

    private static func words(_ s: String) -> Set<String> {
        Set(s.split(whereSeparator: \.isWhitespace).map(String.init))
    }
    private static let listening = words("""
        address environment government committee business restaurant passport telephone postcode
        museum library registration register timetable equipment material appointment delay taxi
        station bicycle membership fee training certificate payment application medicine entrance
        maintenance schedule conference
        """)
    private static let production = words("""
        environment government education address significant impact influence decrease benefit argue
        solution employment opportunity contribute development economic effective individual challenge
        transport technology adapt adopt affect effect promote support maintain investment public health
        global essential resource access community issue factor communication convenient scholarship
        feedback compulsory literacy vocational qualification curriculum
        """)
    private static let recognition = words("""
        reptile latitude longitude mammal molecule geology sediment glacier fossil volcano insect
        bacteria bacterium organism comet amphibian parasite skeleton enzyme telescope hydrogen nitrogen
        eagle crocodile kangaroo butterfly mosquito zoology crater astronomy ore planetarium microbe
        microbiology lava aquatic fossils
        """)
    static func uses(_ item: StudyWord) -> [WordUse] {
        if recognition.contains(item.word) { return [.recognition] }
        var roles = [WordUse]()
        if ["住宿与出行", "教育与校园"].contains(item.topic) || listening.contains(item.word) { roles.append(.listening) }
        if ["研究与论证", "环境与资源", "数据与趋势", "社会与经济"].contains(item.topic) ||
            production.contains(item.word) { roles.append(.production) }
        if roles.isEmpty || ["研究与论证", "环境与资源"].contains(item.topic) { roles.append(.reading) }
        return roles
    }

    // A word can collide on form, meaning, or both. Only new words are separated.
    static let groups: [String: Set<String>] = {
        var result = [String: Set<String>]()
        for line in [
            "decline decrease diminish deteriorate drop fall shrink", "expand surge",
            "adapt adopt adept", "affect effect", "complement compliment", "access accessible excess assess",
            "economic economical economy", "emigrate migrate migration", "emit emission",
            "employment employee employer", "analyse analysis analytical", "conserve conservation preserve",
            "sustain sustainable sustainability", "consume consumption consumer", "fossil fossils",
            "allocate distribute distribution", "assumption hypothesis", "proportion ratio percentage",
            "accurate precise", "compulsory mandatory obligatory", "temporary permanent",
            "policy political", "benefit merit", "significant considerable substantial", "environment environmental",
            "efficient effective efficiency", "sensitive sensible", "bacteria bacterium",
            "adapt adjust modify", "assure insure insurance", "survey questionnaire",
            "scarce scarcity shortage", "accommodation accommodate", "verify confirm", "observe observation",
            "alternative option choice", "stationery stationary", "cost expenditure",
            "historic historical", "classic classical", "latitude longitude", "register registration"
        ] {
            let set = words(line)
            for word in set { result[word, default: []].formUnion(set.subtracting([word])) }
        }
        return result
    }()

    static func newWords(bank: WordBank, learned: Set<String>, today: Set<String>, limit: Int,
                         preferred: [String] = [], pool: [String]? = nil) -> [String] {
        var blocked = Set<String>(), meanings = Set<String>(), output = [String]()
        func reserve(_ key: String) {
            blocked.insert(key)
            blocked.formUnion(groups[key] ?? [])
            if let item = bank.byWord[key] { meanings.insert(item.firstMeaning) }
        }
        for key in today { reserve(key) }
        func consider(_ entry: StudyWord) {
            guard !learned.contains(entry.word), !blocked.contains(entry.word),
                  !meanings.contains(entry.firstMeaning) else { return }
            output.append(entry.word)
            reserve(entry.word)
        }
        for key in preferred {
            if output.count >= limit { return output }
            if let entry = bank.byWord[key] { consider(entry) }
        }
        for entry in pool.map({ $0.compactMap { bank.byWord[$0] } }) ?? bank.entries {
            if output.count >= limit { break }
            consider(entry)
        }
        return output
    }

    static func choices(for item: StudyWord, bank: WordBank = .shared) -> [String] {
        var picks = [item.word], used = Set([item.firstMeaning])
        let related = groups[item.word] ?? []
        // Prefer similar parts of speech and topics, excluding near synonyms.
        let pool = bank.entries.filter { $0.topic == item.topic && $0.part == item.part }
        for candidates in [pool, bank.entries.filter({ $0.part == item.part }), bank.entries] {
            for other in candidates.shuffled() where !related.contains(other.word) {
                guard used.insert(other.firstMeaning).inserted else { continue }
                picks.append(other.word)
                if picks.count == 4 { return picks.shuffled() }
            }
        }
        return picks.shuffled()
    }

    static func spellingHint(_ item: StudyWord) -> String {
        let chunks = guides[item.word]?.chunks ?? stride(from: 0, to: item.word.count, by: 3)
            .map { String(item.word.dropFirst($0).prefix(3)) }.joined(separator: "·")
        return chunks.split(separator: "·").map { chunk in
            String(chunk.prefix(1)) + String(repeating: "_", count: chunk.count - 1)
        }.joined(separator: " · ")
    }

    static func tip(_ item: StudyWord, skill: WordSkill) -> String {
        if skill == .spelling {
            if let chunks = guides[item.word]?.chunks { return "分段记忆   \(chunks)" }
            let pairs = zip(item.word, item.word.dropFirst()).compactMap { $0 == $1 ? "\($0)\($1)" : nil }
            if !pairs.isEmpty { return "注意双写   " + pairs.joined(separator: " · ") }
            let pieces = stride(from: 0, to: item.word.count, by: 3).map { String(item.word.dropFirst($0).prefix(3)) }
            return "分段记忆   " + pieces.joined(separator: " · ")
        }
        if skill == .form, let form = WordExample.families[item.word]?.first {
            return "\(item.word) → \(form.answer)（\(form.transformationLabel ?? "词形")）"
        }
        if skill == .listening, !item.phonetic.isEmpty { return "再听一次，跟读  /\(item.phonetic)/" }
        if let other = groups[item.word]?.sorted().compactMap({ WordBank.shared.byWord[$0] }).first {
            return "对比   \(item.word)  \(item.firstMeaning)   ·   \(other.word)  \(other.firstMeaning)"
        }
        return item.phrase.isEmpty ? (guides[item.word]?.paraphrase ?? "") : "常用搭配   " + item.phrase
    }
}

extension StudyWord {
    var uses: [WordUse] { WordFocus.uses(self) }
    var recognitionOnly: Bool { uses == [.recognition] }
    var part: Substring { meaning.prefix(while: { $0.isASCII && $0.isLetter }) }
    var firstMeaning: String {
        let gloss = meaning.drop(while: { $0.isASCII && ($0.isLetter || $0 == "." || $0 == " ") })
        return String(gloss.prefix(while: { !"，；、".contains($0) }))
    }
}
