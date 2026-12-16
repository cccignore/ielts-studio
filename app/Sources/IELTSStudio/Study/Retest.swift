import Foundation

/// The baseline is captured when the learner picks a skill, before new answers enter history.
struct RetestSpec: Codable, Hashable {
    let channel: String
    let key: String
    let name: String
    let correct: Int
    let total: Int
    let days: Int

    init(skill: CoachSnapshot.Skill, days: Int) {
        channel = skill.channel
        key = skill.key
        name = skill.name
        correct = skill.total - skill.missed
        total = skill.total
        self.days = days
    }

    var baseline: String {
        let period = days == 0 ? "全部" : "近 \(days) 天"
        return "复测前 · \(period)首答 \(correct)/\(total)"
    }

    struct Material {
        let unit: ExamUnit
        let keys: [String:String]
    }

    /// Called off the main thread using a dedicated read-only database connection.
    func select(db: SQLiteDB, excluding seen: Set<String>) throws -> Material? {
        let ids = try db.query("""
            SELECT u.unit_id FROM units u JOIN unit_content c ON c.unit_id=u.unit_id
            WHERE u.channel=? AND u.removed=0 AND COALESCE(u.entry_mode,'')!='memory_link'
              AND EXISTS (SELECT 1 FROM answer_keys k WHERE k.unit_id=u.unit_id)
            ORDER BY random()
            """, [channel])
        for row in ids {
            try Task.checkCancellation()
            guard let id = row.string("unit_id"), !seen.contains(id),
                  let json: String = db.scalar("SELECT json FROM unit_content WHERE unit_id=?", [id]),
                  var unit = try? JSONDecoder().decode(ExamUnit.self, from: Data(json.utf8)),
                  unit.channel == channel else { continue }
            unit.id = id
            for var part in unit.parts {
                part.groups = part.groups.filter { $0.statKey == key && !$0.questionNumbers.isEmpty }
                guard !part.groups.isEmpty else { continue }
                if unit.isListening {
                    guard part.audioURL != nil else { continue }
                } else {
                    guard part.document?.sentences.contains(where: { !$0.text.isEmpty }) == true else { continue }
                }
                unit.parts = [part]
                let numbers = Set(unit.questionNumbers)
                guard numbers.count == unit.questionNumbers.count else { continue }
                var keys = [String:String]()
                for row in try db.query("SELECT q_number,right_answer FROM answer_keys WHERE unit_id=?", [id]) {
                    if let n = row.string("q_number"), numbers.contains(n) { keys[n] = row.string("right_answer") }
                }
                guard Grader.completeKeys(keys, for: unit.questionNumbers) else { continue }
                return Material(unit: unit, keys: keys)
            }
        }
        return nil
    }
}
