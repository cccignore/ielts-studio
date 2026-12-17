import SwiftUI

// MARK: - 拼写首页

struct SpellingView: View {
    /// 嵌在单词本里时不显示自己的页头和页面背景
    var embedded = false
    @Environment(AppModel.self) private var app
    @AppStorage("spellIncludeUnattempted") private var includeAll = false
    @AppStorage("spellCore") private var coreOn = true
    @AppStorage("spellRate") private var rate = 0.45
    @AppStorage("letterScope") private var letterScope = "all"
    @AppStorage("letterBest") private var best = 0

    private enum Mode: Hashable {
        case hub, session([SpellItem], String), letters(Bool), lesson(SpellError)
    }
    @State private var mode: Mode = .hub
    @State private var stats = (total: 0, learned: 0, today: 0)
    @State private var dueCount = 0
    @State private var newLeft = 0
    @State private var core: [SpellCore.Word] = []
    @State private var coreLearned = 0
    @State private var coreInDaily = 0
    @State private var scenes: [String: String] = [:]
    @State private var errors: [SpellErrorCount] = []
    @State private var lesson: SpellErrorCount?
    @State private var confusions: [LetterConfusion] = []
    @State private var letters = (correct: 0, total: 0)
    @State private var grouping = false
    @State private var groupIssue: String?
    @State private var nothingDue = false

    private let tint = Color.mint

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.sectionGap) {
                if !embedded { header }
                switch mode {
                case .hub:
                    hub
                case .session(let items, let title):
                    SpellSessionView(items: items, title: title, onLesson: { open(.lesson($0)) }) { back() }
                case .letters(let timed):
                    LetterGameView(timed: timed) { back() }
                case .lesson(let error):
                    SpellLessonView(error: error) { back() }
                }
            }
            .modifier(SpellPadding(embedded: embedded))
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .modifier(SpellChrome(embedded: embedded, tint: tint))
        .onChange(of: app.revision, initial: true) { if mode == .hub { reload() } }
    }

    private var header: some View {
        PageHeader(title: "拼写", subtitle: "听力填空最常见的失分是拼写和单复数，把答案词练到下意识拼对",
                   symbol: "character.cursor.ibeam", tint: tint)
    }

    private func open(_ m: Mode) {
        withAnimation(.smooth) { mode = m }
    }

    private func back() {
        withAnimation(.smooth) { mode = .hub }
        app.refresh()
    }

    // MARK: 首页

    private var hub: some View {
        VStack(alignment: .leading, spacing: Metrics.sectionGap) {
            GlassEffectContainer(spacing: 4) {
                HStack(spacing: Metrics.gap) {
                    StatTile(title: "词条", value: "\(stats.total)", symbol: "character.book.closed", color: .indigo)
                    StatTile(title: "待复习", value: "\(dueCount)", symbol: "clock.arrow.circlepath", color: .orange)
                    StatTile(title: "已熟练", value: "\(stats.learned)", symbol: "checkmark.seal", color: .green)
                    StatTile(title: "今天练了", value: "\(stats.today)", symbol: "flame", color: .pink)
                }
            }
            todayCard
            if let lesson { lessonBanner(lesson) }
            HStack(alignment: .top, spacing: Metrics.gap) {
                coreCard
                lettersCard
                errorsCard
            }
            settingsCard
        }
    }

    private var todayLine: String {
        var parts = [dueCount > 0 ? "\(dueCount) 个到期" : "没有到期的词"]
        if newLeft > 0 { parts.append("今天还有 \(newLeft) 个高频新词") }
        parts.append("一轮最多 \(SpellPlan.limit) 个，约 6 分钟")
        return parts.joined(separator: " · ")
    }

    private var todayCard: some View {
        GlassCard(cornerRadius: 26, padding: 24) {
            HStack(alignment: .center, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("今日拼写").font(.title3.weight(.semibold))
                    Text(nothingDue ? "今天的拼写都练完了，可以按场景加练高频词，或者做字母数字听写。" : todayLine)
                        .foregroundStyle(nothingDue ? Color.correct : .secondary)
                    Text("先听再写。拼错时只提示错在哪一类，自己改一次；还错就给出答案，照着写一遍，这一轮最后再考一次。")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Button { startToday() } label: {
                    Label("开始今日拼写", systemImage: "play.fill").padding(.horizontal, 8).padding(.vertical, 4)
                }
                .buttonStyle(.glassProminent)
                .tint(tint)
                .controlSize(.large)
            }
        }
    }

    private func lessonBanner(_ l: SpellErrorCount) -> some View {
        GlassCard(tint: .orange) {
            HStack(spacing: 14) {
                Image(systemName: l.error.symbol).font(.title2).foregroundStyle(.orange).frame(width: 30)
                VStack(alignment: .leading, spacing: 3) {
                    Text("「\(l.error.title)」最近错了 \(l.count) 次").font(.headline)
                    Text("花 1 分钟看看规律，再用 5 个词练一遍").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("看规律") { open(.lesson(l.error)) }.buttonStyle(.glassProminent).tint(.orange)
            }
        }
    }

    private var sceneCounts: [(name: String, count: Int)] {
        var counts: [String: Int] = [:]
        for w in core { if let s = scenes[SpellCore.normalized(w.word)] { counts[s, default: 0] += 1 } }
        return SpellScenes.all.compactMap { s in counts[s].map { (s, $0) } }
    }

    private var coreCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                Label("高频答案词", systemImage: "chart.bar.fill").font(.headline)
                Text("\(core.count) 个词在 2 篇以上听力题里做过答案，已熟练 \(coreLearned) 个" +
                     (coreInDaily > 0 ? "，另有 \(coreInDaily) 个在每日背词里练" : "") + "。只读单词和中文释义，不显示题目。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Toggle("每天加 3 个新词", isOn: $coreOn).toggleStyle(.switch).onChange(of: coreOn) { _, _ in reload() }
                Divider()
                if sceneCounts.isEmpty {
                    Text("按场景练：用 Gemini 把这些词分到住宿、交通、学校等场景，只发送单词列表。")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 10) {
                        Button { group() } label: {
                            if grouping { ProgressView().controlSize(.small) } else { Label("按场景分组", systemImage: "square.grid.2x2") }
                        }
                        .buttonStyle(.glass)
                        .disabled(grouping || core.isEmpty)
                        if grouping {
                            Text("正在分组，通常要几分钟，可以先练别的").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Text("按场景练").font(.subheadline.weight(.semibold))
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 6)], alignment: .leading, spacing: 6) {
                        ForEach(sceneCounts, id: \.name) { s in
                            Button { startScene(s.name) } label: {
                                Text("\(s.name) \(s.count)").font(.callout).lineLimit(1).frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.glass)
                        }
                    }
                    Button(grouping ? "正在分组…" : "重新分组") { group() }
                        .buttonStyle(.borderless).font(.caption).disabled(grouping)
                }
                if let groupIssue { Text(groupIssue).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var lettersCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                Label("字母数字听写", systemImage: "textformat.123").font(.headline)
                Text("Section 1 常考的姓名拼读、邮编、电话、编号、日期、价格和时间，按英国口语习惯朗读。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Picker("内容", selection: $letterScope) {
                    Text("全部").tag("all")
                    Text("字母").tag("letters")
                    Text("数字").tag("numbers")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                HStack {
                    Button("练 10 题") { open(.letters(false)) }.buttonStyle(.glassProminent).tint(tint)
                    Button("60 秒挑战") { open(.letters(true)) }.buttonStyle(.glass)
                }
                if best > 0 || letters.total > 0 {
                    Text([best > 0 ? "60 秒最佳 \(best) 题" : nil,
                          letters.total > 0 ? "近 30 天答对 \(letters.correct)/\(letters.total)" : nil]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                if !confusions.isEmpty {
                    Text("常听混：" + confusions.map { "\($0.expected) 写成 \($0.typed) ×\($0.count)" }.joined(separator: "，"))
                        .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var errorsCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                Label("错误类型", systemImage: "chart.pie").font(.headline)
                Text("近 30 天做题和拼写练习里拼错的词，按类型自动归类。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if errors.isEmpty {
                    Text("还没有拼错记录").font(.callout).foregroundStyle(.tertiary)
                }
                ForEach(errors.prefix(6)) { e in
                    HStack(spacing: 8) {
                        Image(systemName: e.error.symbol).foregroundStyle(tint).frame(width: 18)
                        Text(e.error.title)
                        Spacer()
                        Text("\(e.count)").monospacedDigit().foregroundStyle(.secondary)
                        if e.error.lesson != nil {
                            Button("专项") { open(.lesson(e.error)) }.buttonStyle(.borderless)
                        }
                    }
                }
                Divider()
                Menu {
                    ForEach(SpellError.allCases.filter { $0.lesson != nil }) { e in
                        Button(e.title) { open(.lesson(e)) }
                    }
                } label: {
                    Label("规律专项", systemImage: "book")
                }
                .menuStyle(.button)
                .buttonStyle(.glass)
                .fixedSize()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var settingsCard: some View {
        GlassCard(cornerRadius: 26, padding: 24) {
            VStack(alignment: .leading, spacing: 14) {
                Text("设置").font(.headline)
                HStack(spacing: 12) {
                    Text("朗读语速")
                    Slider(value: $rate, in: 0.3...0.6) {
                        Text("朗读语速")
                    } minimumValueLabel: {
                        Text("慢").font(.caption)
                    } maximumValueLabel: {
                        Text("快").font(.caption)
                    }
                    .labelsHidden()
                    .frame(maxWidth: 260)
                    Button("试听") { Speaker.shared.say("accommodation", rate: Float(rate)) }.buttonStyle(.glass)
                }
                Toggle(isOn: $includeAll) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("也收集还没做过的听力题")
                        Text("会提前看到这些题的答案，影响以后做题的真实水平").font(.caption).foregroundStyle(.orange)
                    }
                }
                .toggleStyle(.switch)
                .onChange(of: includeAll) { _, _ in reload() }
                Text("答案词来自做过的听力题。做题时把答案拼错，会自动加进拼写练习并标上错因“拼写/单复数”。拼对的词按 1、2、5、12… 天的间隔再出现，英式和美式拼写都算对。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: 操作

    private func reload() {
        app.seedSpelling()
        let study = app.study
        stats = study.spellStats()
        dueCount = study.spellDueCount()
        core = app.spellCore
        let carded = study.spellCardsByWord()
        let daily = study.dailyWords()
        coreInDaily = core.filter { carded[SpellCore.normalized($0.word)] == nil && daily.contains(SpellCore.normalized($0.word)) }.count
        let unseen = core.filter { carded[SpellCore.normalized($0.word)] == nil && !daily.contains(SpellCore.normalized($0.word)) }.count
        let introduced = study.coreIntroduced(since: Calendar.current.startOfDay(for: Date()))
        newLeft = coreOn ? max(0, min(SpellPlan.newPerDay - introduced, unseen)) : 0
        coreLearned = study.coreLearned()
        scenes = study.spellScenes()
        let month = Date().addingTimeInterval(-30 * 86400)
        errors = study.spellErrorCounts(since: month).filter { $0.error != .blank }
        lesson = study.pendingLesson()
        confusions = study.letterConfusions(limit: 4)
        letters = study.letterStats(since: month)
        nothingDue = false
    }

    private func startToday() {
        let items = app.todaySpelling()
        if items.isEmpty {
            withAnimation(.smooth) { nothingDue = true }
        } else {
            open(.session(items, "今日拼写"))
        }
    }

    private func startScene(_ scene: String) {
        let items = app.scenePractice(scene)
        if !items.isEmpty { open(.session(items, "场景 · " + scene)) }
    }

    private func group() {
        grouping = true
        groupIssue = nil
        let words = core.map(\.word)
        Task {
            do {
                let map = try await SpellScenes.classify(words)
                app.study.saveSpellScenes(map)
                scenes = app.study.spellScenes()
                if sceneCounts.isEmpty { groupIssue = "模型没有返回分组，稍后再试。" }
            } catch {
                groupIssue = error.localizedDescription
            }
            grouping = false
        }
    }
}

private struct SpellPadding: ViewModifier {
    let embedded: Bool
    func body(content: Content) -> some View {
        if embedded { content.padding(.vertical, 4) } else { content.pageContent() }
    }
}

private struct SpellChrome: ViewModifier {
    let embedded: Bool
    let tint: Color
    func body(content: Content) -> some View {
        if embedded { content } else { content.pageChrome("拼写", tint: tint) }
    }
}

// MARK: - 一轮拼写

/// 第一次拼错只标出错在哪、是哪类错误；再错给出答案并要求照写一遍，本轮最后再考一次。
/// 间隔复习只按第一次作答记录。
struct SpellSessionView: View {
    let title: String
    var onLesson: ((SpellError) -> Void)?
    var onFinish: () -> Void

    @Environment(AppModel.self) private var app
    @State private var queue: [SpellItem]
    @State private var total: Int
    @State private var audio = AudioController()
    @State private var index = 0
    @State private var typed = ""
    @State private var stage = Stage.first
    @State private var result: SpellResult?
    @State private var reveal: SpellResult?
    @State private var prompt = Prompt()
    @State private var recorded: Set<String> = []
    @State private var requeued: Set<String> = []
    @State private var firstRight = 0
    @State private var missed: [Missed] = []
    @State private var lesson: SpellErrorCount?
    @State private var shake = 0
    @FocusState private var focused: Bool

    private let tint = Color.mint

    enum Stage: Equatable { case first, second, copy, solved(first: Bool, variant: Bool) }

    private struct Prompt {
        var context: String?
        var gloss: String?
        var label = ""
        var range: (Double, Double?)?
    }

    private struct Missed: Identifiable {
        var id: String
        var word: String
        var error: SpellError?
    }

    init(items: [SpellItem], title: String, onLesson: ((SpellError) -> Void)? = nil, onFinish: @escaping () -> Void) {
        self.title = title
        self.onLesson = onLesson
        self.onFinish = onFinish
        _queue = State(initialValue: items)
        _total = State(initialValue: items.count)
    }

    private var current: SpellItem? { queue.indices.contains(index) ? queue[index] : nil }
    /// 本轮最后再考一次的词
    private var isRepeat: Bool { index >= total }
    private var solved: Bool { if case .solved = stage { true } else { false } }

    var body: some View {
        GlassCard(cornerRadius: 28, padding: 26) {
            if let item = current {
                VStack(alignment: .leading, spacing: 18) {
                    top
                    promptRow(item)
                    field
                    feedback
                }
                .animation(.smooth, value: stage)
                .task(id: "\(index)-\(item.id)") { await load(item) }
            } else {
                summary
            }
        }
        .onDisappear {
            audio.stop()
            Speaker.shared.stop()
        }
    }

    private var top: some View {
        HStack(spacing: 12) {
            Text(title).font(.headline)
            Text(index < total ? "\(index + 1) / \(total)" : "再拼一次 · \(index - total + 1) / \(queue.count - total)")
                .font(.callout).monospacedDigit().foregroundStyle(.secondary)
            ProgressView(value: Double(min(index, queue.count)), total: Double(max(queue.count, 1))).tint(tint).frame(maxWidth: 220)
            Spacer()
            Text(prompt.label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Button("结束") { finish() }.buttonStyle(.borderless)
        }
    }

    private func promptRow(_ item: SpellItem) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Button { play() } label: {
                Image(systemName: audio.isPlaying ? "speaker.wave.2.fill" : "play.fill")
                    .font(.title2).frame(width: 34, height: 34)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.circle)
            .tint(tint)
            .keyboardShortcut("r", modifiers: .command)
            .help(prompt.range == nil ? "再读一遍（⌘R）" : "再听原句（⌘R）")
            VStack(alignment: .leading, spacing: 6) {
                if let context = prompt.context {
                    Text(context).font(.system(size: 18)).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(prompt.range == nil ? "听写这个词" : "听原句，写出答案").font(.system(size: 18)).foregroundStyle(.secondary)
                }
                if let gloss = prompt.gloss, !gloss.isEmpty {
                    Text(gloss).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            if prompt.range != nil {
                Button("只读这个词") { Speaker.shared.say(item.spoken, rate: Float(Speaker.practiceRate)) }
                    .buttonStyle(.glass).controlSize(.small)
            }
        }
    }

    private var field: some View {
        TextField(stage == .copy ? "照着正确拼写写一遍，按 Return" : "写出这个词，按 Return 检查", text: $typed)
            .textFieldStyle(.plain)
            .font(.system(size: 24, weight: .medium, design: .monospaced))
            .autocorrectionDisabled()
            .focused($focused)
            .padding(14)
            .background(.background.opacity(0.8), in: .rect(cornerRadius: 14))
            .onSubmit(submit)
            .disabled(solved)
            .modifier(Shake(amount: CGFloat(shake)))
            .animation(.default, value: shake)
    }

    @ViewBuilder private var feedback: some View {
        switch stage {
        case .first:
            Text("拼错了也不会马上给答案，先提示错在哪一类").font(.caption).foregroundStyle(.tertiary)
        case .second:
            if let r = result {
                VStack(alignment: .leading, spacing: 8) {
                    Text(SpellDiff.typed(r)).font(.system(size: 24, design: .monospaced))
                    Label((r.error?.hint ?? "拼写不对") + (r.detail.map { "（\($0)）" } ?? ""), systemImage: "lightbulb")
                        .foregroundStyle(.orange)
                    Text("红色是写错或多写的字母，下划线是漏掉的位置。改一次再按 Return。").font(.caption).foregroundStyle(.secondary)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        case .copy:
            if let r = reveal {
                VStack(alignment: .leading, spacing: 8) {
                    Text("正确拼写").font(.caption).foregroundStyle(.secondary)
                    Text(SpellDiff.reveal(r)).font(.system(size: 30, weight: .semibold, design: .monospaced))
                    Text("绿色是你漏掉或写错的字母。看清后照着写一遍，这一轮最后还会再考。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        case .solved(let first, let variant):
            HStack(spacing: 10) {
                Image(systemName: first ? "checkmark.seal.fill" : "checkmark.circle.fill")
                    .foregroundStyle(Color.correct)
                    .symbolEffect(.bounce, value: index)
                VStack(alignment: .leading, spacing: 3) {
                    Text(first ? "拼对了" : isRepeat ? "这次写对了" : "写对了，这一轮最后再考一次").font(.headline)
                    if variant, let r = result {
                        Text("美式拼写也算对，同一份答卷里保持一种拼法。英式写法：\(r.target)")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button { next() } label: { Label("下一个", systemImage: "arrow.right") }
                    .buttonStyle(.glassProminent).tint(tint)
                    .keyboardShortcut(.return, modifiers: [])
            }
            .transition(.opacity.combined(with: .move(edge: .top)))
        }
    }

    private var summary: some View {
        VStack(spacing: 14) {
            Image(systemName: "party.popper.fill").font(.system(size: 40)).foregroundStyle(tint)
            Text("第一次就拼对 \(firstRight) / \(total)").font(.title2.weight(.bold)).monospacedDigit()
            if !missed.isEmpty {
                Text("这一轮拼错的词").font(.headline).padding(.top, 4)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 8)], spacing: 8) {
                    ForEach(missed) { m in
                        HStack(spacing: 6) {
                            Text(m.word).font(.body.weight(.semibold))
                            Spacer(minLength: 4)
                            Text(m.error?.title ?? "").font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .glassEffect(.regular, in: .rect(cornerRadius: 12))
                    }
                }
                .frame(maxWidth: 560)
            }
            HStack(spacing: 12) {
                if let lesson, let onLesson {
                    Button("看看「\(lesson.error.title)」的规律") { onLesson(lesson.error) }.buttonStyle(.glass).controlSize(.large)
                }
                Button("完成") { finish() }
                    .buttonStyle(.glassProminent).tint(tint).controlSize(.large)
                    .keyboardShortcut(.return, modifiers: [])
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: 出题

    private func load(_ item: SpellItem) async {
        audio.stop()
        var p = Prompt()
        var audioURL: URL?
        var cacheKey = ""
        switch item.source {
        case .card(let c) where !c.unitId.isEmpty:
            p.label = app.bank.unit(c.unitId)?.title ?? ""
            if let unit = app.bank.loadExam(c.unitId), let part = unit.parts.first {
                let q = unit.groups.lazy.flatMap(\.questions).first { $0.qNumber == c.qNumber }
                if let r = q?.evidence, let doc = part.document {
                    let ss = doc.sentences.filter { r.contains($0.index) }
                    p.context = Self.blanked(ss.map(\.text).joined(separator: " "), answers: [c.word])
                    if let s = ss.first?.start, let url = part.audioURL {
                        p.range = (s, ss.last?.end)
                        audioURL = url
                        cacheKey = part.id
                    }
                }
            }
        case .card(let c):
            p.label = c.source == "core" ? "高频答案词" : "拼写"
        case .vocab(let v):
            p.label = "单词本"
            p.gloss = v.brief
            if let s = app.study.vocabSources(v.key).first(where: { !$0.sentence.isEmpty }) {
                p.context = Self.blanked(s.sentence, answers: [v.word, s.form])
            }
        case .drill:
            p.label = "专项练习"
        }
        if p.range == nil, p.gloss == nil { p.gloss = Self.gloss(item.spoken) }
        prompt = p
        focused = true
        if let audioURL {
            audio.load(remote: audioURL, cacheKey: cacheKey)
            if await audio.waitUntilReady() { play() }
        } else {
            play()
        }
    }

    private func play() {
        if let (a, b) = prompt.range {
            audio.play(from: a, to: b)
        } else if let item = current {
            Speaker.shared.say(item.spoken, rate: Float(Speaker.practiceRate))
        }
    }

    static func gloss(_ word: String) -> String? {
        if let b = Lexicon.cachedLookup(word)?.brief, !b.isEmpty { return b }
        if let m = WordBank.shared.byWord[word.lowercased()]?.meaning { return m }
        return Lexicon.phraseGloss(word)?.zh
    }

    /// 把原句里的答案挖空；找不到时返回 nil，避免直接看到答案
    static func blanked(_ text: String, answers: [String]) -> String? {
        let forms = answers.flatMap(Grader.variants).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.contains("(") }
        for f in Set(forms).sorted(by: { $0.count > $1.count }) {
            let pattern = "\\b" + NSRegularExpression.escapedPattern(for: f) + "\\w*"
            if text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil {
                return text.replacingOccurrences(of: pattern, with: "______", options: [.regularExpression, .caseInsensitive])
            }
        }
        return nil
    }

    // MARK: 判分

    private func submit() {
        guard let item = current else { return }
        let r = SpellCheck.analyze(typed: typed, key: item.word)
        switch stage {
        case .solved:
            next()
        case .first:
            result = r
            let firstTime = !recorded.contains(item.id)
            if firstTime {
                recorded.insert(item.id)
                record(item, result: r)
                if r.isCorrect { firstRight += 1 } else { missed.append(Missed(id: item.id, word: r.target, error: r.error)) }
            }
            if r.isCorrect {
                stage = .solved(first: firstTime, variant: r.verdict == .variant)
            } else {
                stage = .second
            }
        case .second:
            result = r
            if r.isCorrect {
                stage = .solved(first: false, variant: r.verdict == .variant)
                requeue(item)
            } else {
                reveal = r
                typed = ""
                stage = .copy
            }
        case .copy:
            if r.isCorrect {
                result = r
                stage = .solved(first: false, variant: r.verdict == .variant)
                requeue(item)
            } else {
                shake += 1
            }
        }
        if !solved { focused = true }
    }

    private func record(_ item: SpellItem, result r: SpellResult) {
        let study = app.study
        switch item.source {
        case .card(let c): study.reviewSpell(c, correct: r.isCorrect, answer: typed, error: r.error)
        case .vocab(let v): study.reviewVocab(v, grade: r.isCorrect ? .good : .again, mode: "spell", answer: typed)
        case .drill: study.logSpell(key: item.logKey, correct: r.isCorrect, answer: typed)
        }
        if !r.isCorrect, let e = r.error {
            study.recordSpellError(key: item.logKey, word: r.target, typed: typed, error: e, origin: "practice")
        }
    }

    private func requeue(_ item: SpellItem) {
        guard !requeued.contains(item.id) else { return }
        requeued.insert(item.id)
        queue.append(item)
    }

    private func next() {
        withAnimation(.smooth) {
            index += 1
            typed = ""
            stage = .first
            result = nil
            reveal = nil
        }
        if index >= queue.count {
            audio.stop()
            lesson = onLesson == nil ? nil : app.study.pendingLesson()
        } else {
            focused = true
        }
    }

    private func finish() {
        audio.stop()
        Speaker.shared.stop()
        onFinish()
    }
}

/// 拼写比对的着色
enum SpellDiff {
    private static func piece(_ s: String, _ color: Color, underline: Bool = false, strike: Bool = false) -> AttributedString {
        var a = AttributedString(s)
        a.foregroundColor = color
        if underline { a.underlineStyle = .single }
        if strike { a.strikethroughStyle = .single }
        return a
    }

    /// 第一次拼错：只标出位置，不给出正确字母
    static func typed(_ r: SpellResult) -> AttributedString {
        var out = AttributedString()
        for m in r.marks {
            switch m.kind {
            case .same: out += piece(String(m.typed ?? " "), .primary)
            case .wrong: out += piece(String(m.typed ?? " "), Color.wrong, underline: true)
            case .extra: out += piece(String(m.typed ?? " "), Color.wrong, strike: true)
            case .swapped: out += piece(String(m.typed ?? " "), .orange, underline: true)
            case .missing: out += piece("_", Color.wrong)
            }
        }
        return out
    }

    /// 给出答案：漏掉和写错的字母标绿
    static func reveal(_ r: SpellResult) -> AttributedString {
        let display = Array(r.target.split(whereSeparator: \.isWhitespace).joined(separator: " "))
        let expected = r.marks.compactMap(\.expected)
        var out = AttributedString()
        var j = 0
        for m in r.marks {
            guard let e = m.expected else { continue }
            let ch = display.count == expected.count ? display[j] : e
            j += 1
            out += m.kind == .same ? piece(String(ch), .primary) : piece(String(ch), Color.correct, underline: true)
        }
        return out
    }
}

private struct Shake: GeometryEffect {
    var amount: CGFloat
    var animatableData: CGFloat {
        get { amount }
        set { amount = newValue }
    }
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 8 * sin(amount * .pi * 4), y: 0))
    }
}

// MARK: - 规律专项

struct SpellLessonView: View {
    let error: SpellError
    var onFinish: () -> Void
    @Environment(AppModel.self) private var app
    @State private var drill: [SpellItem]?
    @State private var ownCount = 0

    private let tint = Color.mint

    var body: some View {
        if let drill {
            SpellSessionView(items: drill, title: "专项 · " + error.title) {
                app.study.markLesson(error)
                onFinish()
            }
        } else if let lesson = error.lesson {
            GlassCard(cornerRadius: 28, padding: 26) {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Label(lesson.title, systemImage: error.symbol).font(.title2.weight(.bold)).foregroundStyle(tint)
                        Spacer()
                        Button("返回") { onFinish() }.buttonStyle(.borderless)
                    }
                    Text(lesson.rule)
                        .font(.system(size: 16)).lineSpacing(5)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    HStack(spacing: 8) {
                        ForEach(lesson.examples, id: \.self) { w in
                            Button { Speaker.shared.say(w, rate: Float(Speaker.practiceRate)) } label: {
                                Label(w, systemImage: "speaker.wave.2")
                            }
                            .buttonStyle(.glass)
                        }
                    }
                    Text(ownCount > 0 ? "练习里先出你最近拼错的 \(ownCount) 个同类词，再补几个常见词。" : "练习用 5 个常见词，不进入间隔复习。")
                        .font(.callout).foregroundStyle(.secondary)
                    Button { drill = app.lessonDrill(error) } label: {
                        Label("用 5 个词练一遍", systemImage: "play.fill").padding(.horizontal, 8).padding(.vertical, 4)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(tint)
                    .controlSize(.large)
                }
            }
            .onAppear { ownCount = app.study.spellErrorWords(error, limit: 3).count }
        }
    }
}

// MARK: - 字母数字听写

struct LetterGameView: View {
    var timed: Bool
    var onFinish: () -> Void
    @Environment(AppModel.self) private var app
    @AppStorage("letterScope") private var scope = "all"
    @AppStorage("letterBest") private var best = 0
    @State private var item: LetterItem?
    @State private var typed = ""
    @State private var checked: Bool?
    @State private var last: Answer?
    @State private var right = 0
    @State private var count = 0
    @State private var remaining = 60
    @State private var finished = false
    @State private var record = false
    @State private var round = 0
    @State private var focus: [Character] = []
    @State private var misses: [Answer] = []
    @FocusState private var focused: Bool

    private let rounds = 10
    private let tint = Color.mint

    struct Answer: Identifiable {
        let id = UUID()
        var item: LetterItem
        var typed: String
        var ok: Bool
    }

    private var kinds: [LetterKind] {
        switch scope {
        case "letters": LetterKind.letters
        case "numbers": LetterKind.numbers
        default: LetterKind.allCases
        }
    }

    var body: some View {
        GlassCard(cornerRadius: 28, padding: 26) {
            if finished {
                summary
            } else if let item {
                play(item)
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .task(id: round) { await run() }
        .onDisappear { Speaker.shared.stop() }
    }

    private func play(_ item: LetterItem) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Label(item.kind.title, systemImage: item.kind.symbol).font(.headline).foregroundStyle(tint)
                Spacer()
                if timed {
                    Text("\(remaining) 秒").font(.title3.weight(.semibold)).monospacedDigit()
                        .foregroundStyle(remaining <= 10 ? .orange : .primary)
                        .contentTransition(.numericText(countsDown: true))
                    Text("答对 \(right)").monospacedDigit().foregroundStyle(.secondary)
                } else {
                    Text("\(min(count + (checked == nil ? 1 : 0), rounds)) / \(rounds)").monospacedDigit().foregroundStyle(.secondary)
                }
                Button("结束") { finish() }.buttonStyle(.borderless)
            }
            HStack(spacing: 12) {
                Button { speak() } label: {
                    Image(systemName: "speaker.wave.2.fill").font(.title2).frame(width: 34, height: 34)
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.circle)
                .tint(tint)
                .keyboardShortcut("r", modifiers: .command)
                .help("再听一遍（⌘R）")
                Text(timed ? "听完写下来，按 Return 直接进入下一题" : "听完写下来，按 Return 检查").foregroundStyle(.secondary)
            }
            TextField(item.kind.placeholder, text: $typed)
                .textFieldStyle(.plain)
                .font(.system(size: 24, weight: .medium, design: .monospaced))
                .autocorrectionDisabled()
                .focused($focused)
                .padding(14)
                .background(.background.opacity(0.8), in: .rect(cornerRadius: 14))
                .onSubmit(submit)
                .disabled(checked != nil)
            if let ok = checked {
                HStack(spacing: 10) {
                    Image(systemName: ok ? "checkmark.seal.fill" : "xmark.seal.fill")
                        .foregroundStyle(ok ? Color.correct : Color.wrong)
                    if ok {
                        Text("对了").font(.headline)
                    } else {
                        Text("正确：").font(.headline)
                        Text(item.answer).font(.title3.weight(.bold).monospaced()).foregroundStyle(Color.correct)
                    }
                    Spacer()
                    Button { advance() } label: { Label("下一题", systemImage: "arrow.right") }
                        .buttonStyle(.glassProminent).tint(tint)
                        .keyboardShortcut(.return, modifiers: [])
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            } else if timed, let last {
                HStack(spacing: 8) {
                    Image(systemName: last.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(last.ok ? Color.correct : Color.wrong)
                    Text(last.ok ? "上一题对了" : "上一题：\(last.item.answer)").font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .animation(.smooth, value: checked)
    }

    private var summary: some View {
        VStack(spacing: 14) {
            Image(systemName: timed ? "stopwatch.fill" : "checkmark.seal.fill").font(.system(size: 40)).foregroundStyle(tint)
            Text(timed ? "60 秒答对 \(right) 题" : "答对 \(right) / \(count)").font(.title2.weight(.bold)).monospacedDigit()
            if timed, best > 0 {
                Text(record ? "新纪录" : "最佳 \(best) 题").foregroundStyle(record ? .orange : .secondary)
            }
            if !misses.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(misses) { m in
                        HStack(spacing: 10) {
                            Text(m.item.kind.title).font(.caption).foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
                            Text(m.item.answer).font(.body.weight(.semibold).monospaced()).foregroundStyle(Color.correct)
                            Text(m.typed.isEmpty ? "（没写）" : m.typed).font(.body.monospaced()).strikethrough().foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(14)
                .glassEffect(.regular, in: .rect(cornerRadius: 14))
            }
            HStack(spacing: 12) {
                Button("再来一轮") { round += 1 }.buttonStyle(.glassProminent).tint(tint).controlSize(.large)
                    .keyboardShortcut(.return, modifiers: [])
                Button("返回") { onFinish() }.buttonStyle(.glass).controlSize(.large)
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: 流程

    private func run() async {
        finished = false
        record = false
        right = 0
        count = 0
        misses = []
        last = nil
        remaining = 60
        focus = app.study.letterConfusions(limit: 4).compactMap(\.expected.first)
        nextItem()
        guard timed else { return }
        while remaining > 0, !finished {
            try? await Task.sleep(for: .seconds(1))
            if Task.isCancelled { return }
            if !finished { remaining -= 1 }
        }
        if !finished { finish() }
    }

    private func nextItem() {
        var rng = SystemRandomNumberGenerator()
        let kind = kinds.randomElement() ?? .name
        item = LetterGen.make(kind, focus: focus, rng: &rng)
        typed = ""
        checked = nil
        focused = true
        speak()
    }

    private func speak() {
        guard let item else { return }
        Speaker.shared.say(ssml: item.speech, fallback: item.plain, rate: Speaker.practiceRate)
    }

    private func submit() {
        guard let item, checked == nil, !finished else { return }
        let ok = LetterCheck.matches(item, typed: typed)
        app.study.logLetter(kind: item.kind, target: item.answer, answer: typed, correct: ok, timed: timed)
        if !ok, item.kind.spelled {
            let pairs = LetterCheck.confusions(typed: typed, answer: item.answer)
            if !pairs.isEmpty { app.study.addConfusions(pairs) }
        }
        count += 1
        let answer = Answer(item: item, typed: typed, ok: ok)
        if ok { right += 1 } else { misses.append(answer) }
        if timed {
            last = answer
            nextItem()
        } else {
            withAnimation(.smooth) { checked = ok }
        }
    }

    private func advance() {
        if count >= rounds { finish() } else { nextItem() }
    }

    private func finish() {
        Speaker.shared.stop()
        if timed, right > best {
            best = right
            record = true
        }
        withAnimation(.smooth) { finished = true }
    }
}
