import Foundation

extension StudyStore {
    /// A single append stores both the event and its resulting FSRS state. The original
    /// notebook is intentionally separate, including manually edited definitions.
    @discardableResult
    func gradeWord(_ word: String, previous: WordMemory?, grade: VocabGrade,
                   mode: VocabReviewMode, seconds: Double, at now: Date = Date()) throws -> WordMemory {
        guard let db else { throw SQLiteDB.DBError.open("无法保存背词记录") }
        let next = WordMemory.next(previous, grade: grade, at: now)
        let change = wordGradeChange(word, previous: previous, grade: grade, mode: mode.rawValue,
                                     seconds: seconds, at: now, next: next)
        let changed = try db.execute(change.sql, change.values)
        guard changed == 1 else { throw SQLiteDB.DBError.step("学习进度已更新，请返回后继续") }
        return next
    }

    func wordGradeChange(_ word: String, previous: WordMemory?, grade: VocabGrade, mode: String,
                         seconds: Double, at now: Date, next: WordMemory) -> SQLiteDB.Change {
        ("""
            INSERT INTO word_reviews(word,at,grade,mode,seconds,fresh,stability,difficulty,due)
            SELECT ?1,?2,?3,?4,?5,?6,?7,?8,?9
            WHERE (SELECT at FROM word_reviews WHERE word=?1 ORDER BY id DESC LIMIT 1) IS ?10
            """, [word,now,grade.rawValue,mode,min(360, max(0, seconds)),previous == nil,
                  next.stability,next.difficulty,next.due,previous?.reviewed])
    }

    func wordDay(minutes: Int, exam: Date? = nil, on date: Date = Date(), start: Bool = false,
                 bank: WordBank = .shared) throws -> WordDay {
        let cal = Calendar.current
        let today = cal.startOfDay(for: date)
        guard let db, let week = cal.date(byAdding: .day, value: -7, to: today) else {
            throw SQLiteDB.DBError.open("无法读取背词记录")
        }
        guard !bank.entries.isEmpty else { throw SQLiteDB.DBError.open("未找到内置词库，请重新安装应用") }

        let latest = try db.query("""
            SELECT word,at,stability,difficulty,due FROM word_reviews
            WHERE id IN (SELECT MAX(id) FROM word_reviews GROUP BY word)
            """)
        var memory = [String: WordMemory]()
        for row in latest {
            guard let key = row.string("word"), bank.byWord[key] != nil,
                  let stamp = row.double("at"), let stability = row.double("stability"),
                  let difficulty = row.double("difficulty"), let due = row.double("due") else { continue }
            memory[key] = WordMemory(reviewed: Date(timeIntervalSince1970: stamp), stability: stability,
                                     difficulty: difficulty, due: Date(timeIntervalSince1970: due))
        }
        let ranked = memory.compactMap { key, state -> (String,Double,Date)? in
            guard state.due <= date else { return nil }
            let probability = state.retrievability(after: state.days(to: date))
            return (key, state.days(to: date) == 0 ? 0 : probability, state.due)
        }.sorted { ($0.1, $0.2, $0.0) < ($1.1, $1.2, $1.0) }
        let due = ranked.map { $0.0 }
        let fresh = (wordPool ?? bank.entries.map(\.word)).lazy.filter { memory[$0] == nil && bank.byWord[$0] != nil }
        let recent = try db.query("""
            SELECT word,at,grade,mode,seconds,fresh FROM word_reviews WHERE at>=? AND at<=? ORDER BY at,id
            """, [week,date])
        var studied = [String](), spelled = Set<String>()
        var byDay = [Date: Set<String>]()
        var pace = WordPace()
        for row in recent {
            guard let key = row.string("word"), bank.byWord[key] != nil,
                  let stamp = row.double("at") else { continue }
            let day = cal.startOfDay(for: Date(timeIntervalSince1970: stamp))
            if day == today && row.string("mode") == "spell" { spelled.insert(key) }
            guard byDay[day,default: []].insert(key).inserted else { continue }
            if day == today { studied.append(key); continue }
            // 「已认识」跳过的词不算学新词的用时
            if row.string("mode") == WordRound.knownMode { continue }
            let seconds = row.double("seconds") ?? 0
            if row.int("fresh") == 1 {
                if seconds >= 1 { pace.newSeconds.append(seconds) }
            } else {
                pace.reviews += 1
                if row.int("grade") != VocabGrade.again.rawValue { pace.recalled += 1 }
                if seconds >= 1 { pace.reviewSeconds.append(seconds) }
            }
        }
        let saved = try db.query("SELECT day,plan FROM word_plans WHERE day>=? AND day<=? ORDER BY day DESC", [week,today])
        var frozen: WordPlan?
        var completion = [Double]()
        for row in saved {
            guard let stamp = row.double("day"), let raw = row.string("plan"),
                  let plan = try? JSONDecoder().decode(WordPlan.self, from: Data(raw.utf8)),
                  !plan.words.isEmpty else { continue }
            let day = Date(timeIntervalSince1970: stamp)
            if day == today {
                if plan.words.allSatisfy({ bank.byWord[$0] != nil }) { frozen = plan }
            } else if completion.count < 3 {
                let finished = byDay[day, default: []].intersection(plan.words).count
                completion.append(Double(finished) / Double(plan.words.count))
            }
        }
        if !completion.isEmpty { pace.recentCompletion = completion.reduce(0,+) / Double(completion.count) }
        let daysLeft = exam.flatMap { cal.dateComponents([.day], from: today, to: cal.startOfDay(for: $0)).day }
        let candidates = Array(fresh.prefix(40))
        // A change of minutes is an explicit replan. Completed words stay in the goal.
        let budget = min(60, max(1, minutes))
        let plan: WordPlan
        if let frozen, frozen.minutes == budget {
            plan = frozen
        } else {
            let completed = byDay[today, default: []]
            let old = frozen?.words.filter { completed.contains($0) } ?? []
            let firsts = Set(recent.filter { ($0.double("at") ?? 0) >= today.timeIntervalSince1970 && $0.int("fresh") == 1 }
                .compactMap { $0.string("word") })
            plan = pace.plan(minutes: budget, due: due.filter { !completed.contains($0) }, unseen: candidates,
                             daysToExam: daysLeft, completed: old, completedNew: old.filter(firsts.contains).count)
            if start && !plan.words.isEmpty {
                let raw = String(decoding: try JSONEncoder().encode(plan), as: UTF8.self)
                try db.execute("INSERT OR REPLACE INTO word_plans(day,plan) VALUES(?,?)", [today,raw])
            }
        }
        let nextReview = memory.values.lazy.map(\.due).filter { $0 > date }.min()
        return WordDay(date: today, plan: plan, pace: pace, memory: memory, studied: studied,
                       spelled: spelled, due: due, nextReview: nextReview, extra: Array(candidates.prefix(5)))
    }
}
