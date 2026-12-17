import Foundation

/// 一轮拼写里的一个词：拼写卡片、单词本里的词，或专项练习的词（不进间隔复习）
struct SpellItem: Identifiable, Hashable {
    enum Source: Hashable { case card(SpellCard), vocab(VocabItem), drill }
    var source: Source
    /// 标准答案，可用 | 分隔几种写法
    var word: String
    var id: String

    static func card(_ c: SpellCard) -> Self { .init(source: .card(c), word: c.word, id: "card:" + c.key) }
    static func vocab(_ v: VocabItem) -> Self { .init(source: .vocab(v), word: v.word, id: "vocab:" + v.key) }
    static func drill(_ w: String) -> Self { .init(source: .drill, word: w, id: "drill:" + w.lowercased()) }

    /// 错误记录和练习记录用的键
    var logKey: String {
        switch source {
        case .card(let c): c.key
        case .vocab(let v): "vocab#" + v.key
        case .drill: "drill#" + word.lowercased()
        }
    }

    /// 朗读的词：第一种写法，去掉括号里的可选部分
    var spoken: String { AnswerWord.word(from: word) ?? word.split(separator: "|").first.map(String.init) ?? word }
}

/// 今日拼写：约 6 分钟、最多 15 个词。先练做题拼错和复习时错过的词，再练单词本，最后是 3 个高频新词。
enum SpellPlan {
    static let limit = 15
    static let newPerDay = 3
    static let vocabShare = 4
    /// 到期太多时先不加新词
    static let backlogForNew = 30

    static func isUrgent(_ c: SpellCard) -> Bool { c.source == "mistake" || c.lapses > 0 }

    static func compose(due: [SpellCard], vocab: [VocabItem], fresh: [SpellCard], limit: Int = limit) -> [SpellItem] {
        let fresh = Array(fresh.prefix(newPerDay))
        let ordered = due.filter(isUrgent) + due.filter { !isUrgent($0) }
        var words = Array(vocab.prefix(vocabShare))
        let cards = Array(ordered.prefix(max(0, limit - fresh.count - words.count)))
        let room = limit - fresh.count - words.count - cards.count
        if room > 0 { words = Array(vocab.prefix(words.count + room)) }
        let items = cards.filter(isUrgent).map(SpellItem.card) + words.map(SpellItem.vocab)
            + cards.filter { !isUrgent($0) }.map(SpellItem.card) + fresh.map(SpellItem.card)
        return Array(items.prefix(limit))
    }

    /// 单词本里到期、复习过、只含字母、不超过两个词的条目
    static func vocabCandidates(_ items: [VocabItem], now: Date = Date()) -> [VocabItem] {
        items.filter { v in
            !v.mastered && v.due <= now && !v.isNew && v.word.count >= 3 &&
            v.word.rangeOfCharacter(from: .decimalDigits) == nil && v.word.split(separator: " ").count <= 2
        }.sorted { $0.due < $1.due }
    }
}

/// 高频答案词：在 2 篇及以上听力题里出现过的答案词
enum SpellCore {
    struct Word: Hashable {
        var word: String
        var units: Int
    }

    private static var cache: (token: String, words: [Word])?
    private static let lock = NSLock()

    static func normalized(_ w: String) -> String {
        let first = AnswerWord.word(from: w) ?? w.split(separator: "|").first.map(String.init) ?? w
        return first.lowercased().trimmingCharacters(in: .whitespaces)
    }

    static func words(_ bank: BankStore, revision: Int) -> [Word] {
        let token = "\(BankStore.fileIdentity() ?? "")-\(revision)"
        lock.lock(); defer { lock.unlock() }
        if let cache, cache.token == token { return cache.words }
        let out = count(bank.answerRows(channel: "listening"))
        cache = (token, out)
        return out
    }

    static func count(_ rows: [(unit: String, q: String, answer: String)], minUnits: Int = 2) -> [Word] {
        var map: [String: (word: String, units: Set<String>)] = [:]
        for r in rows {
            guard SpellCheck.isSpellable(r.answer), let w = AnswerWord.word(from: r.answer) else { continue }
            map[w.lowercased(), default: (w, [])].units.insert(r.unit)
        }
        return map.values.filter { $0.units.count >= minUnits }
            .map { Word(word: $0.word, units: $0.units.count) }
            .sorted { $0.units != $1.units ? $0.units > $1.units : $0.word.lowercased() < $1.word.lowercased() }
    }
}

/// 用 Gemini 把高频答案词一次性分到固定场景，结果存在本机
enum SpellScenes {
    static let all = ["住宿租房", "交通出行", "购物服务", "学校课程", "工作求职", "健康医疗", "运动休闲", "旅游观光",
                      "自然环境", "动物植物", "科学技术", "历史文化", "城市建筑", "饮食", "社区活动", "其他"]

    static let system = """
        你是雅思听力老师。把用户给出的每个英文单词或短语归入一个场景，只输出一个 JSON 对象：键是原样的单词，值是场景名。
        场景只能从这些里选：\(all.joined(separator: "、"))。拿不准时选“其他”。
        """

    private static let schema: [String: Any] = [
        "type": "ARRAY",
        "items": [
            "type": "OBJECT",
            "properties": ["word": ["type": "STRING"], "scene": ["type": "STRING", "enum": all]],
            "required": ["word", "scene"],
        ],
    ]

    /// 分几段同时请求，单段出错时整体报错（已分好的不保存，下次重来）
    static func classify(_ words: [String]) async throws -> [String: String] {
        guard let key = Gemini.key() else { throw Gemini.Failure(message: "还没有设置 Gemini key，在设置的口语部分填写") }
        let model = SpeakingSettings.graderModel ?? "gemini-flash-latest"
        let chunks = stride(from: 0, to: words.count, by: 80).map { Array(words[$0..<min($0 + 80, words.count)]) }
        return try await withThrowingTaskGroup(of: [String: String].self) { group in
            for chunk in chunks {
                group.addTask {
                    let text = try await Gemini.generate(model: model, key: key, system: system,
                                                         parts: [["text": chunk.joined(separator: "\n")]], timeout: 600,
                                                         extra: ["responseSchema": schema, "temperature": 0.1])
                    return parse(text)
                }
            }
            var out: [String: String] = [:]
            for try await part in group { out.merge(part) { _, new in new } }
            return out
        }
    }

    /// 接受 [{"word","scene"}] 或 {"word": "scene"} 两种格式
    static func parse(_ text: String) -> [String: String] {
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let a = body.firstIndex(where: { $0 == "{" || $0 == "[" }), let b = body.lastIndex(where: { $0 == "}" || $0 == "]" }), a < b {
            body = String(body[a...b])
        }
        let obj = try? JSONSerialization.jsonObject(with: Data(body.utf8))
        var pairs: [(String, Any)] = []
        if let list = obj as? [[String: Any]] {
            pairs = list.compactMap { o in (o["word"] as? String).map { ($0, o["scene"] ?? "") } }
        } else if let map = obj as? [String: Any] {
            pairs = Array(map)
        }
        var out: [String: String] = [:]
        for (w, v) in pairs {
            guard let s = v as? String else { continue }
            out[SpellCore.normalized(w)] = all.contains(s) ? s : "其他"
        }
        return out
    }
}

extension AppModel {
    var spellCoreOn: Bool { UserDefaults.standard.object(forKey: "spellCore") as? Bool ?? true }

    /// 做过的听力题答案词加入拼写练习（打开开关后也包括没做过的题）
    func seedSpelling() {
        let attempted = study.attemptedUnits()
        let includeAll = UserDefaults.standard.bool(forKey: "spellIncludeUnattempted")
        var items: [(unitId: String, qNumber: String, word: String)] = []
        for unit in bank.units(channel: "listening") where unit.hasAnswers && (includeAll || attempted.contains(unit.id)) {
            for (q, key) in bank.answerKeys(unit.id) where SpellCheck.isSpellable(key) {
                items.append((unit.id, q, key))
            }
        }
        study.seedSpellCards(items)
    }

    var spellCore: [SpellCore.Word] { SpellCore.words(bank, revision: bankRevision) }

    /// 今天还能引入几个高频答案词（背词里学过的不算）
    var spellNewLeft: Int {
        guard spellCoreOn else { return 0 }
        let left = SpellPlan.newPerDay - study.coreIntroduced(since: Calendar.current.startOfDay(for: Date()))
        guard left > 0 else { return 0 }
        let carded = study.spellCardsByWord(), daily = study.dailyWords()
        let unseen = spellCore.filter {
            let w = SpellCore.normalized($0.word)
            return carded[w] == nil && !daily.contains(w)
        }.count
        return min(left, unseen)
    }

    func todaySpelling() -> [SpellItem] {
        seedSpelling()
        let due = study.spellCards(dueOnly: true)
        var fresh: [SpellCard] = []
        if spellCoreOn, due.count <= SpellPlan.backlogForNew {
            let need = SpellPlan.newPerDay - study.coreIntroduced(since: Calendar.current.startOfDay(for: Date()))
            fresh = study.introduceCore(spellCore, limit: need)
        }
        return SpellPlan.compose(due: due, vocab: SpellPlan.vocabCandidates(study.vocabItems()), fresh: fresh)
    }

    /// 按场景练高频词：先练到期的，再加没练过的，最后是还没熟的
    func scenePractice(_ scene: String, limit: Int = 12) -> [SpellItem] {
        let scenes = study.spellScenes()
        let words = spellCore.filter { scenes[SpellCore.normalized($0.word)] == scene }
        let cards = study.spellCardsByWord()
        let now = Date()
        var due: [SpellCard] = [], learning: [SpellCard] = [], unseen: [SpellCore.Word] = []
        for w in words {
            guard let c = cards[SpellCore.normalized(w.word)] else { unseen.append(w); continue }
            if c.due <= now { due.append(c) } else if c.reps < 3 { learning.append(c) }
        }
        var picked = Array(due.prefix(limit))
        picked += study.introduceCore(unseen, limit: limit - picked.count)
        picked += learning.prefix(max(0, limit - picked.count))
        return picked.map(SpellItem.card)
    }

    /// 专项练习：自己拼错过的同类词优先，不够再用内置词
    func lessonDrill(_ error: SpellError, count: Int = 5) -> [SpellItem] {
        guard let lesson = error.lesson else { return [] }
        let own = study.spellErrorWords(error, limit: 3)
        var seen = Set(lesson.examples.map { $0.lowercased() })
        var words: [String] = []
        for w in own + lesson.drill.shuffled() where !seen.contains(SpellCore.normalized(w)) && words.count < count {
            seen.insert(SpellCore.normalized(w))
            words.append(w)
        }
        return words.map(SpellItem.drill)
    }
}
