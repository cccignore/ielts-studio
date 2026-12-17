import Foundation

/// 一次做题：作答、交卷、复盘。
@Observable
final class ExamSession {
    enum Phase { case answering, review }

    let unit: ExamUnit
    let retest: RetestSpec?
    private var attemptID = UUID().uuidString
    private(set) var repeated = false
    let summary: UnitSummary?
    let document: ArticleDoc?
    var keys: [String: String]

    var answers: [String: String] = [:]
    var phase: Phase = .answering
    var startedAt = Date()
    var finishedAt: Date?
    var outcomes: [String: QuestionOutcome] = [:]
    var showResult = false
    /// 答案不全时已按有答案的题保存过
    private(set) var partialSaved = false

    /// 复盘时要在原文里高亮的句子
    var highlight: ClosedRange<Int>?
    var focusedQuestion: String?
    var expandedAnalyses: Set<String> = []
    /// 错题的失分原因（题号 → WrongCause.rawValue），复盘时标注
    var causes: [String: String] = [:]
    /// 本篇已收进单词本的词（复盘页据此显示“已收”）
    var collected: Set<String> = []
    /// 题目笔记（题号 → 内容），复盘和错题复习时显示
    var notes: [String: String] = [:]
    /// 设成题号后，复盘页把题目栏滚到这题的复盘行（存笔记后用）
    var scrollToReview: String?

    init(unit: ExamUnit, summary: UnitSummary?, keys: [String: String], retest: RetestSpec? = nil) {
        self.retest = retest
        self.unit = unit
        self.summary = summary
        self.keys = keys
        self.document = unit.parts.first?.document
        // 复盘行要查答案词词典：做题时就在后台算好（带缓存），交卷那一下不用在主线程现查
        let words = keys.values.compactMap(AnswerWord.word(from:))
        if !words.isEmpty {
            DispatchQueue.global(qos: .utility).async { for w in words { _ = Lexicon.resolve(w, sentence: nil) } }
        }
    }

    var isListening: Bool { unit.isListening }
    var hasKeys: Bool { Grader.completeKeys(keys, for: unit.questionNumbers) }
    var total: Int { unit.questionNumbers.count }
    var answeredCount: Int { unit.questionNumbers.filter { !(answers[$0] ?? "").trimmingCharacters(in: .whitespaces).isEmpty }.count }
    var correctCount: Int { outcomes.values.filter(\.isCorrect).count }
    var elapsed: TimeInterval { (finishedAt ?? Date()).timeIntervalSince(startedAt) }
    var accuracy: Double { total == 0 ? 0 : Double(correctCount) / Double(total) }

    func outcome(_ q: String) -> QuestionOutcome? { phase == .review ? outcomes[q] : nil }

    func question(_ number: String) -> Question? {
        unit.groups.lazy.flatMap(\.questions).first { $0.qNumber == number }
    }

    func setAnswer(_ q: String, _ v: String) {
        guard phase == .answering else { return }
        answers[q] = v
    }

    func submit(store: StudyStore) {
        guard phase == .answering else { return }
        if retest != nil, store.attemptedUnits().contains(unit.id) { repeated = true }
        finishedAt = Date()
        phase = .review
        showResult = true
        regrade(keys: keys, store: store)
    }

    /// 补齐答案或更正答案时，沿用本次作答编号，避免多记一次交卷。
    func regrade(keys newKeys: [String: String], store: StudyStore) {
        guard phase == .review, let f = finishedAt else { return }
        keys.merge(newKeys.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) { _, new in new }
        let list = Grader.grade(unit: unit, answers: answers, keys: keys)
        outcomes = Dictionary(list.map { ($0.qNumber, $0) }, uniquingKeysWith: { a, _ in a })
        if hasKeys {
            save(list, finished: f, store: store)
            partialSaved = false
        }
    }

    /// 有标准答案的题数
    var keyedCount: Int { unit.questionNumbers.filter { !(keys[$0] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count }

    /// 获取过答案仍不全，或者没等到答案就离开、重做时，只按有标准答案的题保存，其余题不计分。
    /// 之后答案补齐再 regrade，会沿用同一个作答编号覆盖这条记录。
    func savePartial(store: StudyStore) {
        guard phase == .review, let f = finishedAt, !hasKeys else { return }
        let graded = Grader.grade(unit: unit, answers: answers, keys: keys).filter(\.hasKey)
        guard !graded.isEmpty else { return }
        save(graded, finished: f, store: store)
        partialSaved = true
    }

    private func save(_ outcomes: [QuestionOutcome], finished: Date, store: StudyStore) {
        let label = retest == nil ? "" : (repeated ? "专项重练 · " : "新题复测 · ")
        store.saveAttempt(id: attemptID, unitId: unit.id, channel: unit.channel,
                          title: label + (summary?.title ?? unit.title), started: startedAt, finished: finished,
                          outcomes: outcomes, retest: retest, repeated: repeated)
    }

    func restart() {
        partialSaved = false
        attemptID = UUID().uuidString
        repeated = true
        answers = [:]
        outcomes = [:]
        phase = .answering
        startedAt = Date()
        finishedAt = nil
        highlight = nil
        expandedAnalyses = []
        showResult = false
    }

    /// 某个定位句范围在音频里的起止时间
    func timeRange(for range: ClosedRange<Int>) -> (Double, Double?)? {
        guard let doc = document else { return nil }
        let ss = doc.sentences.filter { range.contains($0.index) }
        guard let s = ss.first?.start else { return nil }
        return (s, ss.last?.end)
    }
}
