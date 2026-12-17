import Foundation

/// These labels describe skills, never the correct TRUE/FALSE/NOT GIVEN choice.
enum BriefFocus: String, CaseIterable, Codable {
    case figures, changes, details
    case evidence, scope, paraphrase
    case opinion, reasoning, example
    case narrative, describe, explain

    var subject: BriefSubject {
        switch self {
        case .figures, .changes, .details: return .listening
        case .evidence, .scope, .paraphrase: return .reading
        case .opinion, .reasoning, .example: return .writing
        case .narrative, .describe, .explain: return .speaking
        }
    }
    var title: String {
        switch self {
        case .figures: return "数字与时间"
        case .changes: return "信息更改"
        case .details: return "细节辨认"
        case .evidence: return "证据定位"
        case .scope: return "范围与限定"
        case .paraphrase: return "同义替换"
        case .opinion: return "表达立场"
        case .reasoning: return "展开理由"
        case .example: return "举例论证"
        case .narrative: return "叙述经历"
        case .describe: return "描述细节"
        case .explain: return "解释观点"
        }
    }
    var selfReport: Bool { subject == .writing || subject == .speaking }
}

enum BriefLevel: String, Codable {
    case guided, standard, challenge
    var title: String {
        switch self {
        case .guided: return "基础"
        case .standard: return "常规"
        case .challenge: return "进阶"
        }
    }
}

enum BriefRating: String, Codable { case difficult, smooth }

struct BriefSignal: Equatable {
    enum Result { case missed, slow, passed }
    let focus: BriefFocus
    let result: Result
    let at: Date
}

struct BriefTarget: Equatable {
    let focus: BriefFocus
    let recent: [BriefSignal] // newest first, at most eight different prompts
    var misses: Int { recent.filter { $0.result == .missed }.count }
    var slow: Int { recent.filter { $0.result == .slow }.count }
    var streak: Int { recent.prefix { $0.result == .passed }.count }
    var priority: Int {
        if recent.isEmpty { return 20 }
        if streak >= 2 { return -10 }
        if recent.first?.result == .missed { return 90 + misses }
        if misses > 0 && recent.prefix(3).contains(where: { $0.result == .missed }) { return 70 }
        if recent.first?.result == .slow { return 60 }
        return 5
    }
    var level: BriefLevel {
        if streak >= 3 { return .challenge }
        if misses >= 2 && priority >= 70 { return .guided }
        return .standard
    }
    var summary: String {
        let title = focus.title
        if recent.isEmpty { return "\(title) · 试一题，了解掌握情况。" }
        if streak >= 2 { return "\(title) · 连续 \(streak) 次\(focus.selfReport ? "自评顺利" : "答对")，可以换个场景。" }
        if priority >= 70 {
            let count = focus.selfReport ? "自评吃力 \(misses) 次" : "错 \(misses) 道"
            return "\(title) · 近 \(recent.count) 题\(count)，换题巩固。"
        }
        if priority == 60 { return "\(title) · 上次答对但用时较长，再练一次速度。" }
        return "\(title) · 变换语境再练一次。"
    }
}

struct BriefProfile: Equatable {
    struct Advice: Equatable {
        let focus: BriefFocus
        let strategy: String
        let count: Int
    }
    var advice = [BriefSubject: Advice]()
    var samples = [BriefFocus: [BriefSignal]]()
    var lastSubjects = [BriefSubject]()
    var targets: [BriefTarget] {
        BriefFocus.allCases.map { BriefTarget(focus: $0, recent: samples[$0] ?? []) }
    }
    func ranked(_ subject: BriefSubject) -> [BriefTarget] {
        targets.filter { $0.focus.subject == subject }.sorted { a, b in
            if a.priority != b.priority { return a.priority > b.priority }
            if a.priority >= 60 {
                return (a.recent.first?.at ?? .distantPast) > (b.recent.first?.at ?? .distantPast)
            }
            return (a.recent.first?.at ?? .distantPast) < (b.recent.first?.at ?? .distantPast)
        }
    }
    func focus(_ subject: BriefSubject) -> BriefTarget? { ranked(subject).first }
    func latestNeed(_ subject: BriefSubject) -> Date {
        guard let target = focus(subject), target.priority >= 60 else { return .distantPast }
        return target.recent.first?.at ?? .distantPast
    }
    func priority(_ subject: BriefSubject, base: Int) -> Int {
        guard let target = focus(subject) else { return base }
        // Offer one immediate retest. Two consecutive rounds of a subject earn a break.
        if lastSubjects.count >= 2 && lastSubjects.prefix(2).allSatisfy({ $0 == subject }) {
            return base - 28
        }
        if target.priority >= 90 { return 99 + target.misses }
        if target.priority >= 70 { return 82 }
        if target.priority == 60 { return 78 }
        return (target.priority < 0 ? base - 12 : base) + (advice[subject] == nil ? 0 : 10)
    }
}

extension BriefRound {
    func signal(at i: Int, date: Date) -> BriefSignal? {
        guard completed, prompts.indices.contains(i), answers.indices.contains(i),
              let focus = prompts[i].trainingFocus, focus.subject == subject,
              excluded?.contains(i) != true else { return nil }
        let result: BriefSignal.Result
        if focus.selfReport {
            guard let rating else { return nil }
            result = rating == .difficult ? .missed : .passed
        } else if !Grader.textMatches(user: answers[i], key: prompts[i].key) {
            result = .missed
        } else {
            result = (seconds?[i] ?? 0) > 90 ? .slow : .passed
        }
        return BriefSignal(focus: focus, result: result, at: date)
    }
}
