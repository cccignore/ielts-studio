import Foundation

/// Practice done alongside the whole-passage goals in DayProgress.
struct DailyActivity {
    var speakingCount = 0
    var wrongCount = 0
    var vocabCount = 0
    var spellCount = 0
    var dictationCount = 0
    var retestCount = 0
    var streak = 0
    var writingDrafts: [String] = []
}

extension StudyStore {
    // Opening a session or hearing only the examiner does not count as speaking.
    // A graded recording can be valid even when transcription failed.
    static let speakingActivity = """
        SELECT started_at FROM speaking_sessions
        WHERE overall > 0 OR EXISTS (
            SELECT 1 FROM json_each(CASE WHEN json_valid(transcript) THEN transcript ELSE '[]' END) t
            WHERE CASE WHEN t.type='object' THEN
                json_extract(t.value,'$.role')='candidate'
                AND length(trim(json_extract(t.value,'$.text'),char(9,10,13,32)))>0
            END
        )
        """

    func dailyActivity(on date: Date = Date()) -> DailyActivity {
        guard let db, let day = Calendar.current.dateInterval(of: .day, for: date) else { return .init() }
        let counts = try? db.query("""
            SELECT
                (SELECT COUNT(*) FROM (\(Self.speakingActivity)) WHERE started_at>=?1 AND started_at<?2) speaking,
                (SELECT COUNT(DISTINCT key) FROM review_log WHERE at>=?1 AND at<?2) wrong,
                (SELECT COUNT(DISTINCT key) FROM vocab_log WHERE at>=?1 AND at<?2) vocab,
                (SELECT COUNT(DISTINCT key) FROM spell_log WHERE at>=?1 AND at<?2)
                  + (SELECT COUNT(*) FROM letter_log WHERE at>=?1 AND at<?2) spelling,
                (SELECT COUNT(*) FROM (
                    SELECT unit_id,sentence_index FROM dictation WHERE at>=?1 AND at<?2
                    UNION SELECT unit_id,sentence_index FROM dictation_history WHERE at>=?1 AND at<?2
                )) sentences,
                (SELECT COUNT(DISTINCT a.unit_id) FROM retests t JOIN attempts a ON a.id=t.attempt_id
                    WHERE t.repeated=0 AND a.finished_at>=?1 AND a.finished_at<?2) retests
            """, [day.start,day.end]).first
        let drafts = try? db.query("""
            SELECT unit_id FROM drafts WHERE words>0 AND done=0 ORDER BY updated_at DESC, rowid DESC
            """)
        return DailyActivity(
            speakingCount: counts?.int("speaking") ?? 0,
            wrongCount: counts?.int("wrong") ?? 0,
            vocabCount: counts?.int("vocab") ?? 0,
            spellCount: counts?.int("spelling") ?? 0,
            dictationCount: counts?.int("sentences") ?? 0,
            retestCount: counts?.int("retests") ?? 0,
            streak: learningStreak(on: date),
            writingDrafts: drafts?.compactMap { $0.string("unit_id") } ?? []
        )
    }

    func learningStreak(on date: Date) -> Int {
        guard let db, let day = Calendar.current.dateInterval(of: .day, for: date) else { return 0 }
        // Aggregate local calendar dates in SQLite, avoiding the old 120-day cap
        // and the cost of loading every individual practice event into Swift.
        let rows = try? db.query("""
            WITH events(at) AS (
                SELECT finished_at FROM attempts WHERE total>0
                UNION ALL SELECT day FROM writing_days
                UNION ALL SELECT updated_at FROM drafts WHERE done=1 AND words>0
                UNION ALL SELECT at FROM review_log
                UNION ALL SELECT at FROM vocab_log
                UNION ALL SELECT at FROM word_reviews
                UNION ALL SELECT at FROM word_steps
                UNION ALL SELECT at FROM word_use_steps
                UNION ALL SELECT at FROM spell_log
                UNION ALL SELECT at FROM letter_log
                UNION ALL SELECT at FROM dictation
                UNION ALL SELECT at FROM dictation_history
                UNION ALL \(Self.speakingActivity)
                UNION ALL SELECT day FROM daily_warmups
                UNION ALL SELECT finished FROM daily_briefs WHERE finished IS NOT NULL
            )
            SELECT DISTINCT CAST(julianday(date(?1,'unixepoch','localtime')) -
                           julianday(date(CAST(at AS INTEGER),'unixepoch','localtime')) AS INTEGER) AS ago
            FROM events WHERE at<?2 ORDER BY ago
            """, [day.start, day.end])
        let active = rows?.compactMap { $0.int("ago") } ?? []
        guard let first = active.first, first == 0 || first == 1 else { return 0 }
        return active.enumerated().prefix { index, ago in ago == first + index }.count
    }
}
