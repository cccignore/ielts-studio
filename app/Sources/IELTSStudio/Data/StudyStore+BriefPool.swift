import Foundation

extension StudyStore {
    func briefProfile(on date: Date = Date()) throws -> BriefProfile {
        guard let db else { throw SQLiteDB.DBError.open("无法读取短练记录") }
        let day = Calendar.current.startOfDay(for: date)
        let start = Calendar.current.date(byAdding: .day, value: -29, to: day) ?? day
        let rows = try db.query("""
            SELECT state,finished FROM daily_briefs WHERE finished BETWEEN ? AND ?
            ORDER BY finished DESC, rowid DESC LIMIT 160
            """, [start, date])
        var profile = BriefProfile()
        var seen = Set<String>()
        for row in rows {
            guard let raw = row.string("state"), let time = row.double("finished"),
                  let round = try? JSONDecoder().decode(BriefRound.self, from: Data(raw.utf8)),
                  round.completed else { continue }
            if profile.lastSubjects.count < 2 { profile.lastSubjects.append(round.subject) }
            for i in round.prompts.indices.reversed() {
                guard let signal = round.signal(at: i, date: Date(timeIntervalSince1970: time)),
                      seen.insert(round.prompts[i].fingerprint).inserted,
                      profile.samples[signal.focus, default: []].count < 8 else { continue }
                profile.samples[signal.focus, default: []].append(signal)
            }
        }
        for subject in BriefSubject.allCases {
            let ready = try readyBriefs(subject)
            let target = profile.focus(subject)
            let match = target.flatMap { $0.priority >= 60 ? $0.focus : nil }
            if let first = ready.first(where: { match == nil || $0.focus == match }),
               let focus = first.focus, let strategy = first.strategy {
                profile.advice[subject] = .init(focus: focus, strategy: strategy, count: ready.count)
            }
        }
        return profile
    }

    func readyBriefs(_ subject: BriefSubject) throws -> [BriefPrompt] {
        guard let db else { throw SQLiteDB.DBError.open("无法读取短练题库") }
        return try db.query("""
            SELECT prompt FROM brief_pool WHERE subject=? AND used_by IS NULL ORDER BY created DESC,rowid
            """, [subject.rawValue]).compactMap { row in
            guard let raw = row.string("prompt"),
                  let item = try? JSONDecoder().decode(BriefPrompt.self, from: Data(raw.utf8)),
                  item.subject == subject, item.trainingFocus?.subject == subject, item.source != nil else { return nil }
            return item
        }
    }

    func selectBriefPrompts(_ subject: BriefSubject, minutes: Int, useAI: Bool, on date: Date) throws -> [BriefPrompt] {
        guard let db else { throw SQLiteDB.DBError.open("无法读取短练题库") }
        let count = BriefRound.size(subject, minutes: minutes)
        let target = try briefProfile(on: date).focus(subject)
        let focus = target.flatMap { $0.priority >= 60 ? $0.focus : nil }
        let generated = useAI ? try readyBriefs(subject) : []
        let bank = BriefPrompt.bank[subject] ?? []
        let rows = try db.query("""
            SELECT state,finished FROM daily_briefs WHERE subject=?
            ORDER BY finished IS NULL DESC,finished DESC,rowid DESC LIMIT 160
            """, [subject.rawValue])
        var reserved = Set<String>(), recent = [String: Int]()
        for (n,row) in rows.enumerated() {
            guard let raw = row.string("state"),
                  let round = try? JSONDecoder().decode(BriefRound.self, from: Data(raw.utf8)) else { continue }
            for prompt in round.prompts {
                if !round.completed { reserved.insert(prompt.fingerprint) }
                else if recent[prompt.fingerprint] == nil { recent[prompt.fingerprint] = n }
            }
        }
        // Prefer an unseen matching retest. Never displace an active draft or recycle a generated question.
        let local = bank.filter { !reserved.contains($0.fingerprint) }
        let fresh = local.filter { recent[$0.fingerprint] == nil }
        let repeatable = local.filter { recent[$0.fingerprint] != nil }.sorted {
            recent[$0.fingerprint, default: 0] > recent[$1.fingerprint, default: 0]
        }
        var pool = generated + fresh
        if let focus {
            pool = pool.filter { $0.focus == focus } + pool.filter { $0.focus != focus }
        }
        pool += repeatable
        return Array(pool.prefix(count))
    }

    /// Exact repeats are permanently blocked, including after a generated item is used.
    /// Check near duplicates against the built-in bank, prior questions and the current batch.
    @discardableResult
    func cacheBriefs(_ prompts: [BriefPrompt], at date: Date = Date()) throws -> Int {
        guard let db, let subject = prompts.first?.subject else { return 0 }
        var known = (BriefPrompt.bank[subject] ?? []).map(\.fingerprint)
        known += try db.query("SELECT fingerprint FROM brief_pool WHERE subject=?", [subject.rawValue])
            .compactMap { $0.string("fingerprint") }
        var changes = [SQLiteDB.Change]()
        for prompt in prompts {
            guard prompt.subject == subject, let focus = prompt.focus, focus.subject == subject,
                  prompt.source != nil, prompt.validGenerated,
                  !known.contains(where: { prompt.similar(to: $0) }) else { continue }
            let raw = String(decoding: try JSONEncoder().encode(prompt), as: UTF8.self)
            changes.append(("""
                INSERT INTO brief_pool(fingerprint,subject,focus,prompt,created) VALUES(?,?,?,?,?)
                """, [prompt.fingerprint, subject.rawValue, focus.rawValue, raw, date]))
            known.append(prompt.fingerprint)
        }
        if !changes.isEmpty { try db.commitChanges(changes, conflict: "题目已加入题库") }
        return changes.count
    }
}
