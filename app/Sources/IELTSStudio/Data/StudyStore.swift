import Foundation

struct AttemptRecord: Identifiable, Hashable {
    var id: String
    var unitId: String
    var channel: String
    var title: String
    var startedAt: Date
    var duration: Int
    var correct: Int
    var total: Int
    var accuracy: Double { total == 0 ? 0 : Double(correct) / Double(total) }
}

struct UnitProgress: Hashable {
    var attempts: Int
    var best: Double
    var last: Double
    var lastAt: Date
}

struct ReviewCard: Identifiable, Hashable {
    var key: String          // unitId#qNumber
    var unitId: String
    var qNumber: String
    var channel: String
    var typeKey: String
    var typeName: String
    var title: String
    var due: Date
    var interval: Double     // 天
    var ease: Double
    var reps: Int
    var lapses: Int
    var lastAnswer: String?
    var mastered: Bool
    var id: String { key }
}

struct TypeStat: Identifiable, Hashable {
    var typeKey: String
    var typeName: String
    var channel: String
    var correct: Int
    var total: Int
    var id: String { channel + typeKey }
    var accuracy: Double { total == 0 ? 0 : Double(correct) / Double(total) }
}

struct DayStat: Identifiable, Hashable {
    var day: Date
    var minutes: Double
    var questions: Int
    var correct: Int
    var id: Date { day }
}

struct MockRecord: Identifiable, Hashable {
    var id: String
    var kind: String          // listening / reading / writing
    var unitIds: [String]
    var startedAt: Date
    var finishedAt: Date
    var correct: Int
    var total: Int
    var band: Double
}

struct CauseStat: Identifiable, Hashable {
    var cause: String
    var channel: String
    var count: Int
    var id: String { cause + channel }
}

struct SpellCard: Identifiable, Hashable {
    var key: String
    var unitId: String
    var qNumber: String
    var word: String
    var due: Date
    var interval: Double
    var reps: Int
    var lapses: Int
    /// answer：做过的听力答案词；mistake：做题拼错；core：高频答案词
    var source = "answer"
    var lastError: String? = nil
    var id: String { key }
}

/// 做错的原因，复盘时手动标注
enum WrongCause: String, CaseIterable, Identifiable {
    case locate = "没定位到/没听到"
    case paraphrase = "同义替换没认出"
    case spelling = "拼写/单复数"
    case meaning = "理解偏差"
    case time = "时间不够"
    case careless = "粗心"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .locate: return "scope"
        case .paraphrase: return "arrow.left.arrow.right"
        case .spelling: return "character.cursor.ibeam"
        case .meaning: return "brain"
        case .time: return "hourglass"
        case .careless: return "exclamationmark.bubble"
        }
    }
}

/// 学习记录（与题库分开存放，题库重建不影响学习数据）
final class StudyStore {
    let db: SQLiteDB?
    /// 每日背词按这个顺序挑新词（按范围排好，见 WordScope）；nil 时用整个内置词库
    var wordPool: [String]?

    init(databasePath: String? = nil) {
        if databasePath == nil { Paths.ensure() }
        db = try? SQLiteDB(path: databasePath ?? Paths.studyDB.path)
        _ = try? db?.executeScript("""
        PRAGMA journal_mode=WAL;
        CREATE TABLE IF NOT EXISTS word_plans(
          day REAL PRIMARY KEY, plan TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS word_reviews(
          id INTEGER PRIMARY KEY AUTOINCREMENT, word TEXT NOT NULL, at REAL NOT NULL,
          grade INTEGER NOT NULL, mode TEXT NOT NULL, seconds REAL NOT NULL, fresh INTEGER NOT NULL,
          stability REAL NOT NULL, difficulty REAL NOT NULL, due REAL NOT NULL);
        CREATE INDEX IF NOT EXISTS word_reviews_word_id ON word_reviews(word,id DESC);
        CREATE INDEX IF NOT EXISTS word_reviews_at ON word_reviews(at);
        CREATE TABLE IF NOT EXISTS word_rounds(
          id TEXT PRIMARY KEY, version INTEGER NOT NULL, finished REAL, state TEXT NOT NULL);
        CREATE UNIQUE INDEX IF NOT EXISTS word_round_active ON word_rounds((1)) WHERE finished IS NULL;
        CREATE TABLE IF NOT EXISTS word_steps(
          round_id TEXT NOT NULL, step INTEGER NOT NULL, word TEXT NOT NULL, phase TEXT NOT NULL,
          at REAL NOT NULL, seconds REAL NOT NULL, grade INTEGER NOT NULL, PRIMARY KEY(round_id,step));
        CREATE INDEX IF NOT EXISTS word_steps_at ON word_steps(at);
        CREATE INDEX IF NOT EXISTS word_steps_word_phase ON word_steps(word,phase);
        CREATE INDEX IF NOT EXISTS word_steps_word_time ON word_steps(word,at);
        CREATE TABLE IF NOT EXISTS word_skill_steps(
          round_id TEXT NOT NULL, step INTEGER NOT NULL, exercise TEXT NOT NULL, skill TEXT NOT NULL,
          PRIMARY KEY(round_id,step), FOREIGN KEY(round_id,step) REFERENCES word_steps(round_id,step));
        CREATE TABLE IF NOT EXISTS word_sentences(
          fingerprint TEXT PRIMARY KEY, word TEXT NOT NULL, sentence TEXT NOT NULL,
          answer TEXT NOT NULL, translation TEXT NOT NULL, source TEXT NOT NULL, used REAL);
        CREATE INDEX IF NOT EXISTS word_sentences_word ON word_sentences(word,used);
        CREATE TABLE IF NOT EXISTS word_use_rounds(
          id TEXT PRIMARY KEY, version INTEGER NOT NULL, finished REAL, state TEXT NOT NULL);
        CREATE UNIQUE INDEX IF NOT EXISTS word_use_active ON word_use_rounds((1)) WHERE finished IS NULL;
        CREATE INDEX IF NOT EXISTS word_use_finished ON word_use_rounds(finished);
        CREATE TABLE IF NOT EXISTS word_use_steps(
          round_id TEXT NOT NULL, step INTEGER NOT NULL, at REAL NOT NULL, seconds REAL NOT NULL,
          words TEXT NOT NULL, PRIMARY KEY(round_id,step));
        CREATE INDEX IF NOT EXISTS word_use_at ON word_use_steps(at);
        CREATE TABLE IF NOT EXISTS daily_warmups(
          day REAL PRIMARY KEY, answers TEXT NOT NULL, score INTEGER NOT NULL);
        CREATE TABLE IF NOT EXISTS daily_briefs(
          id TEXT PRIMARY KEY, subject TEXT NOT NULL, minutes INTEGER NOT NULL,
          state TEXT NOT NULL, version INTEGER NOT NULL, finished REAL);
        CREATE INDEX IF NOT EXISTS daily_brief_time ON daily_briefs(finished);
        CREATE UNIQUE INDEX IF NOT EXISTS daily_brief_draft ON daily_briefs(subject,minutes) WHERE finished IS NULL;
        CREATE TABLE IF NOT EXISTS brief_pool(
          fingerprint TEXT PRIMARY KEY, subject TEXT NOT NULL, focus TEXT NOT NULL,
          prompt TEXT NOT NULL, created REAL NOT NULL, used_by TEXT);
        CREATE INDEX IF NOT EXISTS brief_ready ON brief_pool(subject,focus,created) WHERE used_by IS NULL;
        CREATE TABLE IF NOT EXISTS coach_reports(
          provider TEXT, days INTEGER, summary TEXT, report TEXT, at REAL, PRIMARY KEY(provider,days));
        CREATE TABLE IF NOT EXISTS attempts(
          id TEXT PRIMARY KEY, unit_id TEXT, channel TEXT, title TEXT, started_at REAL, finished_at REAL,
          duration INTEGER, correct INTEGER, total INTEGER);
        CREATE TABLE IF NOT EXISTS retests(
          attempt_id TEXT PRIMARY KEY, previous_correct INTEGER, previous_total INTEGER, days INTEGER, repeated INTEGER);
        CREATE TABLE IF NOT EXISTS writing_days(
          unit_id TEXT, day REAL, PRIMARY KEY(unit_id,day));
        CREATE TABLE IF NOT EXISTS responses(
          attempt_id TEXT, unit_id TEXT, q_number TEXT, user_answer TEXT, right_answer TEXT,
          correct INTEGER, type_key TEXT, type_name TEXT, channel TEXT, at REAL,
          PRIMARY KEY(attempt_id, q_number));
        CREATE TABLE IF NOT EXISTS cards(
          key TEXT PRIMARY KEY, unit_id TEXT, q_number TEXT, channel TEXT, type_key TEXT, type_name TEXT,
          title TEXT, due REAL, interval REAL, ease REAL, reps INTEGER, lapses INTEGER,
          last_answer TEXT, mastered INTEGER DEFAULT 0, created_at REAL);
        CREATE TABLE IF NOT EXISTS review_log(
          id INTEGER PRIMARY KEY AUTOINCREMENT, key TEXT, at REAL, correct INTEGER, answer TEXT);
        CREATE TABLE IF NOT EXISTS drafts(
          unit_id TEXT PRIMARY KEY, text TEXT, words INTEGER, seconds INTEGER, updated_at REAL, done INTEGER DEFAULT 0);
        CREATE TABLE IF NOT EXISTS disputes(
          unit_id TEXT, q_number TEXT, at REAL, note TEXT);
        CREATE INDEX IF NOT EXISTS responses_unit ON responses(unit_id);
        CREATE INDEX IF NOT EXISTS cards_due ON cards(due);
        CREATE TABLE IF NOT EXISTS mocks(
          id TEXT PRIMARY KEY, kind TEXT, unit_ids TEXT, started_at REAL, finished_at REAL,
          correct INTEGER, total INTEGER, band REAL);
        CREATE TABLE IF NOT EXISTS causes(
          unit_id TEXT, q_number TEXT, cause TEXT, channel TEXT, at REAL, PRIMARY KEY(unit_id, q_number));
        CREATE TABLE IF NOT EXISTS dictation(
          unit_id TEXT, sentence_index INTEGER, score REAL, at REAL, PRIMARY KEY(unit_id, sentence_index));
        CREATE TABLE IF NOT EXISTS dictation_history(
          unit_id TEXT, sentence_index INTEGER, at REAL, PRIMARY KEY(unit_id,sentence_index,at));
        CREATE TABLE IF NOT EXISTS spell_cards(
          key TEXT PRIMARY KEY, unit_id TEXT, q_number TEXT, word TEXT, due REAL, interval REAL,
          reps INTEGER DEFAULT 0, lapses INTEGER DEFAULT 0, created_at REAL);
        CREATE TABLE IF NOT EXISTS spell_log(
          id INTEGER PRIMARY KEY AUTOINCREMENT, key TEXT, at REAL, correct INTEGER, answer TEXT);
        CREATE TABLE IF NOT EXISTS vocab(
          key TEXT PRIMARY KEY, word TEXT, phonetic TEXT, brief TEXT, definition TEXT, note TEXT DEFAULT '',
          due REAL, interval REAL DEFAULT 0, reps INTEGER DEFAULT 0, lapses INTEGER DEFAULT 0,
          mastered INTEGER DEFAULT 0, created_at REAL, updated_at REAL);
        CREATE INDEX IF NOT EXISTS vocab_due ON vocab(due);
        CREATE TABLE IF NOT EXISTS vocab_sources(
          id INTEGER PRIMARY KEY AUTOINCREMENT, key TEXT, form TEXT, unit_id TEXT DEFAULT '', channel TEXT DEFAULT '',
          title TEXT DEFAULT '', part TEXT DEFAULT '', q_number TEXT DEFAULT '', sentence_index INTEGER DEFAULT -1,
          sentence TEXT DEFAULT '', kind TEXT, audio_start REAL, audio_end REAL, at REAL,
          UNIQUE(key, unit_id, sentence_index, q_number, kind));
        CREATE INDEX IF NOT EXISTS vocab_sources_key ON vocab_sources(key);
        CREATE TABLE IF NOT EXISTS claude_chats(
          id INTEGER PRIMARY KEY AUTOINCREMENT, unit_id TEXT, session_id TEXT, role TEXT, text TEXT, at REAL);
        CREATE INDEX IF NOT EXISTS claude_chats_unit ON claude_chats(unit_id);
        CREATE TABLE IF NOT EXISTS vocab_log(
          id INTEGER PRIMARY KEY AUTOINCREMENT, key TEXT, at REAL, mode TEXT, grade INTEGER, answer TEXT);
        CREATE TABLE IF NOT EXISTS writing_reviews(
          id INTEGER PRIMARY KEY AUTOINCREMENT, unit_id TEXT, task INTEGER, essay TEXT, words INTEGER, model TEXT,
          c1 REAL, cc REAL, lr REAL, gra REAL, overall REAL, report TEXT, at REAL);
        CREATE INDEX IF NOT EXISTS writing_reviews_unit ON writing_reviews(unit_id);
        CREATE TABLE IF NOT EXISTS question_notes(
          unit_id TEXT, q_number TEXT, text TEXT, updated_at REAL, PRIMARY KEY(unit_id, q_number));
        CREATE TABLE IF NOT EXISTS speaking_sessions(
          id INTEGER PRIMARY KEY AUTOINCREMENT, mode TEXT, started_at REAL, duration REAL, transcript TEXT,
          audio TEXT, live_model TEXT, grader_model TEXT, fc REAL, lr REAL, gra REAL, p REAL, overall REAL,
          report TEXT, error TEXT);
        CREATE TABLE IF NOT EXISTS speaking_banks(
          name TEXT PRIMARY KEY, season TEXT, source TEXT, imported_at REAL);
        CREATE TABLE IF NOT EXISTS speaking_topics(
          id INTEGER PRIMARY KEY AUTOINCREMENT, bank TEXT, part INTEGER, title TEXT, questions TEXT,
          ending TEXT DEFAULT '', followups TEXT DEFAULT '[]', is_new INTEGER DEFAULT 0, sort INTEGER);
        CREATE INDEX IF NOT EXISTS speaking_topics_bank ON speaking_topics(bank);
        """)
        // 后加的列：已有的库里补上，列已存在时这句会失败，忽略
        _ = try? db?.execute("ALTER TABLE speaking_sessions ADD COLUMN topics TEXT")
        migrateSpelling()
    }

    // MARK: 模考

    func saveMock(_ m: MockRecord) {
        _ = try? db?.execute("INSERT OR REPLACE INTO mocks VALUES(?,?,?,?,?,?,?,?)",
                             [m.id, m.kind, m.unitIds.joined(separator: ","), m.startedAt.timeIntervalSince1970,
                              m.finishedAt.timeIntervalSince1970, m.correct, m.total, m.band])
    }

    func mocks() -> [MockRecord] {
        guard let rows = try? db?.query("SELECT * FROM mocks ORDER BY finished_at DESC") else { return [] }
        return rows.map(mock)
    }

    private func mock(_ r: SQLiteDB.Row) -> MockRecord {
        let ids: [String] = (r.string("unit_ids") ?? "").split(separator: ",").map(String.init)
        let started = Date(timeIntervalSince1970: r.double("started_at") ?? 0)
        let finished = Date(timeIntervalSince1970: r.double("finished_at") ?? 0)
        return MockRecord(id: r.string("id") ?? "", kind: r.string("kind") ?? "", unitIds: ids,
                          startedAt: started, finishedAt: finished,
                          correct: r.int("correct") ?? 0, total: r.int("total") ?? 0, band: r.double("band") ?? 0)
    }

    // MARK: 错因

    func setCause(unitId: String, qNumber: String, channel: String, cause: String?) {
        if let cause {
            _ = try? db?.execute("INSERT OR REPLACE INTO causes VALUES(?,?,?,?,?)",
                                 [unitId, qNumber, cause, channel, Date().timeIntervalSince1970])
        } else {
            _ = try? db?.execute("DELETE FROM causes WHERE unit_id=? AND q_number=?", [unitId, qNumber])
        }
    }

    func causes(unitId: String) -> [String: String] {
        guard let rows = try? db?.query("SELECT q_number, cause FROM causes WHERE unit_id=?", [unitId]) else { return [:] }
        var out: [String: String] = [:]
        for r in rows { if let q = r.string("q_number") { out[q] = r.string("cause") } }
        return out
    }

    func allCauses() -> [String: String] {
        guard let rows = try? db?.query("SELECT unit_id, q_number, cause FROM causes") else { return [:] }
        var out: [String: String] = [:]
        for r in rows { if let u = r.string("unit_id"), let q = r.string("q_number") { out["\(u)#\(q)"] = r.string("cause") } }
        return out
    }

    func causeStats() -> [CauseStat] {
        guard let rows = try? db?.query("SELECT cause, channel, COUNT(*) AS n FROM causes GROUP BY cause, channel") else { return [] }
        return rows.map { CauseStat(cause: $0.string("cause") ?? "", channel: $0.string("channel") ?? "", count: $0.int("n") ?? 0) }
    }

    // MARK: 逐句听写

    func saveDictation(unitId: String, sentence: Int, score: Double, at date: Date = Date()) {
        // Keep previous practice days, including pre-upgrade scores, before replacing a sentence.
        _ = try? db?.execute("""
            INSERT OR IGNORE INTO dictation_history
            SELECT unit_id,sentence_index,at FROM dictation
            WHERE unit_id=? AND sentence_index=? AND at<?
            """, [unitId, sentence, Calendar.current.startOfDay(for: date)])
        _ = try? db?.execute("INSERT OR REPLACE INTO dictation VALUES(?,?,?,?)",
                             [unitId, sentence, score, date])
    }

    func dictationScores(unitId: String) -> [Int: Double] {
        guard let rows = try? db?.query("SELECT sentence_index, score FROM dictation WHERE unit_id=?", [unitId]) else { return [:] }
        var out: [Int: Double] = [:]
        for r in rows { if let i = r.int("sentence_index") { out[i] = r.double("score") ?? 0 } }
        return out
    }

    func dictationProgress() -> [String: Int] {
        guard let rows = try? db?.query("SELECT unit_id, COUNT(*) AS n FROM dictation GROUP BY unit_id") else { return [:] }
        var out: [String: Int] = [:]
        for r in rows { if let u = r.string("unit_id") { out[u] = r.int("n") ?? 0 } }
        return out
    }

    // MARK: 答案词拼写

    func seedSpellCards(_ items: [(unitId: String, qNumber: String, word: String)]) {
        let now = Date().timeIntervalSince1970
        for it in items {
            _ = try? db?.execute("INSERT OR IGNORE INTO spell_cards(key,unit_id,q_number,word,due,interval,created_at) VALUES(?,?,?,?,?,0,?)",
                                 ["\(it.unitId)#\(it.qNumber)", it.unitId, it.qNumber, it.word, now, now])
        }
    }

    func spellCards(dueOnly: Bool) -> [SpellCard] {
        let rows: [SQLiteDB.Row]?
        if dueOnly {
            rows = try? db?.query("SELECT * FROM spell_cards WHERE due<=? ORDER BY reps>0 DESC, due LIMIT 400",
                                  [Date().timeIntervalSince1970])
        } else {
            rows = try? db?.query("SELECT * FROM spell_cards ORDER BY due")
        }
        guard let rows else { return [] }
        return rows.map(Self.spellCard)
    }

    func reviewSpell(_ c: SpellCard, correct: Bool, answer: String, error: SpellError? = nil) {
        let cal = Calendar.current
        var interval = c.interval
        var reps = c.reps
        var lapses = c.lapses
        if correct {
            reps += 1
            interval = reps == 1 ? 1 : max(2, (interval * 2.3).rounded())
        } else {
            reps = 0
            lapses += 1
            interval = 0
        }
        // 答错的当天稍后再出一次；答对按间隔推后
        let due = interval == 0 ? Date().addingTimeInterval(10 * 60)
            : cal.date(byAdding: .day, value: Int(interval), to: cal.startOfDay(for: Date()))!.addingTimeInterval(4 * 3600)
        _ = try? db?.execute("UPDATE spell_cards SET due=?, interval=?, reps=?, lapses=?, last_error=COALESCE(?,last_error) WHERE key=?",
                             [due.timeIntervalSince1970, interval, reps, lapses, error?.rawValue, c.key])
        _ = try? db?.execute("INSERT INTO spell_log(key,at,correct,answer) VALUES(?,?,?,?)",
                             [c.key, Date().timeIntervalSince1970, correct ? 1 : 0, answer])
    }

    func spellStats() -> (total: Int, learned: Int, today: Int) {
        let total: Int = db?.scalar("SELECT COUNT(*) FROM spell_cards") ?? 0
        let learned: Int = db?.scalar("SELECT COUNT(*) FROM spell_cards WHERE reps>=3") ?? 0
        let today: Int = db?.scalar("SELECT COUNT(*) FROM spell_log WHERE at>=?",
                                    [Calendar.current.startOfDay(for: Date()).timeIntervalSince1970]) ?? 0
        return (total, learned, today)
    }

    func attemptedUnits() -> Set<String> {
        guard let rows = try? db?.query("SELECT DISTINCT unit_id FROM attempts") else { return [] }
        return Set(rows.compactMap { $0.string("unit_id") })
    }

    // MARK: 作答

    func saveAttempt(id: String, unitId: String, channel: String, title: String, started: Date, finished: Date,
                     outcomes: [QuestionOutcome], retest: RetestSpec? = nil, repeated: Bool = false) {
        guard let db else { return }
        let previous = (try? db.query("SELECT q_number,correct FROM responses WHERE attempt_id=?", [id])) ?? []
        let wrong = Set(previous.filter { $0.int("correct") == 0 }.compactMap { $0.string("q_number") })
        let correct = outcomes.filter(\.isCorrect).count
        _ = try? db.execute("INSERT OR REPLACE INTO attempts VALUES(?,?,?,?,?,?,?,?,?)",
                        [id, unitId, channel, title, started.timeIntervalSince1970, finished.timeIntervalSince1970,
                         Int(finished.timeIntervalSince(started)), correct, outcomes.count])
        if let retest {
            _ = try? db.execute("INSERT OR REPLACE INTO retests VALUES(?,?,?,?,?)",
                                [id, retest.correct, retest.total, retest.days, repeated])
        }
        for o in outcomes {
            _ = try? db.execute("INSERT OR REPLACE INTO responses VALUES(?,?,?,?,?,?,?,?,?,?)",
                            [id, unitId, o.qNumber, o.user, o.right, o.isCorrect ? 1 : 0, o.typeKey, o.typeName,
                             channel, finished.timeIntervalSince1970])
            let key = "\(unitId)#\(o.qNumber)"
            if wrong.contains(o.qNumber) {
                // An unchanged recheck must not reset a learner's scheduled reviews.
                if o.isCorrect {
                    let otherMisses: Int = db.scalar("SELECT count(*) FROM responses WHERE unit_id=? AND q_number=? AND correct=0", [unitId,o.qNumber]) ?? 0
                    let reviewMisses: Int = db.scalar("SELECT count(*) FROM review_log WHERE key=? AND correct=0", [key]) ?? 0
                    if otherMisses + reviewMisses == 0 {
                        _ = try? db.execute("DELETE FROM cards WHERE key=?", [key])
                    } else {
                        _ = try? db.execute("UPDATE cards SET lapses=MAX(0,lapses-1) WHERE key=?", [key])
                    }
                }
                continue
            }
            if !o.isCorrect && o.hasKey {
                // 做错：进入错题本，明天复习
                _ = try? db.execute("""
                    INSERT INTO cards(key,unit_id,q_number,channel,type_key,type_name,title,due,interval,ease,reps,lapses,last_answer,mastered,created_at)
                    VALUES(?,?,?,?,?,?,?,?,1,2.3,0,1,?,0,?)
                    ON CONFLICT(key) DO UPDATE SET due=excluded.due, interval=1, reps=0, lapses=lapses+1,
                      last_answer=excluded.last_answer, mastered=0
                    """, [key, unitId, o.qNumber, channel, o.typeKey, o.typeName, title,
                          Scheduler.startOfTomorrow.timeIntervalSince1970, o.user, Date().timeIntervalSince1970])
                noteSpellingSlip(unitId: unitId, qNumber: o.qNumber, channel: channel, user: o.user, key: o.right, at: finished)
            }
        }
    }

    func progress() -> [String: UnitProgress] {
        guard let db, let rows = try? db.query("""
            SELECT unit_id, COUNT(*) AS n, MAX(CAST(correct AS REAL)/MAX(total,1)) AS best,
              (SELECT CAST(a2.correct AS REAL)/MAX(a2.total,1) FROM attempts a2 WHERE a2.unit_id=a.unit_id AND a2.id NOT IN (SELECT attempt_id FROM retests) ORDER BY finished_at DESC LIMIT 1) AS last,
              MAX(finished_at) AS last_at
            FROM attempts a WHERE a.id NOT IN (SELECT attempt_id FROM retests) GROUP BY unit_id
            """) else { return [:] }
        var out: [String: UnitProgress] = [:]
        for r in rows {
            guard let u = r.string("unit_id") else { continue }
            out[u] = UnitProgress(attempts: r.int("n") ?? 0, best: r.double("best") ?? 0, last: r.double("last") ?? 0,
                                  lastAt: Date(timeIntervalSince1970: r.double("last_at") ?? 0))
        }
        return out
    }

    func recentAttempts(limit: Int = 20) -> [AttemptRecord] {
        guard let db, let rows = try? db.query("SELECT * FROM attempts ORDER BY finished_at DESC LIMIT \(limit)") else { return [] }
        return rows.map(Self.attempt)
    }

    static func attempt(_ row: SQLiteDB.Row) -> AttemptRecord {
        AttemptRecord(id: row.string("id") ?? "", unitId: row.string("unit_id") ?? "", channel: row.string("channel") ?? "",
                          title: row.string("title") ?? "", startedAt: Date(timeIntervalSince1970: row.double("started_at") ?? 0),
                          duration: row.int("duration") ?? 0, correct: row.int("correct") ?? 0, total: row.int("total") ?? 0)
    }

    func lastResponses(unitId: String) -> [String: String] {
        guard let db, let attempt: String = db.scalar("SELECT id FROM attempts WHERE unit_id=? AND id NOT IN (SELECT attempt_id FROM retests) ORDER BY finished_at DESC LIMIT 1", [unitId]),
              let rows = try? db.query("SELECT q_number, user_answer FROM responses WHERE attempt_id=?", [attempt]) else { return [:] }
        var out: [String: String] = [:]
        for r in rows { if let q = r.string("q_number") { out[q] = r.string("user_answer") ?? "" } }
        return out
    }

    // MARK: 错题本

    private func card(_ r: SQLiteDB.Row) -> ReviewCard {
        ReviewCard(key: r.string("key") ?? "", unitId: r.string("unit_id") ?? "", qNumber: r.string("q_number") ?? "",
                   channel: r.string("channel") ?? "", typeKey: r.string("type_key") ?? "", typeName: r.string("type_name") ?? "",
                   title: r.string("title") ?? "", due: Date(timeIntervalSince1970: r.double("due") ?? 0),
                   interval: r.double("interval") ?? 1, ease: r.double("ease") ?? 2.3, reps: r.int("reps") ?? 0,
                   lapses: r.int("lapses") ?? 0, lastAnswer: r.string("last_answer"), mastered: (r.int("mastered") ?? 0) != 0)
    }

    func dueCards(now: Date = Date()) -> [ReviewCard] {
        guard let db, let rows = try? db.query("SELECT * FROM cards WHERE mastered=0 AND due<=? ORDER BY due, key",
                                              [now.timeIntervalSince1970]) else { return [] }
        return rows.map(card)
    }

    func allCards() -> [ReviewCard] {
        guard let db, let rows = try? db.query("SELECT * FROM cards ORDER BY mastered, due") else { return [] }
        return rows.map(card)
    }

    func review(_ c: ReviewCard, correct: Bool, answer: String) {
        guard let db else { return }
        let next = Scheduler.next(c, correct: correct)
        _ = try? db.execute("UPDATE cards SET due=?, interval=?, ease=?, reps=?, lapses=?, last_answer=?, mastered=? WHERE key=?",
                        [next.due.timeIntervalSince1970, next.interval, next.ease, next.reps, next.lapses, answer,
                         next.mastered ? 1 : 0, c.key])
        _ = try? db.execute("INSERT INTO review_log(key,at,correct,answer) VALUES(?,?,?,?)",
                        [c.key, Date().timeIntervalSince1970, correct ? 1 : 0, answer])
    }

    /// 暂时做不了的错题（本机缺题目或答案）推到明天，不记复习结果，也不改间隔
    func postpone(_ key: String) {
        _ = try? db?.execute("UPDATE cards SET due=? WHERE key=? AND mastered=0",
                             [Scheduler.startOfTomorrow.timeIntervalSince1970, key])
    }

    func setMastered(_ key: String, _ mastered: Bool) {
        _ = try? db?.execute("UPDATE cards SET mastered=?, due=? WHERE key=?",
                         [mastered ? 1 : 0, Date().timeIntervalSince1970, key])
    }

    func reviewsToday() -> Int {
        db?.scalar("SELECT COUNT(*) FROM review_log WHERE at>=?", [Calendar.current.startOfDay(for: Date()).timeIntervalSince1970]) ?? 0
    }

    // MARK: 统计

    func typeStats() -> [TypeStat] {
        guard let db, let rows = try? db.query("""
            SELECT channel, type_key, MAX(type_name) AS type_name, SUM(correct) AS c, COUNT(*) AS n
            FROM responses GROUP BY channel, type_key ORDER BY channel, n DESC
            """) else { return [] }
        return rows.map {
            TypeStat(typeKey: $0.string("type_key") ?? "", typeName: $0.string("type_name") ?? "", channel: $0.string("channel") ?? "",
                     correct: $0.int("c") ?? 0, total: $0.int("n") ?? 0)
        }
    }

    func dayStats(days: Int = 30) -> [DayStat] {
        let cal = Calendar.current
        let start = cal.date(byAdding: .day, value: -(days - 1), to: cal.startOfDay(for: Date()))!
        var buckets: [Date: DayStat] = [:]
        for i in 0..<days {
            let d = cal.date(byAdding: .day, value: i, to: start)!
            buckets[d] = DayStat(day: d, minutes: 0, questions: 0, correct: 0)
        }
        if let db, let rows = try? db.query("SELECT finished_at, duration, correct, total FROM attempts WHERE finished_at>=?",
                                            [start.timeIntervalSince1970]) {
            for r in rows {
                let d = cal.startOfDay(for: Date(timeIntervalSince1970: r.double("finished_at") ?? 0))
                buckets[d]?.minutes += Double(r.int("duration") ?? 0) / 60
                buckets[d]?.questions += r.int("total") ?? 0
                buckets[d]?.correct += r.int("correct") ?? 0
            }
        }
        if let db, let rows = try? db.query("SELECT at, correct FROM review_log WHERE at>=?", [start.timeIntervalSince1970]) {
            for r in rows {
                let d = cal.startOfDay(for: Date(timeIntervalSince1970: r.double("at") ?? 0))
                buckets[d]?.questions += 1
                buckets[d]?.correct += r.int("correct") ?? 0
            }
        }
        return buckets.values.sorted { $0.day < $1.day }
    }

    func streak() -> Int { learningStreak(on: Date()) }

    func totals() -> (attempts: Int, questions: Int, correct: Int, minutes: Int) {
        guard let db, let r = try? db.query("SELECT COUNT(*) AS a, COALESCE(SUM(total),0) AS q, COALESCE(SUM(correct),0) AS c, COALESCE(SUM(duration),0) AS s FROM attempts").first
        else { return (0, 0, 0, 0) }
        return (r.int("a") ?? 0, r.int("q") ?? 0, r.int("c") ?? 0, (r.int("s") ?? 0) / 60)
    }

    // MARK: 写作草稿

    func draft(_ unitId: String) -> (text: String, seconds: Int, done: Bool)? {
        guard let r = try? db?.query("SELECT text, seconds, done FROM drafts WHERE unit_id=?", [unitId]).first else { return nil }
        return (r.string("text") ?? "", r.int("seconds") ?? 0, (r.int("done") ?? 0) != 0)
    }

    func saveDraft(_ unitId: String, text: String, seconds: Int, done: Bool) {
        let words = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
        if done && words > 0 {
            _ = try? db?.execute("INSERT OR IGNORE INTO writing_days VALUES(?,?)", [unitId, Calendar.current.startOfDay(for: Date())])
        }
        _ = try? db?.execute("INSERT OR REPLACE INTO drafts VALUES(?,?,?,?,?,?)",
                         [unitId, text, words, seconds, Date().timeIntervalSince1970, done ? 1 : 0])
    }

    func writingDone() -> Set<String> {
        guard let rows = try? db?.query("SELECT unit_id FROM drafts WHERE done=1 AND words>0 UNION SELECT unit_id FROM writing_days") else { return [] }
        return Set(rows.compactMap { $0.string("unit_id") })
    }

    func addDispute(unitId: String, qNumber: String, note: String) {
        _ = try? db?.execute("INSERT INTO disputes VALUES(?,?,?,?)", [unitId, qNumber, Date().timeIntervalSince1970, note])
    }
}
