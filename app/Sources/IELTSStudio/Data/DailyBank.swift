import Foundation

/// Only the first slot is personalised. Every pick opens a complete, locally
/// gradable passage, not a subset of the questions in that passage.
enum DailyBank {
    struct Catalog {
        let revision: Int
        var choices = [String: [UnitSummary]]()
        var hot = [String: [UnitSummary]]()
        var recent = [UnitSummary]()
    }

    /// Read album order and heat once per bank revision. A review or a goal
    /// adjustment only changes which items can be selected from this catalog.
    static func catalog(revision: Int, path: String = Paths.bankDB.path) async -> Catalog? {
        let worker = Task.detached(priority: .userInitiated) { () -> Catalog? in
            guard FileManager.default.fileExists(atPath: path),
                  let bank = try? BankStore(readOnlyAt: path), bank.isReady else { return nil }
            let albums = bank.albums().filter { $0.kind == "album" }
            var result = Catalog(revision: revision)
            for channel in ["reading", "listening"] {
                let units = bank.units(channel: channel).filter { $0.hasContent && !$0.isMemoryLink }
                let lookup = Dictionary(uniqueKeysWithValues: units.map { ($0.id, $0) })
                var ordered = [UnitSummary]()
                for album in albums where album.channel == channel {
                    guard !Task.isCancelled else { return nil }
                    ordered += bank.units(inAlbum: album.id).sorted { ($0.heat ?? 0) > ($1.heat ?? 0) }
                }
                result.choices[channel] = DailyPlan.candidates(ordered + units, excluding: [])
                result.hot[channel] = Array(bank.hotRows(channel: channel)
                    .sorted { ($0.heat ?? 0) > ($1.heat ?? 0) }.compactMap { lookup[$0.id] }.prefix(8))
                result.recent += units.filter(\.isNew)
            }
            result.recent.sort { $0.id > $1.id }
            result.choices["writing"] = bank.units(channel: "writing").filter { unit in
                guard !Task.isCancelled, unit.hasContent, !unit.isMemoryLink,
                      let part = bank.loadWriting(unit.id)?.parts.first else { return false }
                return !part.promptSentences.isEmpty || !part.imageURLs.isEmpty || !part.supplements.isEmpty
            }
            return result
        }
        return await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
    }

    struct Pick: Identifiable, Hashable {
        let unit: UnitSummary
        let reason: String
        var id: String { unit.id }
        var skillID: String? = nil
        var focus: Bool { skillID != nil }
    }

    static func recommendations(channel: String, candidates: [UnitSummary], weak: [CoachSnapshot.Skill],
                                limit: Int, path: String = Paths.bankDB.path) async -> [Pick] {
        guard limit > 0, !candidates.isEmpty, !Task.isCancelled,
              channel == "reading" || channel == "listening" else { return [] }
        let worker = Task.detached(priority: .userInitiated) { () -> [Pick] in
            guard let db = try? SQLiteDB(path: path, readOnly: true) else { return [] }
            let skills = weak.filter { $0.channel == channel && $0.total > 0 && !$0.key.isEmpty }
            var seen = Set<String>()
            var ordinary: [Pick] = []
            var best: Pick?
            var rank = skills.count

            for unit in candidates {
                if Task.isCancelled { return [] }
                guard unit.channel == channel, unit.hasContent, !unit.isMemoryLink,
                      seen.insert(unit.id).inserted else { continue }

                // Beyond the fallback list only a higher-priority match is useful.
                // Search the raw group identifiers before decoding article data.
                let full = ordinary.count >= limit
                if full && rank == 0 { break }
                guard let rows = try? db.query("SELECT q_number,right_answer FROM answer_keys WHERE unit_id=?", [unit.id]),
                      !rows.isEmpty, let raw: String = db.scalar("SELECT json FROM unit_content WHERE unit_id=?", [unit.id]) else { continue }
                if full && !skills.prefix(rank).contains(where: { skill in
                    let token = skill.key.split(separator: "/").last.map(String.init) ?? skill.key
                    return raw.contains(token)
                }) { continue }
                guard let exam = try? JSONDecoder().decode(ExamUnit.self, from: Data(raw.utf8)),
                      exam.channel == channel, let first = exam.parts.first else { continue }
                let numbers = exam.questionNumbers
                var keys: [String:String] = [:]
                for row in rows {
                    if let n = row.string("q_number") { keys[n] = row.string("right_answer") }
                }
                guard Set(numbers).count == numbers.count, Grader.completeKeys(keys, for: numbers) else { continue }
                let types = Set(exam.groups.filter { !$0.questionNumbers.isEmpty }.map(\.statKey))
                let match = skills.prefix(rank).firstIndex { types.contains($0.key) }
                guard !full || match != nil, usable(first, listening: exam.isListening) else { continue }
                if !full {
                    ordinary.append(Pick(unit: unit, reason: "未做过 · 可判分"))
                }
                if let match {
                    rank = match
                    let skill = skills[match]
                    best = Pick(unit: unit, reason: "\(skill.name) · 首答 \(skill.total - skill.missed)/\(skill.total)", skillID: skill.id)
                }
                if rank == 0 && ordinary.count == limit { break }
            }
            if let best {
                ordinary.removeAll { $0.id == best.id }
                ordinary.insert(best, at: 0)
            }
            return Array(ordinary.prefix(limit))
        }
        return await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
    }

    private static func usable(_ part: ExamPart, listening: Bool) -> Bool {
        if listening {
            guard let url = part.audioURL else { return false }
            if url.isFileURL { return FileManager.default.isReadableFile(atPath: url.path) }
            return ["https", "http"].contains(url.scheme?.lowercased() ?? "") && !(url.host ?? "").isEmpty
        }
        if let document = part.document {
            return document.sentences.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
        // The computer-delivered exam also renders an HTML-only passage.
        return UserDefaults.standard.string(forKey: "examStyle") != "classic"
            && !(part.articleHTML ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
