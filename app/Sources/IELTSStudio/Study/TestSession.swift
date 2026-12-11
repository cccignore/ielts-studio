import Foundation

/// 做题窗口打开的内容：单篇练习，或整套模考（多个单元按 Part 顺序拼起来）。
struct TestSpec: Hashable {
    var channel: String          // listening / reading / writing
    var unitIds: [String]
    var isMock: Bool

    /// 窗口参数：单篇是单元 ID；模考是 "mock-reading:id1,id2,id3"
    init?(_ value: String) {
        if value.hasPrefix("mock-"), let colon = value.firstIndex(of: ":") {
            channel = String(value[value.index(value.startIndex, offsetBy: 5)..<colon])
            unitIds = value[value.index(after: colon)...].split(separator: ",").map(String.init)
            isMock = true
            if unitIds.isEmpty { return nil }
        } else {
            channel = ""
            unitIds = [value]
            isMock = false
        }
    }

    static func mock(_ channel: String, _ ids: [String]) -> String {
        "mock-\(channel):" + ids.joined(separator: ",")
    }
}

/// 机考仿真作答：时间、Part 切换、当前题、标记待查、隐藏屏幕等状态。
/// 每个 Part 的作答和判分仍由各自的 ExamSession 负责，交卷后直接进入原来的复盘界面。
@Observable
final class TestSession {
    enum Phase: Equatable { case intro, answering, checking, review }

    let id = UUID().uuidString
    let isMock: Bool
    let channel: String
    var parts: [ExamSession]
    var phase: Phase = .intro
    var currentPart = 0
    var currentQ: String?
    var flags: Set<String> = []
    var hidden = false
    var startedAt: Date?
    var finishedAt: Date?
    var checkStartedAt: Date?
    /// 阅读的时间上限；听力按录音长度 + 2 分钟检查时间
    var timeLimit: TimeInterval
    var timeUpHandled = false
    /// 听力当前播放到第几个 Part
    var playingPart = 0
    /// 交卷后正在补取答案
    var fetchingKeys = false
    /// 由界面发起的跳转（底部导航、上一题/下一题），页面据此滚动并聚焦
    var navSeq = 0
    var navTarget: String?
    /// 听力各 Part 录音时长（开考前预取音频时得到）
    var audioDurations: [Double] = []

    init(parts: [ExamSession], isMock: Bool) {
        self.parts = parts
        self.isMock = isMock
        self.channel = parts.first?.unit.channel ?? "reading"
        self.timeLimit = isMock ? 60 * 60 : 20 * 60
    }

    var isListening: Bool { channel == "listening" }

    /// 全部题号（按 Part 顺序）
    var questionNumbers: [String] { parts.flatMap { $0.unit.questionNumbers } }

    func partIndex(of q: String) -> Int? {
        parts.firstIndex { $0.unit.questionNumbers.contains(q) }
    }

    func answer(_ q: String) -> String {
        guard let i = partIndex(of: q) else { return "" }
        return parts[i].answers[q] ?? ""
    }

    func isAnswered(_ q: String) -> Bool { !answer(q).trimmingCharacters(in: .whitespaces).isEmpty }

    func setAnswer(_ q: String, _ v: String) {
        guard phase == .answering || phase == .checking, let i = partIndex(of: q) else { return }
        parts[i].setAnswer(q, v)
    }

    var answeredCount: Int { questionNumbers.filter(isAnswered).count }
    var total: Int { questionNumbers.count }

    func answeredCount(part i: Int) -> Int {
        parts[i].unit.questionNumbers.filter(isAnswered).count
    }

    func toggleFlag(_ q: String) {
        if flags.contains(q) { flags.remove(q) } else { flags.insert(q) }
    }

    /// 移到上一题/下一题，必要时跨 Part
    func move(_ delta: Int) {
        let all = questionNumbers
        guard !all.isEmpty else { return }
        let i = currentQ.flatMap { all.firstIndex(of: $0) } ?? (delta > 0 ? -1 : all.count)
        let j = min(max(i + delta, 0), all.count - 1)
        navigate(to: all[j])
    }

    func navigate(to q: String) {
        currentQ = q
        if let p = partIndex(of: q) { currentPart = p }
        navTarget = q
        navSeq += 1
    }

    func showPart(_ i: Int) {
        guard parts.indices.contains(i) else { return }
        currentPart = i
        let q = parts[i].unit.questionNumbers.first
        currentQ = q
        navTarget = q
        navSeq += 1
    }

    // MARK: 计时

    func start() {
        let now = Date()
        startedAt = now
        for p in parts { p.startedAt = now }
        phase = .answering
        currentPart = 0
        currentQ = parts.first?.unit.questionNumbers.first
    }

    func elapsed(now: Date = Date()) -> TimeInterval {
        guard let s = startedAt else { return 0 }
        return (finishedAt ?? now).timeIntervalSince(s)
    }

    /// 阅读：剩余时间；听力：检查阶段剩余时间（播放中由界面按录音进度计算）
    func remaining(now: Date = Date()) -> TimeInterval {
        if isListening {
            guard let c = checkStartedAt else { return .infinity }
            return 120 - now.timeIntervalSince(c)
        }
        return timeLimit - elapsed(now: now)
    }

    func beginChecking() {
        guard phase == .answering else { return }
        checkStartedAt = Date()
        phase = .checking
    }

    // MARK: 交卷

    func submit(store: StudyStore) {
        let now = Date()
        finishedAt = now
        for p in parts {
            p.submit(store: store)
            p.showResult = !isMock
        }
        phase = .review
        saveMockIfComplete(store: store)
    }

    var correctCount: Int { parts.map(\.correctCount).reduce(0, +) }
    var allKeysReady: Bool { parts.allSatisfy(\.hasKeys) }

    var band: Double? {
        guard isMock, allKeysReady, channel != "writing" else { return nil }
        return Band.score(channel: channel, correct: correctCount, total: total)
    }

    func saveMockIfComplete(store: StudyStore) {
        guard isMock, let s = startedAt, let f = finishedAt, let b = band else { return }
        store.saveMock(MockRecord(id: id, kind: channel, unitIds: parts.map(\.unit.id), startedAt: s, finishedAt: f,
                                  correct: correctCount, total: total, band: b))
    }
}
