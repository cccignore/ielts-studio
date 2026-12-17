import Foundation

enum WordSkill: String, CaseIterable {
    case meaning, listening, spelling, context, form
    var title: String {
        switch self {
        case .meaning: return "词义识别"
        case .listening: return "听音识别"
        case .spelling: return "独立拼写"
        case .context: return "语境理解"
        case .form: return "词形运用"
        }
    }
}

enum WordExercise: String, Codable {
    case look, meaning, listening, dictation, initial, independent, form, paraphrase, reading

    var skill: WordSkill {
        switch self {
        case .look, .meaning, .paraphrase: return .meaning
        case .listening: return .listening
        case .dictation: return .spelling
        case .initial, .independent, .reading: return .context
        case .form: return .form
        }
    }
    var name: String {
        switch self {
        case .look: return "看词回忆"
        case .meaning: return "看词选义"
        case .listening: return "听音选义"
        case .dictation: return "听音拼写"
        case .initial: return "首字母填空"
        case .independent: return "无首字母填空"
        case .form: return "词形变换"
        case .paraphrase: return "同义替换"
        case .reading: return "读句选义"
        }
    }
    var choice: Bool { [.meaning, .listening, .reading, .paraphrase].contains(self) }
    var sentence: Bool { [.initial, .independent, .form, .reading].contains(self) }
    static func original(_ stage: WordStage) -> Self {
        if stage == .look { return .look }
        return stage.isSentence ? .initial : .dictation
    }
}

struct SkillRecord {
    private(set) var recent = [Int]()
    private(set) var misses = 0
    private(set) var consecutiveMisses = 0
    private(set) var successes = 0
    private(set) var persistent = false
    private(set) var last = Date.distantPast
    var correct: Int { recent.filter { $0 >= 2 }.count }
    var uncertain: Bool { !recent.isEmpty && successes == 0 }

    mutating func record(_ grade: Int, skill: WordSkill, at date: Date) {
        last = date
        recent.append(grade)
        if recent.count > 8 { recent.removeFirst() }
        consecutiveMisses = grade == 0 ? consecutiveMisses + 1 : 0
        successes = grade >= 2 ? successes + 1 : 0
        if grade == 0 { misses += 1 }
        if (skill == .spelling && consecutiveMisses >= 3) || (skill == .form && misses >= 2) {
            persistent = true
        }
        if successes >= 2 {
            misses = 0
            persistent = false
        }
    }
}

struct WordMastery: Identifiable {
    let word: String
    var id: String { word }
    private(set) var records = [WordSkill: SkillRecord]()
    private(set) var passed = Set<WordExercise>()
    private(set) var lastExercise: WordExercise?
    private(set) var last = Date.distantPast
    private(set) var initialRecall: Int?

    var misses: Int { records.values.reduce(0) { $0 + $1.misses } }
    var stubborn: Bool { misses >= 4 || records.values.contains(where: \.persistent) }
    var focus: WordSkill? {
        let weak = WordSkill.allCases.filter { skill in
            guard let record = records[skill] else { return false }
            return record.uncertain || record.persistent || (stubborn && record.misses > 0)
        }
        let top = weak.max { a, b in
            let x = records[a]!, y = records[b]!
            let priorityX = (x.persistent ? 2 : 0) + (x.uncertain ? 1 : 0)
            let priorityY = (y.persistent ? 2 : 0) + (y.uncertain ? 1 : 0)
            return (priorityX, x.misses, x.last) < (priorityY, y.misses, y.last)
        }
        if top == nil, (initialRecall ?? 2) < 2, records[.meaning] == nil { return .meaning }
        return top
    }
    var reason: String {
        guard let skill = focus else { return "按间隔复习" }
        guard let record = records[skill] else { return "初见时词义不熟" }
        if record.misses == 0 { return "\(skill.title)待巩固" }
        if stubborn && record.successes == 1 { return "\(skill.title)已答对 1 次，再独立答对 1 次" }
        return "\(skill.title)错过 \(record.misses) 次"
    }

    mutating func record(_ task: WordExercise, skill: WordSkill, grade: Int, at date: Date) {
        last = date
        // First sight is a self-assessment, never a failed test or an independent success.
        if task == .look { initialRecall = grade; return }
        lastExercise = task
        records[skill, default: SkillRecord()].record(grade, skill: skill, at: date)
        if grade >= 2 { passed.insert(task) }
    }

    /// FSRS sets the date. Within that date, only one main task is selected.
    func next(for item: StudyWord) -> WordExercise {
        if let focus {
            switch focus {
            case .meaning: return lastExercise == .paraphrase ? .paraphrase : .meaning
            case .listening: return .listening
            case .spelling: return .dictation
            case .context:
                if item.recognitionOnly { return .reading }
                return lastExercise == .independent ? .independent : .initial
            case .form: return .form
            }
        }
        if item.recognitionOnly { return lastExercise == .reading ? .meaning : .reading }
        if !passed.contains(.listening) { return .listening }
        if !passed.contains(.dictation) { return .dictation }
        if !passed.contains(.initial) { return .initial }
        if !passed.contains(.independent) { return .independent }
        if !passed.contains(.form) && WordExample.families[word] != nil { return .form }
        if !passed.contains(.paraphrase) && WordFocus.guides[word] != nil { return .paraphrase }
        var cycle: [WordExercise] = [.independent]
        if item.uses.contains(.listening) { cycle += [.dictation, .listening] }
        if item.uses.contains(.production) { cycle.append(.form) }
        if WordFocus.guides[word] != nil { cycle.append(.paraphrase) }
        if cycle.count == 1 { cycle.append(.meaning) }
        guard let lastExercise, let index = cycle.firstIndex(of: lastExercise) else { return cycle[0] }
        return cycle[(index + 1) % cycle.count]
    }
}

extension RoundCard {
    var task: WordExercise { exercise ?? .original(stage) }
    var title: String {
        if exercise == nil && intensive != true { return stage.title }
        let kind = intensive == true ? "顽固词强化" : stage.retrying ? "错词重测" :
            stage.isNew ? "阅读识别" : [.review, .dueContext].contains(stage) ? "到期复习" : "加练"
        return "\(kind) · \(task.name)"
    }
    /// Only a known member of the same family is evidence of a form error.
    func assessedSkill(grade: VocabGrade, input: String) -> WordSkill {
        if grade == .again, task == .initial || task == .independent,
           let item = WordBank.shared.byWord[word], let example,
           WordExample.isFamilyMember(input, of: item), !example.accepts(input, item: item) { return .form }
        return task.skill
    }

    static func practice(_ item: StudyWord, task: WordExercise, due: Bool, intensive: Bool) -> RoundCard {
        let stage: WordStage = task.sentence ? (due ? .dueContext : .contextReview) : (due ? .review : .probe)
        var card = RoundCard(item.word, stage)
        if task != .original(stage) { card.exercise = task }
        if intensive { card.intensive = true }
        return card
    }
}
