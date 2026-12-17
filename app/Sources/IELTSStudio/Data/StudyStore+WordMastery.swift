import Foundation

extension StudyStore {
    /// Derive profiles from the event log. Earlier builds only recorded mode or phase.
    /// A combined FSRS grade must never be treated as an additional test.
    func wordMastery(on now: Date) throws -> [String: WordMastery] {
        guard let db else { throw SQLiteDB.DBError.open("无法读取词汇掌握情况") }
        let rows = try db.query("""
            SELECT s.word,s.at,s.grade,s.phase,d.exercise,d.skill,s.rowid AS sequence
            FROM word_steps s LEFT JOIN word_skill_steps d USING(round_id,step)
            WHERE s.at<=? AND s.grade>=0 AND s.phase NOT IN ('retry','retryContext')
            UNION ALL
            SELECT r.word,r.at,r.grade,NULL,
              CASE r.mode WHEN 'spell' THEN 'dictation' WHEN 'recall' THEN 'meaning' WHEN 'context' THEN 'initial' END,
              NULL,r.id
            FROM word_reviews r WHERE r.at<=? AND NOT EXISTS
              (SELECT 1 FROM word_steps s WHERE s.word=r.word AND s.at=r.at)
            ORDER BY at,sequence
            """, [now, now])
        var result = [String: WordMastery]()
        for row in rows {
            guard let key = row.string("word"), WordBank.shared.byWord[key] != nil,
                  let grade = row.int("grade"), let stamp = row.double("at"),
                  let task = WordExercise(rawValue: row.string("exercise") ?? "")
                    ?? WordStage(rawValue: row.string("phase") ?? "").map(WordExercise.original)
            else { continue }
            let skill = WordSkill(rawValue: row.string("skill") ?? "") ?? task.skill
            result[key, default: WordMastery(word: key)].record(task, skill: skill, grade: grade,
                                                                 at: Date(timeIntervalSince1970: stamp))
        }
        return result
    }
}
