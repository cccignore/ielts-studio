import Foundation

extension StudyStore {
    private var conflict: String { "本轮已在另一个窗口更新，请返回后继续。" }

    private func previousRound() throws -> WordRound? {
        guard let db else { throw SQLiteDB.DBError.open("无法读取背词进度") }
        guard let raw = try db.query("SELECT state FROM word_rounds ORDER BY rowid DESC LIMIT 1").first?.string("state")
        else { return nil }
        return try JSONDecoder().decode(WordRound.self, from: Data(raw.utf8))
    }

    func roundDashboard(exam: Date? = nil, on now: Date = Date(), focusOnly: Bool = false) throws -> RoundDashboard {
        guard let db else { throw SQLiteDB.DBError.open("无法读取学习记录") }
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        // Honour a completed plan on the day a user upgrades, without inventing a round.
        let legacy = try db.query("SELECT plan FROM word_plans WHERE day=?", [today]).first?.string("plan")
            .flatMap { try? JSONDecoder().decode(WordPlan.self, from: Data($0.utf8)) }
        let day = try wordDay(minutes: legacy?.minutes ?? 6, on: now)
        let mastery = try wordMastery(on: now)
        let last = try previousRound()
        let count: Int = db.scalar("""
            SELECT (SELECT COUNT(*) FROM word_rounds WHERE finished BETWEEN ?1 AND ?2)
                 + (SELECT COUNT(*) FROM word_use_rounds WHERE finished BETWEEN ?1 AND ?2)
            """, [today, now]) ?? 0
        let rows = try db.query("""
            SELECT word,phase,grade,seconds,at,skill FROM word_steps s LEFT JOIN word_skill_steps USING(round_id,step)
            WHERE at>=? AND at<=? ORDER BY at,s.rowid
            """, [today, now])
        var spelling = RoundScore(), context = RoundScore()
        var total = 0.0
        var tested = Set<String>()
        var fresh = Set<String>(), reviewed = Set<String>()
        // Applied practice counts towards daily time and the one-round goal, but
        // seeing a word in a story must not advance its independent FSRS schedule.
        let applied = try db.query("SELECT words,seconds FROM word_use_steps WHERE at BETWEEN ? AND ?", [today, now])
        var appliedWords = Set<String>()
        for row in applied {
            total += row.double("seconds") ?? 0
            let words = (row.string("words") ?? "").split(separator: " ").map(String.init)
            appliedWords.formUnion(words)
            reviewed.formUnion(words.filter { day.memory[$0] != nil })
        }
        var pace = day.pace
        if legacy != nil {
            // Keep the old day's time and spelling results. Passes in this build have
            // their own step log, so never count their combined FSRS record again.
            let old = try db.query("""
                SELECT mode,grade,seconds FROM word_reviews r WHERE at>=? AND at<=?
                AND NOT EXISTS (SELECT 1 FROM word_steps s WHERE s.at=r.at AND s.word=r.word)
                """, [today, now])
            for row in old {
                total += row.double("seconds") ?? 0
                if row.string("mode") == "spell", let grade = row.int("grade") { spelling.record(grade) }
            }
        }
        for row in rows {
            guard let key = row.string("word"), let stage = WordStage(rawValue: row.string("phase") ?? ""),
                  let grade = row.int("grade") else { continue }
            let seconds = row.double("seconds") ?? 0
            total += seconds
            if stage == .cloze { fresh.insert(key) }
            if grade < 0 || stage.retrying || stage == .look { continue }
            if !stage.isNew { reviewed.insert(key); tested.insert(key) }
            let skill = WordSkill(rawValue: row.string("skill") ?? "") ?? WordExercise.original(stage).skill
            if skill == .context { context.record(grade) }
            if skill == .spelling { spelling.record(grade) }
            if (stage == .review || stage == .dueContext) && seconds >= 1 { pace.reviewSeconds.append(seconds) }
        }
        let firsts = try db.query("SELECT word,seconds FROM word_reviews WHERE fresh=1 AND mode<>? AND at>=? AND at<=?",
                                  [WordRound.knownMode, today, now])
        let known = Set(try db.query("SELECT word FROM word_reviews WHERE mode=? AND at>=? AND at<=?",
                                     [WordRound.knownMode, today, now]).compactMap { $0.string("word") })
        for row in firsts {
            guard let word = row.string("word") else { continue }
            if fresh.contains(word), let seconds = row.double("seconds"), seconds > 1 { pace.newSeconds.append(seconds) }
            fresh.insert(word)
        }
        reviewed.formUnion(Set(day.studied).subtracting(fresh))
        reviewed.subtract(fresh)
        reviewed.subtract(known)
        let outstanding = try db.query("""
            SELECT s.word, EXISTS(SELECT 1 FROM word_sentences e WHERE e.word=s.word AND e.used IS NULL) ready
            FROM word_steps s
            WHERE s.grade=-1 AND s.phase='cloze'
            AND NOT EXISTS (SELECT 1 FROM word_steps x WHERE x.word=s.word AND x.phase IN ('supplement','contextReview','dueContext')
                AND x.grade>=0 AND x.rowid>s.rowid) GROUP BY s.word ORDER BY MIN(s.at)
            """)
        let pending = outstanding.compactMap { $0.string("word") }
        var checks: [RoundCard] = []
        let due = Set(day.due)
        let weak = mastery.values.filter { day.memory[$0.word] != nil && $0.focus != nil }.sorted {
            if $0.stubborn != $1.stubborn { return $0.stubborn }
            if due.contains($0.word) != due.contains($1.word) { return due.contains($0.word) }
            if $0.misses != $1.misses { return $0.misses > $1.misses }
            return ($0.last, $0.word) < ($1.last, $1.word)
        }
        func adaptive(_ key: String) -> RoundCard {
            guard let item = WordBank.shared.byWord[key] else { return RoundCard(key, .review) }
            let profile = mastery[key] ?? WordMastery(word: key)
            var task = profile.next(for: item)
            if pending.contains(key) && profile.focus == nil { task = item.recognitionOnly ? .reading : .initial }
            return RoundCard.practice(item, task: task, due: due.contains(key), intensive: profile.stubborn)
        }
        for row in outstanding where row.int("ready") == 1 {
            guard let key = row.string("word"), !due.contains(key), WordBank.shared.byWord[key] != nil else { continue }
            var supplement = RoundCard(key, .supplement)
            if WordBank.shared.byWord[key]?.recognitionOnly == true { supplement.exercise = .reading }
            checks.append(supplement)
            if checks.count >= 3 { break }
        }
        var refreshAt = day.nextReview
        // Do not let rapid repeats promote a word straight after seeing the answer.
        let focusWords = weak.filter { profile in
            let ready = profile.last.addingTimeInterval(600)
            if due.contains(profile.word) || now >= ready { return true }
            refreshAt = min(refreshAt ?? ready, ready)
            return false
        }.prefix(12)
        for key in day.studied where !tested.contains(key) && !due.contains(key) && !pending.contains(key) {
            guard let state = day.memory[key], state.due > now else { continue }
            let probeAt = state.reviewed.addingTimeInterval(3600)
            if probeAt > now {
                refreshAt = min(refreshAt ?? probeAt, probeAt)
            } else if checks.count < 4 {
                let contextReady = now.timeIntervalSince(state.reviewed) >= 3 * 3600 &&
                    (WordExample.bundled[key] != nil || ((try? cachedExamples(key, available: true).isEmpty) == false))
                if mastery[key]?.focus != nil || WordBank.shared.byWord[key]?.recognitionOnly == true {
                    checks.append(adaptive(key))
                } else if !contextReady, mastery[key]?.passed.contains(.listening) != true {
                    var listen = RoundCard(key, .probe)
                    listen.exercise = .listening
                    checks.append(listen)
                } else {
                    checks.append(RoundCard(key, contextReady ? .contextReview : .probe))
                }
            }
        }
        let studied = Set(day.studied).union(rows.compactMap { $0.string("word") }).union(due)
        let missedInUse = try recentUseMisses(on: now)
        // 拼写练习里已经拼对过的词，背词不再当新词教
        let unseen = WordFocus.newWords(bank: .shared, learned: Set(day.memory.keys).union(spelledWords()),
                                        today: studied, limit: 12, preferred: missedInUse, pool: wordPool)
        let daysLeft = exam.flatMap { cal.dateComponents([.day], from: today, to: cal.startOfDay(for: $0)).day }
        let round: WordRound
        let resuming = last?.current != nil
        if let last, resuming {
            round = last
        } else if let last, !last.queue.isEmpty {
            round = WordRound(queue: last.queue, partial: last.partial)
        } else if focusOnly {
            round = WordRound(queue: focusWords.map { adaptive($0.word) })
        } else {
            let stubborn = Set(weak.filter(\.stubborn).map(\.word))
            let priority = stubborn.union(missedInUse)
            let dueOrder = day.due.filter(priority.contains) + day.due.filter { !priority.contains($0) }
            var cards = pace.roundCards(due: dueOrder, checks: checks, unseen: unseen,
                rounds: count, daysToExam: daysLeft, spelling: spelling)
            for i in cards.indices where cards[i].stage == .review {
                cards[i] = adaptive(cards[i].word)
            }
            round = WordRound(queue: cards)
        }
        let selected = Set(round.queue.map(\.word))
        return RoundDashboard(day: day, mastery: mastery, weak: weak,
                              focusCount: last?.queue.isEmpty == false ? 0 : focusWords.count,
                              round: round, resuming: resuming, count: count, activeTime: total, appliedWords: appliedWords.count,
                              fresh: fresh.count, reviewed: reviewed.count, known: known.count,
                              spelling: spelling, context: context,
                              legacyComplete: legacy != nil && day.complete, pending: pending,
                              upcoming: Array(unseen.filter { !selected.contains($0) }.prefix(4)), refreshAt: refreshAt)
    }

    func openRound(_ dashboard: RoundDashboard) throws -> WordRound {
        guard let db, dashboard.available else { throw SQLiteDB.DBError.open("暂时没有可练习的词") }
        if let last = try previousRound(), last.finished == nil { return last }
        let round = dashboard.round
        guard !dashboard.resuming else { throw SQLiteDB.DBError.step(conflict) }
        let raw = String(decoding: try JSONEncoder().encode(round), as: UTF8.self)
        try db.execute("INSERT INTO word_rounds(id,version,state) VALUES(?,0,?)", [round.id, raw])
        return round
    }

    /// Persist the answer, exact cursor, sentence usage and (at most) one FSRS event atomically.
    private func saveRound(_ state: WordRound, changes: [SQLiteDB.Change] = []) throws -> WordRound {
        guard let db else { throw SQLiteDB.DBError.open("无法保存本轮进度") }
        var updated = state
        updated.version += 1
        let raw = String(decoding: try JSONEncoder().encode(updated), as: UTF8.self)
        let save: SQLiteDB.Change = ("""
            UPDATE word_rounds SET state=?, version=?, finished=? WHERE id=? AND version=? AND finished IS NULL
            """, [raw, updated.version, updated.finished, updated.id, state.version])
        try db.commitChanges([save] + changes, conflict: conflict)
        return updated
    }

    func checkpoint(_ state: WordRound, seconds: Double, hint: Bool) throws {
        guard state.current != nil else { return }
        var round = state
        round.queue[0].spent = seconds
        round.queue[0].hint = hint
        _ = try saveRound(round)
    }

    /// Pin a sentence while the learner is answering it, even across an app restart.
    func prepareCard(_ state: WordRound) throws -> WordRound {
        guard var card = state.current,
              let item = WordBank.shared.byWord[card.word] else { return state }
        var round = state
        if card.stage.isSentence && card.example == nil {
            if let example = try nextExample(item, form: card.task == .form) {
                card.example = example
                // Never score a base-form fallback as evidence of inflection ability.
                if card.task == .form && item.accepts(example.answer) { card.exercise = .independent }
            } else if card.stage != .cloze {
                let fallback: WordStage = card.stage == .dueContext ? .review : (card.stage.retrying ? .retry : .probe)
                let original = card
                card = RoundCard(item.word, fallback)
                card.intensive = original.intensive
                if item.recognitionOnly { card.exercise = .meaning }
                else if original.task == .form, let form = WordExample.families[item.word]?.first {
                    // Keep testing the same skill without replaying a used sentence.
                    card.exercise = .form
                    card.transformation = form
                } else if original.task == .independent, WordExample.families[item.word] != nil,
                          let fresh = try nextExample(item, form: true) {
                    card = original
                    card.exercise = .form
                    card.example = fresh
                } else if original.task == .independent && WordFocus.guides[item.word] != nil {
                    card.exercise = .paraphrase
                }
            } else { return state }
        }
        if card.task.choice && card.options == nil { card.options = WordFocus.choices(for: item) }
        if card == state.current { return state }
        round.queue[0] = card
        return try saveRound(round)
    }

    func recordKnown(_ state: WordRound, seconds: Double, memory: [String: WordMemory],
                     at now: Date = Date()) throws -> WordRound {
        guard let card = state.current, card.stage == .look, seconds.isFinite else {
            throw SQLiteDB.DBError.step("当前题目已变化")
        }
        let time = max(0, seconds)
        var round = state
        guard let schedule = round.skipKnown(seconds: time, at: now) else { throw SQLiteDB.DBError.step("当前题目已变化") }
        let old = memory[card.word]
        let next = WordMemory.next(old, grade: schedule.grade, at: now)
        let changes: [SQLiteDB.Change] = [
            ("INSERT INTO word_steps(round_id,step,word,phase,at,seconds,grade) VALUES(?,?,?,?,?,?,?)",
             [round.id, round.answered, card.word, WordRound.knownMode, now, time, schedule.grade.rawValue]),
            wordGradeChange(card.word, previous: old, grade: schedule.grade, mode: schedule.mode,
                            seconds: time, at: now, next: next),
        ]
        return try saveRound(round, changes: changes)
    }

    /// 拼写练习里至少拼对过一次的词
    func spelledWords() -> Set<String> {
        let rows = (try? db?.query("SELECT DISTINCT word FROM spell_cards WHERE reps>=1")) ?? []
        return Set(rows.compactMap { $0.string("word").map(SpellCore.normalized) })
    }

    func recordRound(_ state: WordRound, grade: VocabGrade?, seconds: Double,
                     memory: [String: WordMemory], at now: Date = Date(), input: String = "") throws -> WordRound {
        guard let card = state.current, seconds.isFinite,
              (grade == nil) == (card.stage.isSentence && card.example == nil)
        else { throw SQLiteDB.DBError.step("当前题目已变化") }
        let time = max(0, seconds)
        var round = state
        let skill = grade.map { card.assessedSkill(grade: $0, input: input) }
        let schedule = round.answer(grade, seconds: time, at: now, skill: skill)
        var changes: [SQLiteDB.Change] = [("""
            INSERT INTO word_steps(round_id,step,word,phase,at,seconds,grade) VALUES(?,?,?,?,?,?,?)
            """, [round.id, round.answered, card.word, card.stage.rawValue, now, time, grade?.rawValue ?? -1])]
        if let skill, !card.stage.retrying {
            changes.append(("""
                INSERT INTO word_skill_steps(round_id,step,exercise,skill) VALUES(?,?,?,?)
                """, [round.id, round.answered, card.task.rawValue, skill.rawValue]))
        }
        if let example = card.example {
            changes.append(("UPDATE word_sentences SET used=? WHERE fingerprint=? AND used IS NULL",
                            [now, example.fingerprint]))
        }
        if let schedule {
            let old = memory[card.word]
            let next = WordMemory.next(old, grade: schedule.grade, at: now)
            changes.append(wordGradeChange(card.word, previous: old, grade: schedule.grade, mode: schedule.mode,
                                           seconds: schedule.seconds, at: now, next: next))
        }
        return try saveRound(round, changes: changes)
    }
}
