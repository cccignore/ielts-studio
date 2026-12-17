import Foundation

extension StudyStore {
    /// Calendar days rather than elapsed hours keep the rolling counts correct
    /// across midnight and daylight-saving changes. No short task feeds band estimates.
    func breakActivity(on date: Date = Date()) throws -> BreakActivity {
        let cal = Calendar.current
        let today = cal.startOfDay(for: date)
        guard let db, let start = cal.date(byAdding: .day, value: -6, to: today),
              let yesterday = cal.date(byAdding: .day, value: -1, to: today) else {
            throw SQLiteDB.DBError.open("无法读取最近的学习记录")
        }
        let rows = try db.query("""
            WITH events(subject,kind,at) AS (
              SELECT subject,'brief',finished FROM daily_briefs
              UNION ALL SELECT 'reading','warmup',day FROM daily_warmups
              UNION ALL SELECT 'listening','audio',at FROM dictation
              UNION ALL SELECT 'listening','audio',at FROM dictation_history
              UNION ALL SELECT channel,'exam',finished_at FROM attempts WHERE total>0
              UNION ALL SELECT 'writing','essay',day FROM writing_days
              UNION ALL SELECT 'writing','essay',updated_at FROM drafts WHERE done=1 AND words>0
              UNION ALL SELECT 'speaking','talk',started_at FROM (\(Self.speakingActivity))
              UNION ALL SELECT '', 'words',finished FROM word_rounds
              UNION ALL SELECT '', 'applied',finished FROM word_use_rounds
              UNION ALL SELECT '', 'wordReview',at FROM word_reviews
              UNION ALL SELECT '', 'mistakes',at FROM review_log
              UNION ALL SELECT '', 'notebook',at FROM vocab_log
              UNION ALL SELECT '', 'spell',at FROM spell_log
              UNION ALL SELECT '', 'spell',at FROM letter_log
            )
            SELECT subject,kind,at FROM events WHERE at BETWEEN ? AND ?
            """, [start, date])
        var result = BreakActivity()
        var days = [BriefSubject: Set<Date>]()
        var wordDays = Set<Date>()
        var reviewedYesterday = false
        for row in rows {
            guard let stamp = row.double("at"), let kind = row.string("kind") else { continue }
            let day = cal.startOfDay(for: Date(timeIntervalSince1970: stamp))
            let subject = BriefSubject(rawValue: row.string("subject") ?? "")
            if let subject { days[subject, default: []].insert(day) }
            if kind == "words" || kind == "applied" || kind == "wordReview" { wordDays.insert(day) }
            if day == yesterday && subject == nil { reviewedYesterday = true }
            // Reviews inside an unfinished vocabulary round affect rotation only.
            guard day == today, kind != "wordReview" else { continue }
            if let subject { result.practiced.insert(subject) }
            switch kind {
            case "brief":
                if let subject { result.today[.skill(subject), default: 0] += 1 }
            case "warmup": result.today[.warmup, default: 0] += 1
            case "words": result.today[.words, default: 0] += 1
            case "applied": result.today[.applied, default: 0] += 1
            case "mistakes": result.today[.mistakes, default: 0] += 1
            case "notebook": result.today[.notebook, default: 0] += 1
            case "spell": result.today[.spelling, default: 0] += 1
            default: result.otherPractice = true
            }
        }
        result.reviewOnlyYesterday = reviewedYesterday && !days.values.contains { $0.contains(yesterday) }
        result.wordDays = wordDays.count
        result.days = days.mapValues(\.count)
        result.lastDay = days.compactMapValues { $0.max() }
        for row in try db.query("SELECT subject,MIN(minutes) AS minutes FROM daily_briefs WHERE finished IS NULL GROUP BY subject") {
            if let subject = BriefSubject(rawValue: row.string("subject") ?? "") {
                result.drafts[subject] = row.int("minutes")
            }
        }
        return result
    }

    func currentBrief(_ subject: BriefSubject, minutes: Int, useAI: Bool = true,
                      on date: Date = Date()) throws -> BriefRound {
        guard let db else { throw SQLiteDB.DBError.open("无法读取短练") }
        if let row = try db.query("""
            SELECT state FROM daily_briefs WHERE subject=? AND minutes=? AND finished IS NULL
            """, [subject.rawValue, minutes]).first, let raw = row.string("state") {
            return try JSONDecoder().decode(BriefRound.self, from: Data(raw.utf8))
        }
        let prompts = try selectBriefPrompts(subject, minutes: minutes, useAI: useAI, on: date)
        guard let round = BriefRound.assemble(subject, minutes: minutes, prompts: prompts) else {
            throw SQLiteDB.DBError.open("没有找到可用的短练题，请检查内置题库。")
        }
        return round
    }

    @discardableResult
    func saveBrief(_ state: BriefRound, finish: Bool, at date: Date = Date()) throws -> BriefRound {
        guard let db, !state.completed, !finish || state.canFinish else {
            throw SQLiteDB.DBError.step("请先完成本轮练习。")
        }
        var next = state
        next.completed = finish
        next.version += 1
        let raw = String(decoding: try JSONEncoder().encode(next), as: UTF8.self)
        let stamp = finish ? date : nil
        var changes = [SQLiteDB.Change]()
        if state.version == 0 {
            changes.append(("""
                INSERT OR IGNORE INTO daily_briefs(id,subject,minutes,state,version,finished) VALUES(?,?,?,?,?,?)
                """, [state.id, state.subject.rawValue, state.minutes, raw, next.version, stamp]))
            // Claim at first save, together with the draft. Opening and closing a sheet costs no questions.
            for prompt in state.prompts where prompt.source != nil {
                changes.append(("UPDATE brief_pool SET used_by=? WHERE fingerprint=? AND used_by IS NULL",
                                [state.id, prompt.fingerprint]))
            }
        } else {
            changes.append(("""
                UPDATE daily_briefs SET state=?,version=?,finished=? WHERE id=? AND version=? AND finished IS NULL
                """, [raw, next.version, stamp, state.id, state.version]))
        }
        try db.commitChanges(changes, conflict: "本轮已在其他窗口更新，请返回今日页后继续。")
        return next
    }

    /// A self-report or a disputed key may change after grading, never the completion timestamp.
    func updateBriefFeedback(_ state: BriefRound, rating: BriefRating? = nil, exclude: Bool = false) throws -> BriefRound {
        guard let db, state.revealed, (state.correct == nil ? rating != nil && !exclude : rating == nil && exclude)
        else { throw SQLiteDB.DBError.step("请先检查本题。") }
        var next = state
        if exclude { next.excluded = (next.excluded ?? []).union([next.index]) }
        else { next.rating = rating }
        if !state.completed { return try saveBrief(next, finish: false) }
        next.version += 1
        let raw = String(decoding: try JSONEncoder().encode(next), as: UTF8.self)
        guard try db.execute("""
            UPDATE daily_briefs SET state=?,version=? WHERE id=? AND version=? AND finished IS NOT NULL
            """, [raw, next.version, next.id, state.version]) == 1 else {
            throw SQLiteDB.DBError.step("本轮已在其他窗口更新。")
        }
        return next
    }
}
