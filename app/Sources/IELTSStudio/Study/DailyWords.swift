import Foundation

/// Fixed after the first session starts, unless the learner changes the time budget.
struct WordPlan: Codable, Equatable {
    var minutes: Int
    var words: [String]
    var newCount: Int
    var estimate: Int
    var reason: String
    var reviewCount: Int { words.count - newCount }
}

struct WordPace {
    var newSeconds = [Double]()
    var reviewSeconds = [Double]()
    var recalled = 0
    var reviews = 0
    var recentCompletion: Double?
    var recall: Double? { reviews == 0 ? nil : Double(recalled) / Double(reviews) }

    /// Combine recent median active time with conservative priors. Fast taps, pauses
    /// and a single unusually long card shouldn't dominate tomorrow's workload.
    func seconds(_ values: [Double], prior: Double) -> Double {
        guard !values.isEmpty else { return prior }
        let median = values.sorted()[values.count / 2]
        let weight = min(0.75, Double(values.count) / 20)
        return prior * (1 - weight) + min(prior * 2, max(prior / 3, median)) * weight
    }

    func plan(minutes: Int, due: [String], unseen: [String], daysToExam: Int?,
              completed: [String] = [], completedNew: Int = 0) -> WordPlan {
        let budget = Double(min(60, max(1, minutes)) * 60)
        let reviewTime = seconds(reviewSeconds, prior: 15)
        let learnTime = seconds(newSeconds, prior: 45)
        let reviewed = completed.count - completedNew
        let learnedTime = Double(completedNew) * learnTime
        let reviewSlots = max(0, Int((budget - learnedTime) / reviewTime) - reviewed)
        let old = Array(due.prefix(reviewSlots))
        let reviewCost = Double(reviewed + old.count) * reviewTime
        var factor = 1.0
        var reason = "先按预估用时安排，学习后会根据速度和记忆表现调整。"
        if !newSeconds.isEmpty || reviews > 0 {
            reason = "参考近 7 天的学习速度，先复习到期词，再学新词。"
        }
        if reviews >= 5, let rate = recall, rate < 0.85 {
            factor = rate < 0.7 ? 0.4 : 0.7
            reason = "近 7 天隔日复习遗忘较多，今天少加新词。"
        }
        if let recentCompletion, recentCompletion < 0.7 {
            factor = min(factor, 0.6)
            reason = "最近几次计划未做完，今天减少新词。"
        }
        if let daysToExam, (0...6).contains(daysToExam) {
            factor = min(factor, daysToExam <= 2 ? 0.25 : 0.5)
            reason = "考前一周，优先巩固已学词汇。"
        }
        // Reserve part of the budget for difficult items and unexpected retries.
        let available = max(0, budget * 0.9 - reviewCost)
        let cap = newSeconds.count < 5 ? 15 : 35
        let allowance = min(Double(cap), available / learnTime)
        let count = allowance > 0 && old.isEmpty ? max(1, Int(allowance * factor)) : Int(allowance * factor)
        let fresh = Array(unseen.prefix(max(0, count - completedNew)))
        if !old.isEmpty && fresh.isEmpty && completedNew == 0 {
            reason = old.count < due.count ? "复习量较大，今天先巩固最容易忘的词。剩余到期词可继续复习。" : "今天优先巩固到期词。"
        }
        let newCount = completedNew + fresh.count
        let estimate = Int(ceil((reviewCost + Double(newCount) * learnTime) / 60))
        return WordPlan(minutes: minutes, words: completed + old + fresh, newCount: newCount,
                        estimate: estimate, reason: reason)
    }
}

struct WordDay {
    let date: Date
    let plan: WordPlan
    let pace: WordPace
    let memory: [String: WordMemory]
    let studied: [String]
    let spelled: Set<String>
    let due: [String]
    let nextReview: Date?
    let extra: [String]
    var remaining: [String] {
        let seen = Set(studied)
        return plan.words.filter { !seen.contains($0) }
    }
    var done: Int { plan.words.count - remaining.count }
    var complete: Bool { !plan.words.isEmpty && done == plan.words.count }
    var canSpell: [String] { studied.filter { !spelled.contains($0) } }
    var progress: String { "\(done)/\(plan.words.count)" }
    var summary: String { "复习 \(plan.reviewCount) · 新词 \(plan.newCount) · 约 \(plan.estimate) 分钟" }
}
