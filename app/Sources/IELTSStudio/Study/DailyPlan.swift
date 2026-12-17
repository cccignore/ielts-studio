import Foundation

/// Reviews, retests and warmups are tracked separately from the user's daily goals.
struct DailyGoals: Codable, Equatable {
    var listening = 2
    var reading = 2
    var writing = true
    var speaking = false
    // Optional for overrides saved before daily vocabulary was added.
    var wordMinutes: Int?
    var minutes: Int { wordMinutes ?? 0 }

    var total: Int { listening + reading + (writing ? 1 : 0) + (speaking ? 1 : 0) + (minutes > 0 ? 1 : 0) }

    func completed(day: DayProgress, activity: DailyActivity, wordsDone: Bool = false) -> Int {
        day.tasks(listening: listening, reading: reading, writing: writing)
            + (speaking && activity.speakingCount > 0 ? 1 : 0)
            + (minutes > 0 && wordsDone ? 1 : 0)
    }
}

struct DayOverride: Codable {
    let date: Date
    let goals: DailyGoals

    var encoded: Data { (try? JSONEncoder().encode(self)) ?? Data() }
    static func goals(in data: Data, on date: Date) -> DailyGoals? {
        guard let plan = try? JSONDecoder().decode(Self.self, from: data),
              Calendar.current.isDate(date, inSameDayAs: plan.date) else { return nil }
        return plan.goals
    }
}

enum DailyPlan {
    /// Require enough first attempts to support a recommendation. Ties are
    /// broken by the number of misses and then the stable, language-independent key.
    static func priorities(_ skills: [CoachSnapshot.Skill]) -> [CoachSnapshot.Skill] {
        skills.filter { $0.total >= 5 && $0.missed >= 2 && $0.accuracy < 0.8 }.sorted {
            if $0.accuracy != $1.accuracy { return $0.accuracy < $1.accuracy }
            if $0.reviewMisses != $1.reviewMisses { return $0.reviewMisses > $1.reviewMisses }
            if $0.missed != $1.missed { return $0.missed > $1.missed }
            return $0.id < $1.id
        }
    }

    static func candidates(_ units: [UnitSummary], excluding: Set<String>) -> [UnitSummary] {
        var seen = excluding
        return units.filter { $0.hasContent && !$0.isMemoryLink && seen.insert($0.id).inserted }
    }

    struct Essay {
        let unit: UnitSummary
        let resume: Bool
        var small: Bool { unit.taskType?.hasPrefix("task1") == true }
        var minutes: Int { small ? 20 : 40 }
        var label: String { small ? "小作文" : "大作文" }
    }

    static func essay(_ units: [UnitSummary], drafts: [String], done: Set<String>, on date: Date) -> Essay? {
        let pool = units.filter { $0.hasContent && !$0.isMemoryLink }
        for id in drafts {
            if let unit = pool.first(where: { $0.id == id }) { return Essay(unit: unit, resume: true) }
        }
        let remaining = pool.filter { !done.contains($0.id) }
        let wantSmall = Calendar.current.component(.day, from: date).isMultiple(of: 2)
        guard let pick = remaining.first(where: { ($0.taskType?.hasPrefix("task1") == true) == wantSmall }) ?? remaining.first else { return nil }
        return Essay(unit: pick, resume: false)
    }

    /// Prefer the weakest skill for which we actually have a usable whole passage.
    static func focus(_ skills: [CoachSnapshot.Skill], picks: [DailyBank.Pick]) -> (CoachSnapshot.Skill, DailyBank.Pick)? {
        for skill in skills {
            if let pick = picks.first(where: { $0.skillID == skill.id }) { return (skill, pick) }
        }
        return nil
    }
}
