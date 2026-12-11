import Foundation

/// 复习时的自评
enum VocabGrade: Int, CaseIterable {
    case again, hard, good, easy
    var title: String {
        switch self {
        case .again: return "不认识"
        case .hard: return "模糊"
        case .good: return "认识"
        case .easy: return "太简单"
        }
    }
}

extension StudyStore {
    // MARK: 收词

    /// 加入单词本。已有的词只追加来源；已掌握的词再次被收集，说明又忘了，重新进入复习。
    @discardableResult
    func addVocab(key: String, word: String, entry: Lexicon.Entry?, brief: String?, capture c: VocabCapture) -> (isNew: Bool, sourceId: Int64?) {
        let now = Date().timeIntervalSince1970
        let existed: Int = db?.scalar("SELECT COUNT(*) FROM vocab WHERE key=?", [key]) ?? 0
        if existed == 0 {
            _ = try? db?.execute("""
                INSERT INTO vocab(key,word,phonetic,brief,definition,note,due,interval,reps,lapses,mastered,created_at,updated_at)
                VALUES(?,?,?,?,?,'',?,0,0,0,0,?,?)
                """, [key, word, entry?.phonetic, brief ?? entry?.brief, entry?.raw, now, now, now])
        } else {
            _ = try? db?.execute("UPDATE vocab SET mastered=0, due=MIN(due, ?), updated_at=? WHERE key=? AND mastered=1",
                                 [now, now, key])
        }
        _ = try? db?.execute("""
            INSERT OR IGNORE INTO vocab_sources(key,form,unit_id,channel,title,part,q_number,sentence_index,sentence,kind,audio_start,audio_end,at)
            VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)
            """, [key, Lexicon.clean(c.text), c.unitId, c.channel, c.title, c.part, c.qNumber, c.sentenceIndex,
                  c.sentence ?? "", c.kind.rawValue, c.audioStart, c.audioEnd, now])
        let sid: Int? = db?.scalar("""
            SELECT id FROM vocab_sources WHERE key=? AND unit_id=? AND sentence_index=? AND q_number=? AND kind=?
            """, [key, c.unitId, c.sentenceIndex, c.qNumber, c.kind.rawValue])
        return (existed == 0, sid.map(Int64.init))
    }

    /// 撤销刚才的收词：删掉这条来源；词条没有别的来源时一并删除
    func undoVocab(key: String, sourceId: Int64?, wasNew: Bool) {
        if let sourceId { _ = try? db?.execute("DELETE FROM vocab_sources WHERE id=?", [sourceId]) }
        if wasNew { deleteVocab(key) }
    }

    func deleteVocab(_ key: String) {
        _ = try? db?.execute("DELETE FROM vocab_sources WHERE key=?", [key])
        _ = try? db?.execute("DELETE FROM vocab_log WHERE key=?", [key])
        _ = try? db?.execute("DELETE FROM vocab WHERE key=?", [key])
    }

    func deleteVocabSource(_ id: Int64) {
        _ = try? db?.execute("DELETE FROM vocab_sources WHERE id=?", [id])
    }

    // MARK: 查询

    func vocabItems() -> [VocabItem] {
        guard let rows = try? db?.query("""
            SELECT v.*, COUNT(s.id) AS n, GROUP_CONCAT(DISTINCT s.channel) AS chans, GROUP_CONCAT(DISTINCT s.kind) AS kinds
            FROM vocab v LEFT JOIN vocab_sources s ON s.key=v.key
            GROUP BY v.key ORDER BY v.created_at DESC
            """) else { return [] }
        return rows.map(vocab)
    }

    func vocabItem(_ key: String) -> VocabItem? {
        guard let r = try? db?.query("""
            SELECT v.*, COUNT(s.id) AS n, GROUP_CONCAT(DISTINCT s.channel) AS chans, GROUP_CONCAT(DISTINCT s.kind) AS kinds
            FROM vocab v LEFT JOIN vocab_sources s ON s.key=v.key WHERE v.key=? GROUP BY v.key
            """, [key]).first else { return nil }
        return vocab(r)
    }

    private func vocab(_ r: SQLiteDB.Row) -> VocabItem {
        let set: (String) -> Set<String> = { Set((r.string($0) ?? "").split(separator: ",").map(String.init).filter { !$0.isEmpty }) }
        return VocabItem(key: r.string("key") ?? "", word: r.string("word") ?? "", phonetic: r.string("phonetic"),
                         brief: r.string("brief"), definition: r.string("definition"), note: r.string("note") ?? "",
                         due: Date(timeIntervalSince1970: r.double("due") ?? 0), interval: r.double("interval") ?? 0,
                         reps: r.int("reps") ?? 0, lapses: r.int("lapses") ?? 0, mastered: (r.int("mastered") ?? 0) == 1,
                         createdAt: Date(timeIntervalSince1970: r.double("created_at") ?? 0),
                         sourceCount: r.int("n") ?? 0, channels: set("chans"), kinds: set("kinds"))
    }

    func vocabSources(_ key: String) -> [VocabSource] {
        guard let rows = try? db?.query("SELECT * FROM vocab_sources WHERE key=? ORDER BY at DESC", [key]) else { return [] }
        return rows.map(vocabSource)
    }

    func allVocabSources() -> [String: [VocabSource]] {
        guard let rows = try? db?.query("SELECT * FROM vocab_sources ORDER BY at DESC") else { return [:] }
        return Dictionary(grouping: rows.map(vocabSource), by: \.key)
    }

    private func vocabSource(_ r: SQLiteDB.Row) -> VocabSource {
        VocabSource(id: Int64(r.int("id") ?? 0), key: r.string("key") ?? "", form: r.string("form") ?? "",
                    unitId: r.string("unit_id") ?? "", channel: r.string("channel") ?? "", title: r.string("title") ?? "",
                    part: r.string("part") ?? "", qNumber: r.string("q_number") ?? "",
                    sentenceIndex: r.int("sentence_index") ?? -1, sentence: r.string("sentence") ?? "",
                    kind: VocabSource.Kind(rawValue: r.string("kind") ?? "") ?? .manual,
                    audioStart: r.double("audio_start"), audioEnd: r.double("audio_end"),
                    at: Date(timeIntervalSince1970: r.double("at") ?? 0))
    }

    /// 本篇已收的词（复盘页里给这些词加下划线）
    func vocabKeys(unitId: String) -> Set<String> {
        guard let rows = try? db?.query("SELECT DISTINCT key FROM vocab_sources WHERE unit_id=?", [unitId]) else { return [] }
        return Set(rows.compactMap { $0.string("key") })
    }

    /// 原文里要加下划线的词：单词本里所有词条和它们被收集时的原词形
    func vocabMarks() -> Set<String> {
        var out = Set<String>()
        for r in (try? db?.query("SELECT key FROM vocab")) ?? [] { if let k = r.string("key") { out.insert(k) } }
        for r in (try? db?.query("SELECT DISTINCT form FROM vocab_sources")) ?? [] {
            if let f = r.string("form"), !f.isEmpty { out.insert(Lexicon.key(f)) }
        }
        return out
    }

    func allVocabKeys() -> Set<String> {
        guard let rows = try? db?.query("SELECT key FROM vocab") else { return [] }
        return Set(rows.compactMap { $0.string("key") })
    }

    func vocabDueCount() -> Int {
        db?.scalar("SELECT COUNT(*) FROM vocab WHERE mastered=0 AND due<=?", [Date().timeIntervalSince1970]) ?? 0
    }

    func vocabStats() -> (total: Int, due: Int, mastered: Int, today: Int) {
        let total: Int = db?.scalar("SELECT COUNT(*) FROM vocab") ?? 0
        let mastered: Int = db?.scalar("SELECT COUNT(*) FROM vocab WHERE mastered=1") ?? 0
        let today: Int = db?.scalar("SELECT COUNT(DISTINCT key) FROM vocab_log WHERE at>=?",
                                    [Calendar.current.startOfDay(for: Date()).timeIntervalSince1970]) ?? 0
        return (total, vocabDueCount(), mastered, today)
    }

    // MARK: 编辑

    func setVocabNote(_ key: String, _ note: String) {
        _ = try? db?.execute("UPDATE vocab SET note=?, updated_at=? WHERE key=?", [note, Date().timeIntervalSince1970, key])
    }

    func setVocabBrief(_ key: String, _ brief: String) {
        _ = try? db?.execute("UPDATE vocab SET brief=?, updated_at=? WHERE key=?", [brief, Date().timeIntervalSince1970, key])
    }

    func setVocabMastered(_ key: String, _ mastered: Bool) {
        let now = Date().timeIntervalSince1970
        _ = try? db?.execute("UPDATE vocab SET mastered=?, due=CASE WHEN ?=0 THEN ? ELSE due END, updated_at=? WHERE key=?",
                             [mastered ? 1 : 0, mastered ? 1 : 0, now, now, key])
    }

    // MARK: 复习

    /// 间隔：新词认识 1 天，之后约 ×2.5；不认识 10 分钟后再来；间隔超过 60 天视为掌握
    func reviewVocab(_ item: VocabItem, grade: VocabGrade, mode: String, answer: String = "") {
        let cal = Calendar.current
        let (interval, reps, lapses) = VocabSchedule.next(item, grade)
        let due = interval == 0 ? Date().addingTimeInterval(10 * 60)
            : cal.date(byAdding: .day, value: Int(interval), to: cal.startOfDay(for: Date()))!.addingTimeInterval(4 * 3600)
        let mastered = interval >= 60
        _ = try? db?.execute("UPDATE vocab SET due=?, interval=?, reps=?, lapses=?, mastered=?, updated_at=? WHERE key=?",
                             [due.timeIntervalSince1970, interval, reps, lapses, mastered ? 1 : 0, Date().timeIntervalSince1970, item.key])
        _ = try? db?.execute("INSERT INTO vocab_log(key,at,mode,grade,answer) VALUES(?,?,?,?,?)",
                             [item.key, Date().timeIntervalSince1970, mode, grade.rawValue, answer])
    }
}
