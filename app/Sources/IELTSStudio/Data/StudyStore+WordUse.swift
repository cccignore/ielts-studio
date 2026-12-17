import Foundation

struct WordUsePlan {
    var current: WordUseRound?
    var local: WordScene?
    var targets: [StudyWord]
    var recent: [WordUseRound]

    var title: String { current?.scene.title ?? local?.title ?? "内置短文已练完" }
}

extension StudyStore {
    private var useConflict: String { "本轮进度已更新，请返回每日背词后继续。" }

    /// A missed, previously unseen word should enter the ordinary three-pass queue.
    /// This is a selection preference only, never an extra FSRS grade.
    func recentUseMisses(on now: Date) throws -> [String] {
        guard let db else { throw SQLiteDB.DBError.open("无法读取语境实练") }
        let rows = try db.query("""
            SELECT state FROM word_use_rounds WHERE finished BETWEEN ? AND ?
            ORDER BY finished DESC,rowid DESC LIMIT 2
            """, [now.addingTimeInterval(-7 * 86400), now])
        return rows.compactMap { row -> WordUseRound? in
            guard let state = row.string("state") else { return nil }
            return try? JSONDecoder().decode(WordUseRound.self, from: Data(state.utf8))
        }.flatMap(\.missed)
    }

    func wordUsePlan(_ dashboard: RoundDashboard) throws -> WordUsePlan {
        guard let db else { throw SQLiteDB.DBError.open("无法读取语境实练") }
        let rows = try db.query("SELECT state FROM word_use_rounds ORDER BY rowid DESC LIMIT 13")
        let rounds = try rows.map { row in
            try JSONDecoder().decode(WordUseRound.self, from: Data((row.string("state") ?? "").utf8))
        }
        let current = rounds.first { $0.finished == nil }
        let recent = Array(rounds.filter { $0.finished != nil }.prefix(12))
        let known = dashboard.day.memory
        let previousMisses = recent.prefix(2).flatMap(\.missed)
        let weak = dashboard.weak.map(\.word)
        let recentWords = known.sorted { ($0.value.reviewed, $0.key) > ($1.value.reviewed, $1.key) }.map(\.key)
        let seen = Set(recent.prefix(2).flatMap { $0.scene.words })
        let ordered = previousMisses + (weak + dashboard.day.due + recentWords).filter { !seen.contains($0) }
        let priorities = Set(weak + previousMisses)
        let used = Set(try db.query("SELECT fingerprint FROM word_sentences")
            .compactMap { $0.string("fingerprint") })
        let available = WordScene.bundled.filter { scene in
            !scene.lines.contains { used.contains($0.fingerprint) }
        }
        func rank(_ scene: WordScene) -> Int {
            scene.words.reduce(0) { $0 + (priorities.contains($1) ? 5 : 0) + (known[$1] == nil ? 0 : 1) }
        }
        var local: WordScene?
        for scene in available where rank(scene) > (local.map(rank) ?? -1) {
            if try !hasSimilarLine(scene) { local = scene }
        }
        var targets = [StudyWord]()
        var blocked = Set<String>()
        let backup = (wordPool ?? WordBank.shared.entries.map(\.word)).prefix(24).filter { !seen.contains($0) }
        for key in ordered + (local?.words ?? []).filter({ !seen.contains($0) }) + backup {
            guard !blocked.contains(key), let item = WordBank.shared.byWord[key], !item.recognitionOnly else { continue }
            targets.append(item)
            blocked.insert(key)
            blocked.formUnion(WordFocus.groups[key] ?? [])
            if targets.count == 3 { break }
        }
        return WordUsePlan(current: current, local: local, targets: targets, recent: recent)
    }

    private func hasSimilarLine(_ scene: WordScene) throws -> Bool {
        for line in scene.lines {
            if try cachedExamples(line.word).contains(where: { line.similar(to: $0) }) { return true }
        }
        return false
    }

    @discardableResult
    func openWordUse(_ scene: WordScene, preferred: [String], on now: Date = Date()) throws -> WordUseRound {
        guard let db, scene.valid else { throw SQLiteDB.DBError.step("短文内容不完整，请换一篇。") }
        let writing = preferred.first { scene.words.contains($0) }
            ?? scene.words.first { WordBank.shared.byWord[$0]?.uses.contains(.production) == true }
            ?? scene.words[0]
        let round = WordUseRound(scene: scene, target: writing)
        let state = String(decoding: try JSONEncoder().encode(round), as: UTF8.self)
        var changes: [SQLiteDB.Change] = [("INSERT INTO word_use_rounds(id,version,state) VALUES(?,0,?)", [round.id, state])]
        // Reserve all five lines immediately. A simultaneous standard round cannot reuse them.
        if try hasSimilarLine(scene) {
            throw SQLiteDB.DBError.step("这篇含已有例句，请重新生成或选择其他短文。")
        }
        for line in scene.lines {
            changes.append(("""
                INSERT OR IGNORE INTO word_sentences(fingerprint,word,sentence,answer,translation,source,used)
                VALUES(?,?,?,?,?,?,?)
                """, [line.fingerprint, line.word, line.sentence, line.answer, line.translation, scene.source, now]))
        }
        try db.commitChanges(changes, conflict: "有例句已被使用，请换一篇。")
        return round
    }

    /// Drafts, feedback and page transitions use the same optimistic lock as submissions.
    @discardableResult
    func saveWordUse(_ state: WordUseRound, submit: Bool = false, at now: Date = Date()) throws -> WordUseRound {
        guard let db, state.finished == nil, state.scene.words.contains(state.target),
              (0...3).contains(state.step), state.spent.isFinite, state.spent >= 0 else {
            throw SQLiteDB.DBError.step(useConflict)
        }
        var updated = state
        var changes: [SQLiteDB.Change] = []
        if submit {
            guard !state.checked, state.step != 3 || state.writingIssue == nil else {
                throw SQLiteDB.DBError.step(state.writingIssue ?? useConflict)
            }
            updated.checked = true
            updated.elapsed += state.spent
            updated.spent = 0
            if state.step == 3 { updated.finished = now }
            let words = state.step == 0 ? state.scene.words : [state.clip?.word ?? state.target]
            changes.append(("""
                INSERT INTO word_use_steps(round_id,step,at,seconds,words) VALUES(?,?,?,?,?)
                """, [state.id, state.step, now, state.spent, words.joined(separator: " ")]))
        }
        updated.version += 1
        let raw = String(decoding: try JSONEncoder().encode(updated), as: UTF8.self)
        let save: SQLiteDB.Change = ("""
            UPDATE word_use_rounds SET state=?,version=?,finished=? WHERE id=? AND version=? AND finished IS NULL
            """, [raw, updated.version, updated.finished, state.id, state.version])
        try db.commitChanges([save] + changes, conflict: useConflict)
        return updated
    }
}
