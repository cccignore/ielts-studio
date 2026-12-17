import Foundation

/// A budget describes the next break. It never changes today's completion threshold.
enum BreakLength: Int, CaseIterable, Identifiable {
    case three = 3, six = 6, twelve = 12, fifteen = 15
    var id: Int { rawValue }
    var slots: [Int] {
        switch self {
        case .three: return [3]
        case .six: return [6]
        case .twelve: return [6, 6]
        case .fifteen: return [6, 6, 3]
        }
    }
}

enum BriefSubject: String, CaseIterable, Codable, Identifiable {
    case listening, reading, writing, speaking
    var id: String { rawValue }
    var title: String {
        switch self {
        case .listening: return "听力"
        case .reading: return "阅读"
        case .writing: return "写作"
        case .speaking: return "口语"
        }
    }
    var symbol: String {
        switch self {
        case .listening: return "headphones"
        case .reading: return "book.pages"
        case .writing: return "square.and.pencil"
        case .speaking: return "mic"
        }
    }
}

enum BreakTask: Hashable {
    case skill(BriefSubject), words, applied, warmup, mistakes, notebook, spelling

    var subject: BriefSubject? {
        switch self {
        case let .skill(s): return s
        case .warmup: return .reading
        default: return nil
        }
    }
    var symbol: String {
        switch self {
        case let .skill(s): return s.symbol
        case .words: return "character.book.closed"
        case .applied: return "text.book.closed"
        case .warmup: return "book.pages"
        case .mistakes: return "arrow.triangle.2.circlepath"
        case .notebook: return "bookmark"
        case .spelling: return "character.cursor.ibeam"
        }
    }
    var title: String {
        switch self {
        case .skill(.listening): return "听力 · 听出关键信息"
        case .skill(.reading): return "阅读 · 判断与定位"
        case .skill(.writing): return "写作 · 观点与论据"
        case .skill(.speaking): return "口语 · 限时表达"
        case .words: return "每日背词"
        case .applied: return "语境实练"
        case .warmup: return "阅读热身 · 3 道判断题"
        case .mistakes: return "复习到期错题"
        case .notebook: return "复习个人生词"
        case .spelling: return "今日拼写 · 听写答案词"
        }
    }
}

struct BreakActivity: Equatable {
    // Only finished drills and assessed practice count. Multiple drills on the
    // same local date are a single practice day for balancing the four skills.
    var days: [BriefSubject: Int] = [:]
    var today: [BreakTask: Int] = [:]
    var practiced = Set<BriefSubject>()
    var lastDay: [BriefSubject: Date] = [:]
    var drafts = [BriefSubject: Int]()
    var reviewOnlyYesterday = false
    var wordDays = 0
    var otherPractice = false
    var completed: Bool { otherPractice || !practiced.isEmpty || today.values.contains { $0 > 0 } }
}

struct BreakStep: Equatable, Identifiable {
    let task: BreakTask
    let minutes: Int
    let reason: String
    let previous: Int
    var id: BreakTask { task }
    func done(in activity: BreakActivity) -> Bool { activity.today[task, default: 0] > previous }
}

struct FlexiblePlan {
    var activity: BreakActivity
    var weak: [BriefSubject] = []
    var dueWords = 0
    var wordsAvailable = false
    var resumeWords = false
    var resumeApplied = false
    var appliedAvailable = false
    var wrong = 0
    var notebook = 0
    /// 到期的拼写词；没有到期时 spellingNew 表示还能引入新的高频答案词
    var spelling = 0
    var spellingNew = false
    var profile = BriefProfile()

    /// Prefer unfinished work and due reviews, then the least practised skill.
    /// A day already spent on a subject is deliberately more important than
    /// the exact number of questions answered in that subject.
    func steps(for budget: BreakLength, first: BreakStep? = nil) -> [BreakStep] {
        var result = first.map { [$0] } ?? []
        for minutes in budget.slots.dropFirst(result.count) {
            guard let next = alternatives(minutes: minutes, avoiding: result.map(\.task)).first else { break }
            result.append(next)
        }
        return result
    }

    func alternatives(minutes: Int, avoiding selected: [BreakTask]) -> [BreakStep] {
        var options = [(Int, BreakStep)]()
        func add(_ task: BreakTask, _ rank: Int, _ reason: String, time: Int? = nil) {
            guard !selected.contains(task), (time ?? minutes) <= minutes else { return }
            let done = activity.today[task, default: 0]
            let step = BreakStep(task: task, minutes: time ?? minutes, reason: reason, previous: done)
            options.append((rank, step))
        }
        if minutes >= 6 && !selected.contains(where: { $0.subject == nil }) {
            let wordsDone = activity.today[.words, default: 0] + activity.today[.applied, default: 0] > 0
            let alternate = activity.reviewOnlyYesterday && activity.practiced.isEmpty && selected.isEmpty
            if resumeApplied { add(.applied, 120, "继续上次的短文、听写或造句。") }
            if wordsAvailable {
                if resumeWords { add(.words, 118, "从上次离开的题目继续。") }
                else if dueWords > 0 {
                    add(.words, wordsDone || alternate ? 24 : 94, "有 \(dueWords) 个到期词，按本轮时间分批复习。")
                } else {
                    let rank = wordsDone ? 6 : alternate ? 22 : 68 - activity.wordDays * 6
                    add(.words, rank, "按组回忆、拼写，再放进句子里。")
                }
            }
            if appliedAvailable && !resumeApplied {
                add(.applied, wordsDone ? 5 : 38, "短文填词、换句听写，再用一个词造句。")
            }
            if wrong > 0 && activity.today[.mistakes, default: 0] == 0 {
                add(.mistakes, alternate ? 26 : 96, "最多复习 \(min(5, wrong)) 道，做完一道就可以停。")
            }
            if notebook > 0 && activity.today[.notebook, default: 0] == 0 {
                add(.notebook, alternate ? 23 : 85, "结合原句回忆 \(min(10, notebook)) 个生词。")
            }
            if activity.today[.spelling, default: 0] == 0 {
                if spelling > 0 {
                    add(.spelling, alternate ? 25 : 88, "\(spelling) 个答案词到期，听音拼写，拼错按错误类型提示。", time: 5)
                } else if spellingNew {
                    add(.spelling, 36, "听写 3 个高频答案词，听力填空少丢拼写分。", time: 5)
                }
            }
        }
        for subject in BriefSubject.allCases where !selected.contains(where: { $0.subject == subject }) {
            let task = BreakTask.skill(subject)
            if let draftTime = activity.drafts[subject], draftTime <= minutes {
                add(task, 112, "接着上次未完成的短练。", time: draftTime)
                continue
            }
            let days = activity.days[subject, default: 0]
            let touched = activity.practiced.contains(subject)
            let priority = weak.firstIndex(of: subject)
            let reason = touched ? "今天已练过，换一道题巩固一下。" :
                priority != nil ? "近 30 天整篇首答有薄弱题型，今天优先练这科。" :
                days == 0 ? "近 7 天还没练过\(subject.title)，先做一小组。" :
                "近 7 天练了 \(days) 天，今天补一次\(subject.title)。"
            let rank = 70 - days * 6 - (touched ? 45 : 0) + (priority.map { max(1, 9 - $0) } ?? 0)
                - min(8, activity.today[task, default: 0])
            let target = profile.focus(subject)
            let adaptiveReason = target.flatMap { $0.priority >= 60 ? $0.summary : nil }
            let ai = profile.advice[subject].map { "AI 推荐 · \($0.focus.title) · \($0.strategy)" }
            add(task, profile.priority(subject, base: rank), adaptiveReason ?? ai ?? reason)
            if subject == .reading && minutes >= 6 && activity.today[.warmup] == nil {
                add(.warmup, rank - 1, "用同一篇短文练习判断，答完一起看解析。", time: 5)
            }
        }
        return options.sorted { a, b in
            if a.0 != b.0 { return a.0 > b.0 }
            if let first = a.1.task.subject, let second = b.1.task.subject {
                let latest = profile.latestNeed(first), other = profile.latestNeed(second)
                if latest != other { return latest > other }
                return activity.lastDay[first, default: .distantPast] < activity.lastDay[second, default: .distantPast]
            }
            return false
        }.map(\.1)
    }
}
