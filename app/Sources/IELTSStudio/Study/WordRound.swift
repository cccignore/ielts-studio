import Foundation

enum WordStage: String, Codable {
    case review, dueContext, look, spell, cloze, probe, contextReview, retry, retryContext, supplement

    var title: String {
        switch self {
        case .review: return "到期复习 · 听写"
        case .dueContext: return "到期复习 · 语境"
        case .look: return "第一遍 · 看词回忆"
        case .spell: return "第二遍 · 听音拼写"
        case .cloze: return "第三遍 · 语境填空"
        case .probe: return "跨轮抽查 · 听写"
        case .contextReview: return "跨轮复习 · 语境"
        case .retry: return "错词重测 · 拼写"
        case .retryContext: return "错词重测 · 换句填空"
        case .supplement: return "补练 · 语境填空"
        }
    }

    var isSentence: Bool { [.cloze, .contextReview, .dueContext, .retryContext, .supplement].contains(self) }
    var retrying: Bool { self == .retry || self == .retryContext }
    var isNew: Bool { self == .look || self == .spell || self == .cloze }
}

struct RoundCard: Codable, Equatable {
    let word: String
    let stage: WordStage
    var example: WordExample?
    // Optional overrides keep in-progress rounds from earlier versions decodable.
    var exercise: WordExercise?
    var transformation: WordExample?
    var options: [String]?
    var intensive: Bool?
    var hint = false
    var spent = 0.0

    init(_ word: String, _ stage: WordStage) {
        self.word = word
        self.stage = stage
    }

    func accepts(_ input: String, item: StudyWord) -> Bool {
        if task.choice { return input == word }
        if let example = example ?? transformation { return example.accepts(input, item: item) }
        return !stage.isSentence && item.accepts(input)
    }
}

struct RoundScore: Codable {
    var correct = 0
    var total = 0
    var rate: String { total == 0 ? "—" : "\(Int((100.0 * Double(correct) / Double(total)).rounded()))%" }
    mutating func record(_ grade: Int) {
        total += 1
        if grade >= VocabGrade.good.rawValue { correct += 1 }
    }
}

struct WordRound: Codable, Identifiable {
    static let duration: Double = 360
    /// 新词看词时选「已认识」：记一次「容易」，不再做听写和填空
    static let knownMode = "known"
    var id = UUID().uuidString
    var version = 0
    var queue: [RoundCard]
    var finished: Date?
    var elapsed = 0.0
    var answered = 0
    var newWords = Set<String>()
    var oldWords = Set<String>()
    var spelling = RoundScore()
    var context = RoundScore()
    var otherResults: [String: RoundScore]?
    var errors = [String: String]()
    var deferred = Set<String>()
    var known: Set<String>?
    // Only unfinished new words need their previous pass results in a subsequent round.
    struct Partial: Codable {
        var seconds = 0.0
        var recall = 0
        var spelling = 0
    }
    var partial = [String: Partial]()

    var current: RoundCard? { finished == nil ? queue.first : nil }
    var progress: Double { Double(answered) / Double(max(1, answered + queue.count)) }
    var summary: String {
        let fresh = Set(queue.filter { $0.stage.isNew }.map(\.word)).count
        let review = Set(queue.map(\.word)).count - fresh
        return "复习 \(review) 词 · 新词 \(fresh) 个"
    }
    static func clock(_ seconds: Double) -> String {
        let n = max(0, Int(seconds))
        return String(format: "%d:%02d", n / 60, n % 60)
    }

    /// One due check or one complete three-pass cycle can advance the scheduler once.
    /// A corrective retype and a tail retry never count as another FSRS success.
    struct Schedule {
        let grade: VocabGrade
        let mode: String
        let seconds: Double
    }

    mutating func answer(_ grade: VocabGrade?, seconds: Double, at now: Date, skill: WordSkill? = nil) -> Schedule? {
        let card = queue.removeFirst()
        let key = card.word
        let stage = card.stage
        let missed = grade == .again
        answered += 1
        elapsed += seconds
        if grade == nil { deferred.insert(key) }
        if stage != .look, let grade, !stage.retrying {
            let target = skill ?? card.task.skill
            switch target {
            case .spelling: spelling.record(grade.rawValue)
            case .context: context.record(grade.rawValue)
            default:
                if otherResults == nil { otherResults = [:] }
                otherResults?[target.title, default: RoundScore()].record(grade.rawValue)
            }
            if missed {
                errors[key] = target.title
                var retry = RoundCard(key, stage.isSentence || target == .form ? .retryContext : .retry)
                retry.exercise = target == .form ? .form : card.exercise
                retry.intensive = card.intensive
                queue.append(retry)
            }
        }
        var outcome: Schedule?
        switch stage {
        case .look:
            partial[key] = Partial(seconds: seconds, recall: grade?.rawValue ?? 0)
        case .spell:
            partial[key, default: Partial()].seconds += seconds
            partial[key]?.spelling = grade?.rawValue ?? 0
        case .cloze:
            let steps = partial.removeValue(forKey: key) ?? Partial()
            let failedSpelling = card.task != .reading && steps.spelling == VocabGrade.again.rawValue
            let confident = steps.recall >= 2 && (card.task == .reading || steps.spelling >= 2) && grade == .good
            let result: VocabGrade = missed || failedSpelling ? .again : confident ? .good : .hard
            let mode = card.task == .reading && grade == nil ? "recall" : failedSpelling || grade == nil ? "spell" : "context"
            outcome = Schedule(grade: result, mode: mode,
                               seconds: steps.seconds + seconds)
            newWords.insert(key)
        case .review, .dueContext, .contextReview, .probe, .supplement:
            if let grade {
                oldWords.insert(key)
                if stage == .review || stage == .dueContext || missed {
                    let mode = card.task == .dictation ? "spell" : card.task.skill.rawValue
                    outcome = Schedule(grade: grade, mode: mode, seconds: seconds)
                }
            }
        case .retry, .retryContext: break
        }
        closeIfDone(now)
        return outcome
    }

    /// 看词阶段选「已认识」：去掉这个词后面两遍，按「容易」排到几天后抽查
    mutating func skipKnown(seconds: Double, at now: Date) -> Schedule? {
        guard let card = queue.first, card.stage == .look else { return nil }
        queue.removeFirst()
        answered += 1
        elapsed += seconds
        queue.removeAll { $0.word == card.word && $0.stage.isNew }
        partial[card.word] = nil
        known = (known ?? []).union([card.word])
        closeIfDone(now)
        return Schedule(grade: .easy, mode: Self.knownMode, seconds: seconds)
    }

    // Finish the visible card even if it runs over. Never open a new word in the final minute.
    private mutating func closeIfDone(_ now: Date) {
        if queue.isEmpty || elapsed >= Self.duration || (elapsed >= Self.duration - 60 && queue.first?.stage == .look) {
            finished = now
            queue.removeAll { $0.stage.retrying }
        }
    }
}

struct RoundDashboard {
    let day: WordDay
    let mastery: [String: WordMastery]
    let weak: [WordMastery]
    let focusCount: Int
    let round: WordRound
    let resuming: Bool
    let count: Int
    let activeTime: Double
    let appliedWords: Int
    let fresh: Int
    let reviewed: Int
    var known = 0
    let spelling: RoundScore
    let context: RoundScore
    let legacyComplete: Bool
    let pending: [String]
    let upcoming: [String]
    let refreshAt: Date?
    var complete: Bool { count > 0 || legacyComplete }
    var available: Bool { !round.queue.isEmpty }
    var button: String { resuming ? "继续本轮" : complete ? "再学一轮" : "开始一轮" }
    var subtitle: String {
        if !available { return "今天暂时没有到期词或新词" }
        if resuming, let card = round.current { return "\(card.title) · 还剩 \(round.queue.count) 题" }
        return round.summary + " · 约 6 分钟"
    }
    var detail: String {
        if resuming { return "从上次离开的地方继续，已答题目不会重做。" }
        if legacyComplete && count == 0 { return "今天的原计划已达标，可以继续加练。" }
        if !day.due.isEmpty { return "有 \(day.due.count) 个词到期，先复习再学新词。" }
        return "看词回忆 → 听音拼写 → 语境填空"
    }
}

extension WordPace {
    func roundCards(due: [String], checks: [RoundCard], unseen: [String], rounds: Int,
                    daysToExam: Int?, spelling: RoundScore) -> [RoundCard] {
        let reviewTime = seconds(reviewSeconds, prior: 16)
        let learnTime = seconds(newSeconds, prior: 70)
        let budget = WordRound.duration * 0.9
        let reviews = due.prefix(min(20, Int(budget / reviewTime))).map { RoundCard($0, .review) }
        let spare = budget - Double(reviews.count) * reviewTime - Double(min(3, unseen.count)) * learnTime
        let samples = checks.prefix(max(0, min(4, Int(spare / 25))))
        let left = budget - Double(reviews.count) * reviewTime - Double(samples.count) * 25
        var cap = max(2, 5 - rounds / 3)
        if reviews.count < due.count { cap = 0 }
        if (self.reviews >= 5 && (recall ?? 1) < 0.8) || (spelling.total >= 5 && spelling.correct * 5 < spelling.total * 4) {
            cap = min(cap, 3)
        }
        if let daysToExam, (0...6).contains(daysToExam) { cap = min(cap, daysToExam < 3 ? 1 : 3) }
        let n = min(cap, max(0, Int(left / learnTime)))
        let words = Array(unseen.prefix(n))
        var queue = reviews + samples
        // Rotate rather than randomly placing the last card first in the next pass.
        let shift = words.count >= 3 ? 1 : 0
        for (index, stage) in [WordStage.look, .spell, .cloze].enumerated() {
            for i in words.indices {
                let key = words[(i + index * shift) % words.count]
                let readingOnly = WordBank.shared.byWord[key]?.recognitionOnly == true
                if readingOnly && stage == .spell { continue }
                var card = RoundCard(key, stage)
                if readingOnly && stage == .cloze { card.exercise = .reading }
                queue.append(card)
            }
        }
        return queue
    }
}
