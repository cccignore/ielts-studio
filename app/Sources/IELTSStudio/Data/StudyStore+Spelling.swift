import Foundation

struct SpellErrorCount: Identifiable, Hashable {
    var error: SpellError
    var count: Int
    var id: String { error.rawValue }
}

struct LetterConfusion: Identifiable, Hashable {
    var expected: String
    var typed: String
    var count: Int
    var id: String { expected + typed }
}

extension StudyStore {
    private static let spellingSchema = """
        CREATE TABLE IF NOT EXISTS spell_errors(
          id INTEGER PRIMARY KEY AUTOINCREMENT, key TEXT, word TEXT, typed TEXT, error TEXT, origin TEXT, at REAL);
        CREATE INDEX IF NOT EXISTS spell_errors_at ON spell_errors(at);
        CREATE TABLE IF NOT EXISTS spell_lessons(error TEXT PRIMARY KEY, at REAL);
        CREATE TABLE IF NOT EXISTS spell_scenes(word TEXT PRIMARY KEY, scene TEXT);
        CREATE TABLE IF NOT EXISTS letter_log(
          id INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT, target TEXT, answer TEXT, correct INTEGER, timed INTEGER DEFAULT 0, at REAL);
        CREATE TABLE IF NOT EXISTS letter_confusions(
          expected TEXT, typed TEXT, n INTEGER DEFAULT 0, at REAL, PRIMARY KEY(expected, typed));
        """

    func migrateSpelling() {
        _ = try? db?.executeScript(Self.spellingSchema)
        // 后加的列：已有的库里补上，列已存在时这句会失败，忽略
        _ = try? db?.execute("ALTER TABLE spell_cards ADD COLUMN source TEXT DEFAULT 'answer'")
        _ = try? db?.execute("ALTER TABLE spell_cards ADD COLUMN last_error TEXT")
    }

    static func spellCard(_ r: SQLiteDB.Row) -> SpellCard {
        SpellCard(key: r.string("key") ?? "", unitId: r.string("unit_id") ?? "", qNumber: r.string("q_number") ?? "",
                  word: r.string("word") ?? "", due: Date(timeIntervalSince1970: r.double("due") ?? 0),
                  interval: r.double("interval") ?? 0, reps: r.int("reps") ?? 0, lapses: r.int("lapses") ?? 0,
                  source: r.string("source") ?? "answer", lastError: r.string("last_error"))
    }

    // MARK: 卡片

    /// 做题拼错的词：立刻到期，来源记为 mistake
    func upsertSpellCard(key: String, unitId: String, qNumber: String, word: String, source: String,
                         error: String? = nil, due: Date = Date()) {
        let now = Date().timeIntervalSince1970
        _ = try? db?.execute("""
            INSERT INTO spell_cards(key,unit_id,q_number,word,due,interval,reps,lapses,created_at,source,last_error)
            VALUES(?,?,?,?,?,0,0,0,?,?,?)
            ON CONFLICT(key) DO UPDATE SET word=excluded.word, due=MIN(due,excluded.due), source=excluded.source,
              last_error=COALESCE(excluded.last_error,last_error)
            """, [key, unitId, qNumber, word, due.timeIntervalSince1970, now, source, error])
    }

    func spellCard(_ key: String) -> SpellCard? {
        (try? db?.query("SELECT * FROM spell_cards WHERE key=?", [key]))?.first.map(Self.spellCard)
    }

    func spellDueCount(now: Date = Date()) -> Int {
        db?.scalar("SELECT COUNT(*) FROM spell_cards WHERE due<=?", [now.timeIntervalSince1970]) ?? 0
    }

    /// 已有卡片的词（取第一种写法，小写），引入高频词时去重
    func spellCardsByWord() -> [String: SpellCard] {
        guard let rows = try? db?.query("SELECT * FROM spell_cards ORDER BY created_at") else { return [:] }
        var out: [String: SpellCard] = [:]
        for card in rows.map(Self.spellCard) {
            let w = SpellCore.normalized(card.word)
            if out[w] == nil { out[w] = card }
        }
        return out
    }

    func coreIntroduced(since date: Date) -> Int {
        db?.scalar("SELECT COUNT(*) FROM spell_cards WHERE source='core' AND created_at>=?", [date.timeIntervalSince1970]) ?? 0
    }

    func coreLearned() -> Int {
        db?.scalar("SELECT COUNT(*) FROM spell_cards WHERE source='core' AND reps>=3") ?? 0
    }

    /// 每日背词里学过的词：背词自己会安排复习，拼写不再当新词引入
    func dailyWords() -> Set<String> {
        let rows = (try? db?.query("SELECT DISTINCT word FROM word_reviews")) ?? []
        return Set(rows.compactMap { $0.string("word") })
    }

    /// 把还没有卡片的高频词加进来，立即到期。背词里学过的同一个词跳过，复数等变形照常加。
    @discardableResult
    func introduceCore(_ words: [SpellCore.Word], limit: Int) -> [SpellCard] {
        guard limit > 0 else { return [] }
        let existing = spellCardsByWord()
        let daily = dailyWords()
        var out: [SpellCard] = []
        for w in words where existing[SpellCore.normalized(w.word)] == nil && !daily.contains(SpellCore.normalized(w.word)) {
            let key = "core#" + SpellCore.normalized(w.word)
            upsertSpellCard(key: key, unitId: "", qNumber: "", word: w.word, source: "core")
            if let c = spellCard(key) { out.append(c) }
            if out.count >= limit { break }
        }
        return out
    }

    /// 做题时把答案拼错：标错因“拼写/单复数”（已手动标过的不改），并加入拼写练习
    func noteSpellingSlip(unitId: String, qNumber: String, channel: String, user: String, key: String, at: Date) {
        guard channel == "listening" || channel == "reading", let slip = SpellCheck.slip(user: user, key: key) else { return }
        _ = try? db?.execute("INSERT OR IGNORE INTO causes VALUES(?,?,?,?,?)",
                             [unitId, qNumber, WrongCause.spelling.rawValue, channel, at.timeIntervalSince1970])
        let cardKey = "\(unitId)#\(qNumber)"
        upsertSpellCard(key: cardKey, unitId: unitId, qNumber: qNumber, word: key, source: "mistake", error: slip.rawValue)
        let target = SpellCheck.analyze(typed: user, key: key).target
        recordSpellError(key: cardKey, word: target, typed: user, error: slip, origin: "exam", at: at)
    }

    // MARK: 记录

    /// 不对应卡片的拼写（专项练习的词）也算今天练过
    func logSpell(key: String, correct: Bool, answer: String) {
        _ = try? db?.execute("INSERT INTO spell_log(key,at,correct,answer) VALUES(?,?,?,?)",
                             [key, Date().timeIntervalSince1970, correct ? 1 : 0, answer])
    }

    func recordSpellError(key: String, word: String, typed: String, error: SpellError, origin: String, at: Date = Date()) {
        _ = try? db?.execute("INSERT INTO spell_errors(key,word,typed,error,origin,at) VALUES(?,?,?,?,?,?)",
                             [key, word, typed, error.rawValue, origin, at.timeIntervalSince1970])
    }

    func spellErrorCounts(since date: Date) -> [SpellErrorCount] {
        guard let rows = try? db?.query("""
            SELECT error, COUNT(*) AS n FROM spell_errors WHERE at>=? GROUP BY error ORDER BY n DESC, error
            """, [date.timeIntervalSince1970]) else { return [] }
        return rows.compactMap { r in
            guard let e = r.string("error").flatMap(SpellError.init(rawValue:)) else { return nil }
            return SpellErrorCount(error: e, count: r.int("n") ?? 0)
        }
    }

    /// 最近拼错的词（同类错误），专项练习优先用自己的词
    func spellErrorWords(_ error: SpellError, limit: Int) -> [String] {
        guard let rows = try? db?.query("""
            SELECT word, MAX(at) AS last FROM spell_errors WHERE error=? GROUP BY lower(word) ORDER BY last DESC LIMIT ?
            """, [error.rawValue, limit]) else { return [] }
        return rows.compactMap { $0.string("word") }
    }

    func spellFirstTry(since date: Date) -> (correct: Int, total: Int) {
        let row = try? db?.query("SELECT COALESCE(SUM(correct),0) AS c, COUNT(*) AS n FROM spell_log WHERE at>=?",
                                 [date.timeIntervalSince1970]).first
        return (row?.int("c") ?? 0, row?.int("n") ?? 0)
    }

    // MARK: 规律讲解

    /// 30 天内（或上次看讲解之后）同类错误满 3 次，推荐看讲解
    func pendingLesson(now: Date = Date()) -> SpellErrorCount? {
        let month = now.addingTimeInterval(-30 * 86400).timeIntervalSince1970
        guard let rows = try? db?.query("""
            SELECT e.error, COUNT(*) AS n FROM spell_errors e LEFT JOIN spell_lessons l ON l.error=e.error
            WHERE e.at>=MAX(?, COALESCE(l.at,0)) GROUP BY e.error HAVING n>=3 ORDER BY n DESC, e.error
            """, [month]) else { return nil }
        for r in rows {
            if let e = r.string("error").flatMap(SpellError.init(rawValue:)), e.lesson != nil {
                return SpellErrorCount(error: e, count: r.int("n") ?? 0)
            }
        }
        return nil
    }

    func markLesson(_ error: SpellError, at date: Date = Date()) {
        _ = try? db?.execute("INSERT OR REPLACE INTO spell_lessons VALUES(?,?)", [error.rawValue, date.timeIntervalSince1970])
    }

    // MARK: 字母数字听写

    func logLetter(kind: LetterKind, target: String, answer: String, correct: Bool, timed: Bool) {
        _ = try? db?.execute("INSERT INTO letter_log(kind,target,answer,correct,timed,at) VALUES(?,?,?,?,?,?)",
                             [kind.rawValue, target, answer, correct ? 1 : 0, timed ? 1 : 0, Date().timeIntervalSince1970])
    }

    func addConfusions(_ pairs: [(Character, Character)]) {
        let now = Date().timeIntervalSince1970
        for (e, t) in pairs {
            _ = try? db?.execute("""
                INSERT INTO letter_confusions VALUES(?,?,1,?)
                ON CONFLICT(expected,typed) DO UPDATE SET n=n+1, at=excluded.at
                """, [String(e), String(t), now])
        }
    }

    func letterConfusions(limit: Int) -> [LetterConfusion] {
        guard let rows = try? db?.query("SELECT * FROM letter_confusions ORDER BY n DESC, at DESC LIMIT ?", [limit]) else { return [] }
        return rows.map { LetterConfusion(expected: $0.string("expected") ?? "", typed: $0.string("typed") ?? "", count: $0.int("n") ?? 0) }
    }

    func letterStats(since date: Date) -> (correct: Int, total: Int) {
        let row = try? db?.query("SELECT COALESCE(SUM(correct),0) AS c, COUNT(*) AS n FROM letter_log WHERE at>=?",
                                 [date.timeIntervalSince1970]).first
        return (row?.int("c") ?? 0, row?.int("n") ?? 0)
    }

    // MARK: 场景分组

    func spellScenes() -> [String: String] {
        guard let rows = try? db?.query("SELECT word, scene FROM spell_scenes") else { return [:] }
        var out: [String: String] = [:]
        for r in rows { if let w = r.string("word"), let s = r.string("scene") { out[w] = s } }
        return out
    }

    func saveSpellScenes(_ map: [String: String]) {
        for (w, s) in map {
            _ = try? db?.execute("INSERT OR REPLACE INTO spell_scenes VALUES(?,?)", [SpellCore.normalized(w), s])
        }
    }
}
