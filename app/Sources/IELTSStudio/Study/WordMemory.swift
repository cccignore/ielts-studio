import Foundation

/// FSRS-6 with the published default weights, 90% retention and local calendar days.
/// https://github.com/open-spaced-repetition/awesome-fsrs/wiki/The-Algorithm#fsrs-6
struct WordMemory: Equatable {
    let reviewed: Date
    let stability: Double
    let difficulty: Double
    let due: Date

    private static let w = [0.212, 1.2931, 2.3065, 8.2956, 6.4133, 0.8334, 3.0194, 0.001,
                            1.8722, 0.1666, 0.796, 1.4835, 0.0614, 0.2629, 1.6483, 0.6014,
                            1.8729, 0.5425, 0.0912, 0.0658, 0.1542]

    func days(to date: Date, calendar: Calendar = .current) -> Int {
        max(0, calendar.dateComponents([.day], from: calendar.startOfDay(for: reviewed),
                                       to: calendar.startOfDay(for: date)).day ?? 0)
    }

    func retrievability(after days: Int) -> Double {
        let decay = -Self.w[20]
        let factor = pow(0.9, 1 / decay) - 1
        return pow(1 + factor * Double(max(0, days)) / max(0.001, stability), decay)
    }

    static func next(_ previous: WordMemory?, grade: VocabGrade, at now: Date,
                     calendar: Calendar = .current) -> WordMemory {
        let g = Double(grade.rawValue + 1)
        func initialDifficulty(_ value: Double) -> Double {
            w[4] - exp(w[5] * (value - 1)) + 1
        }
        var s = w[grade.rawValue]
        var d = initialDifficulty(g)
        if let old = previous {
            let elapsed = old.days(to: now, calendar: calendar)
            let p = old.stability, q = old.difficulty
            let shifted = q - w[6] * (g - 3) * (10 - q) / 9
            d = w[7] * initialDifficulty(4) + (1 - w[7]) * shifted
            let r = old.retrievability(after: elapsed)
            if elapsed == 0 {
                let factor = exp(w[17] * (g - 3 + w[18])) * pow(p, -w[19])
                s = p * (grade == .again ? factor : max(1, factor))
            } else if grade == .again {
                let forgotten = w[11] * pow(q, -w[12]) * (pow(p + 1, w[13]) - 1) * exp(w[14] * (1 - r))
                s = min(forgotten, p / exp(w[17] * w[18]))
            } else {
                let modifier = grade == .hard ? w[15] : (grade == .easy ? w[16] : 1)
                let growth = exp(w[8]) * (11 - q) * pow(p, -w[9]) * (exp(w[10] * (1 - r)) - 1)
                s = p * (1 + modifier * growth)
            }
        }
        s = min(36_500, max(0.001, s))
        d = min(10, max(1, d))
        // At R = 0.9 the interval in days equals stability. Allow a short relearning step on failure.
        let interval = max(1, Int(s.rounded()))
        let due = grade == .again ? now.addingTimeInterval(600) :
            (calendar.date(byAdding: .day, value: interval, to: calendar.startOfDay(for: now))
                ?? now.addingTimeInterval(Double(interval) * 86400))
        return WordMemory(reviewed: now, stability: s, difficulty: d, due: due)
    }

    func dueLabel(for grade: VocabGrade, calendar: Calendar = .current) -> String {
        if grade == .again { return "10 分钟后" }
        let count = days(to: due, calendar: calendar)
        return count == 1 ? "明天" : "\(count) 天后"
    }
}
