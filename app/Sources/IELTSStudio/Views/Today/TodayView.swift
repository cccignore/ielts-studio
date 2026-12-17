import SwiftUI

struct TodayView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @AppStorage("examDate") private var examDate: Double = 0
    @AppStorage("dailyListening") private var dailyListening = 2
    @AppStorage("dailyReading") private var dailyReading = 2
    @AppStorage("targetBand") private var targetBand = 7.0
    @AppStorage("dailyWriting") private var dailyWriting = true
    @AppStorage("dailySpeaking") private var dailySpeaking = true
    @AppStorage("dailyWordMinutes") private var dailyWordMinutes = 6
    @AppStorage("flexibleDailyPlan") private var flexible = true
    @AppStorage("todayOverride") private var adjustment = Data()
    @AppStorage("examStyle") private var examStyle = "cd"
    @AppStorage("vocabTab") private var vocabTab = "words"

    @State private var estimate = SkillEstimate()
    @State private var speakingDone: [SpeakingRecord] = []
    @State private var speakingPick: SpeakingLaunch?
    @State private var speakingActive: SpeakingLaunch?
    @State private var hasKey: Bool?

    @State private var now = Date()
    @State private var day = DayProgress()
    @State private var activity = DailyActivity()
    @State private var plan: FlexiblePlan?
    @State private var brief: BriefRound?
    @State private var generator = BriefGenerator()
    @State private var briefError = false
    @State private var warmupScore: Int?
    @State private var wordDay: RoundDashboard?
    @State private var practicingWords = false
    @State private var applyingWords = false
    private var needsWords: Bool { goals.minutes > 0 && wordDay?.available == true && wordDay?.complete == false }
    @State private var weak: [CoachSnapshot.Skill] = []
    @State private var listeningPlan: [DailyBank.Pick] = []
    @State private var readingPlan: [DailyBank.Pick] = []
    @State private var writingPick: DailyPlan.Essay?
    @State private var catalog: DailyBank.Catalog?
    private var hotListening: [UnitSummary] { catalog?.hot["listening"] ?? [] }
    private var hotReading: [UnitSummary] { catalog?.hot["reading"] ?? [] }
    private var newUnits: [UnitSummary] { catalog?.recent ?? [] }
    private var hasBank: Bool { catalog != nil }
    @State private var loading = true

    private enum PanelKind { case edit, wrong, vocab, warmup, spelling }
    /// 弹窗要用的数据跟着弹窗一起传，避免弹窗读到上一次（或空）的队列
    private enum Panel: Identifiable {
        case edit(Date), wrong([ReviewCard]), vocab([VocabItem]), warmup(Date), spelling([SpellItem]), lesson(SpellError)
        var id: String {
            switch self {
            case .edit: "edit"
            case .wrong: "wrong"
            case .vocab: "vocab"
            case .warmup: "warmup"
            case .spelling: "spelling"
            case .lesson(let e): "lesson-" + e.rawValue
            }
        }
    }
    @State private var panel: Panel?

    private var defaults: DailyGoals {
        DailyGoals(listening: dailyListening, reading: dailyReading, writing: dailyWriting, speaking: dailySpeaking,
                   wordMinutes: dailyWordMinutes)
    }
    private var custom: DailyGoals? { DayOverride.goals(in: adjustment, on: now) }
    private var goals: DailyGoals { custom ?? defaults }
    private var target: Int {
        goals.total - (goals.minutes > 0 && wordDay?.available == false && wordDay?.complete == false ? 1 : 0)
    }
    private var doneCount: Int { goals.completed(day: day, activity: activity, wordsDone: wordDay?.complete == true) }
    private var reached: Bool { plan?.activity.completed == true }
    private var progressLabel: String {
        if flexible { return plan == nil ? "—" : reached ? "已达标" : "0/1" }
        return target == 0 ? "自由" : "\(doneCount)/\(target)"
    }
    private var daysLeft: Int {
        let cal = Calendar.current
        return cal.dateComponents([.day], from: cal.startOfDay(for: now),
                                  to: cal.startOfDay(for: Date(timeIntervalSince1970: examDate))).day ?? 0
    }

    private struct LoadKey: Equatable {
        let study: Int
        let bank: Int
        let reserved: Set<String>
        let goals: DailyGoals
        let style: String
        let exam: Double
    }
    private var loadKey: LoadKey {
        LoadKey(study: app.revision, bank: app.bankRevision, reserved: app.openRetestUnits, goals: goals, style: examStyle, exam: examDate)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.sectionGap) {
                hero
                planSection
                estimateSection
                if !newUnits.isEmpty { newSection }
                if !hotListening.isEmpty || !hotReading.isEmpty { hotSection }
            }
            .pageContent()
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .pageChrome("今日", tint: .indigo)
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // 切回 app 时只在跨天后重载；学习记录变化由各窗口自己 refresh
            let date = Date()
            if Calendar.current.isDate(date, inSameDayAs: now) { now = date } else { refresh() }
        }
        .task(id: loadKey) { await load() }
        .onWordReviewDue(wordDay?.refreshAt) {
            if !practicingWords {
                let date = Date()
                loadWords(on: date)
                loadPlan(on: date)
            }
        }
        .onChange(of: generator.revision) { _, _ in loadPlan(on: Date()) }
        .onDisappear { if generator.running { generator.cancel() } }
        .sheet(item: $brief, onDismiss: refresh) { round in
            BriefPracticeView(round: round).environment(app)
        }
        .alert("暂时无法读取短练，请检查本地题库和学习记录。", isPresented: $briefError) {
            Button("好", role: .cancel) {}
        }
        .sheet(item: $speakingActive, onDismiss: refresh) { launch in
            SpeakingSessionSheet(launch: launch).environment(app)
        }
        .task {
            hasKey = await Task.detached { Gemini.key() != nil }.value
        }
        .sheet(isPresented: $practicingWords, onDismiss: refresh) {
            WordSession().environment(app)
        }
        .sheet(isPresented: $applyingWords, onDismiss: refresh) {
            WordUseHome().environment(app)
        }
        .sheet(item: $panel, onDismiss: refresh) { selected in
            switch selected {
            case .edit(let date):
                TodayEditor(goals: goals, defaults: defaults) { value in
                    adjustment = value.map { DayOverride(date: date, goals: $0).encoded } ?? Data()
                }
            case .wrong(let queue):
                ReviewSessionView(queue: queue) { panel = nil }
                    .environment(app).frame(minWidth: 920, minHeight: 630)
            case .vocab(let queue):
                VocabReview(mode: .recall, queue: queue) { panel = nil }
                    .environment(app).frame(width: 800, height: 580)
            case .warmup(let date):
                DailyWarmupView(date: date) { panel = nil }.environment(app)
            case .spelling(let items):
                SpellSessionView(items: items, title: "今日拼写", onLesson: { panel = .lesson($0) }) { panel = nil }
                    .environment(app).padding(20).frame(width: 860, height: 600)
            case .lesson(let error):
                SpellLessonView(error: error) { panel = nil }
                    .environment(app).padding(20).frame(width: 860, height: 600)
            }
        }
    }

    private func refresh() {
        now = Date()
        app.refresh()
    }

    private func start(_ step: BreakStep) {
        switch step.task {
        case .skill(let subject):
            do { brief = try app.study.currentBrief(subject, minutes: step.minutes) }
            catch { briefError = true }
        case .words: practicingWords = true
        case .applied: applyingWords = true
        case .warmup: show(.warmup)
        case .mistakes: show(.wrong)
        case .notebook: show(.vocab)
        case .spelling: show(.spelling)
        }
    }

    private func show(_ kind: PanelKind) {
        let date = Date()
        switch kind {
        case .edit: panel = .edit(date)
        case .warmup: panel = .warmup(date)
        case .wrong:
            let queue = flexible ? reviewableCards() : Array(app.study.dueCards().prefix(5))
            if queue.isEmpty { app.selection = .wrongBook } else { panel = .wrong(queue) }
        case .vocab:
            let queue = VocabItem.reviewQueue(app.study.vocabItems(), limit: 10)
            if queue.isEmpty { vocabTab = "words"; app.selection = .vocab } else { panel = .vocab(queue) }
        case .spelling:
            let items = app.todaySpelling()
            if items.isEmpty {
                vocabTab = "spelling"
                app.selection = .vocab
            } else {
                panel = .spelling(items)
            }
        }
    }

    // MARK: 头部

    private var greeting: String {
        switch Calendar.current.component(.hour, from: Date()) {
        case 5..<11: return "早上好"
        case 11..<14: return "中午好"
        case 14..<19: return "下午好"
        default: return "晚上好"
        }
    }

    private var hero: some View {
        HStack(alignment: .center, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(greeting).font(.callout).foregroundStyle(.secondary)
                if examDate == 0 {
                    Text(now.formatted(.dateTime.month().day().weekday())).font(.title.bold())
                    SettingsLink { Text("设置考试日期") }.buttonStyle(.link)
                } else {
                    if daysLeft > 0 {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("距离考试")
                            Text("\(daysLeft)")
                                .font(.system(size: 44, weight: .heavy, design: .rounded))
                                .foregroundStyle(LinearGradient(colors: [.indigo, .cyan], startPoint: .leading, endPoint: .trailing))
                                .contentTransition(.numericText(value: Double(daysLeft)))
                            Text("天")
                        }.font(.system(size: 23, weight: .bold, design: .rounded))
                    } else {
                        Text(daysLeft == 0 ? "今天考试，加油！" : "考试日期已过").font(.title.bold())
                    }
                    Text(Date(timeIntervalSince1970: examDate).formatted(.dateTime.year().month().day().weekday()))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 20)
            metric("连续学习", "\(activity.streak)", unit: "天", color: .orange)
            heroDivider
            metric("待复习错题", "\(app.dueCount)", unit: "题", color: .pink)
            heroDivider
            metric("今日整篇", "\(day.completed)", unit: "篇", color: .green)
            heroDivider
            ZStack {
                ProgressRing(value: flexible ? (reached ? 1 : 0) : Double(doneCount) / Double(max(target, 1)), color: .indigo, lineWidth: 7)
                VStack(spacing: 0) {
                    Text(progressLabel).font(.system(size: 17, weight: .bold, design: .rounded)).monospacedDigit()
                    Text(flexible ? "一轮达标" : "今日任务").font(.system(size: 9)).foregroundStyle(.secondary)
                }
            }
            .frame(width: 72, height: 72)
            .padding(.leading, 22)
        }
        .padding(.horizontal, 24).padding(.vertical, 18)
        .glassEffect(.regular, in: .rect(cornerRadius: 26))
    }

    private var heroDivider: some View {
        Divider().frame(height: 40).padding(.horizontal, 2)
    }

    private func metric(_ title: String, _ value: String, unit: String, color: Color) -> some View {
        VStack(spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value).font(.system(size: 24, weight: .bold, design: .rounded)).monospacedDigit()
                    .contentTransition(.numericText())
                Text(unit).font(.caption).foregroundStyle(.secondary)
            }
            Text(title).font(.caption).foregroundStyle(color)
        }
        .frame(width: 88)
    }

    // MARK: 今日计划

    private var planSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(title: "今日计划", subtitle: planSubtitle) {
                Picker("计划方式", selection: $flexible) {
                    Text("科研优先").tag(true)
                    Text("按篇计划").tag(false)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 186)
                if !flexible { adjustGoals }
            }
            if flexible {
                if let plan {
                    BreakPlanView(plan: plan, generator: generator, start: start)
                        .id(Calendar.current.startOfDay(for: now))
                } else {
                    HStack {
                        Text("正在读取最近的学习记录…")
                        Button("重新读取") { refresh() }
                    }
                }
                DisclosureGroup("整篇练习与复习 · 选做") {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("沿用按篇目标，不影响今日达标。").foregroundStyle(.secondary)
                            Spacer()
                            adjustGoals
                        }
                        fullPlan
                    }.padding(.top, 12)
                }.padding(.horizontal, 6)
            } else {
                if loading {
                    ProgressView("正在选题…").frame(maxWidth: .infinity, minHeight: 92)
                } else {
                    suggestion
                }
                fullPlan
            }
        }
    }

    private var planSubtitle: String {
        if flexible {
            return reached ? "今天已达标 · 有空再加练" : "完成一项就达标 · 其余随时选做"
        }
        return custom == nil ? "弱项优先 · 近 30 天" : "已临时调整 · 明天恢复默认"
    }

    private var adjustGoals: some View {
        Button { show(.edit) } label: { Label("调整今天", systemImage: "slider.horizontal.3") }
            .buttonStyle(.glass)
    }

    private var fullPlan: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: Metrics.gap) {
                GlassCard {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("计划进度").font(.headline)
                        if target == 0 {
                            Text("今天自由练习，学习记录照常保存。").foregroundStyle(.secondary)
                        }
                        if goals.minutes > 0, let wordDay {
                            wordProgress(wordDay)
                        } else if goals.minutes > 0 && !loading {
                            Text("无法读取每日词库，请在单词本中重试。").foregroundStyle(.orange)
                        }
                        if goals.listening > 0 {
                            subject(.listening, count: goals.listening, picks: listeningPlan)
                        }
                        if goals.reading > 0 {
                            subject(.reading, count: goals.reading, picks: readingPlan)
                        }
                        if goals.writing {
                            goalLine(.writing, done: day.writingCount, target: 1)
                            if let essay = writingPick, day.writingCount == 0 {
                                practice(essay.unit, note: writingNote(essay), focus: essay.resume)
                            }
                        }
                        if goals.speaking {
                            goalLine(.speaking, done: activity.speakingCount, target: 1)
                            speakingPlan
                        }
                        if !loading && missingMaterials {
                            Divider()
                            HStack {
                                Text(hasBank ? "部分目标缺少可练的新题。" : "同步题库后，这里会按目标推荐整篇练习。")
                                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                Spacer()
                                Button("题库同步") { app.selection = .sync }.buttonStyle(.glass)
                            }
                        }
                    }
                }
                reviewCard.frame(width: 280)
            }
            if !extraActivity.isEmpty {
                Text("今天还完成了 " + extraActivity).font(.callout).foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
            }
        }
    }

    private func wordProgress(_ info: RoundDashboard) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 10) {
                Image(systemName: "character.book.closed.fill").foregroundStyle(.orange).frame(width: 20)
                Text("每日背词").font(.body.weight(.medium))
                ProgressView(value: info.complete ? 1 : info.round.progress)
                    .tint(.orange).padding(.horizontal, 8)
                Text(info.complete ? (info.count == 0 ? "已达标" : "已学 \(info.count) 轮") : "0/1 轮")
                    .monospacedDigit().foregroundStyle(.secondary)
                if info.complete { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.correct) }
            }
            HStack {
                Text(info.subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                Spacer()
                Button("语境实练") { applyingWords = true }.help("短文串词、整句听写和自主造句")
                if info.available {
                    Button(info.button) { practicingWords = true }.buttonStyle(.glassProminent).tint(.orange)
                }
                Button {
                    UserDefaults.standard.set("daily", forKey: "vocabTab")
                    app.selection = .vocab
                } label: { Image(systemName: "chart.bar") }.help("查看每日词汇和学习统计")
            }.buttonStyle(.glass).padding(.leading, 30)
        }
    }

    private var missingMaterials: Bool {
        day.attempts.filter { $0.channel == "listening" }.count + listeningPlan.count < goals.listening ||
        day.attempts.filter { $0.channel == "reading" }.count + readingPlan.count < goals.reading ||
        (goals.writing && day.writingCount == 0 && writingPick == nil)
    }

    private var extraActivity: String {
        var items = [String]()
        if activity.wrongCount > 0 { items.append("错题 \(activity.wrongCount) 道") }
        if activity.vocabCount > 0 { items.append("单词 \(activity.vocabCount) 个") }
        if activity.spellCount > 0 { items.append("拼写 \(activity.spellCount) 个") }
        if activity.dictationCount > 0 { items.append("听写 \(activity.dictationCount) 句") }
        if activity.retestCount > 0 { items.append("复测 \(activity.retestCount) 篇") }
        if !goals.speaking && activity.speakingCount > 0 { items.append("口语 \(activity.speakingCount) 次") }
        return items.joined(separator: "  ·  ")
    }

    @ViewBuilder private var suggestion: some View {
        if let (skill, pick) = DailyPlan.focus(weak, picks: listeningPlan + readingPlan) {
            let cause = skill.causes.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.first
            let reason = "近 30 天首答 \(skill.total - skill.missed)/\(skill.total)" + (cause.map { " · 已标错因「\($0.key)」" } ?? "")
            next("优先练习 · " + skill.title, pick.unit.title, reason, "开始整篇", symbol: "scope") {
                openWindow(id: "exam", value: pick.id)
            }
        } else if let essay = writingPick, essay.resume {
            essayAction(essay)
        } else if app.dueCount > 0 && activity.wrongCount == 0 && hasBank {
            next("到期复习", "先复习 \(min(5, app.dueCount)) 道错题", "按到期顺序复习，单独记录进度。", "复习错题", symbol: "arrow.triangle.2.circlepath") {
                show(.wrong)
            }
        } else if let pick = listeningPlan.first ?? readingPlan.first {
            let title = pick.unit.channel == "listening" ? "听力" : "阅读"
            next("下一篇 · " + title, pick.unit.title, "按专辑和热度挑选 · " + pick.reason, "开始整篇", symbol: pick.unit.channel == "listening" ? "headphones" : "book.pages") {
                openWindow(id: "exam", value: pick.id)
            }
        } else if let essay = writingPick {
            essayAction(essay)
        } else if goals.speaking && activity.speakingCount == 0 {
            if let pick = speakingPick, hasKey == true {
                next("今日口语", pick.mode.title, pick.summary.isEmpty ? pick.mode.subtitle : pick.summary,
                     "开始口语", symbol: "mic") { speakingActive = pick }
            } else {
                next("今日口语", "完成一次口语练习", "进入口语页选择话题并检查语音设置。", "去练口语", symbol: "mic") {
                    app.selection = .speaking
                }
            }
        } else if needsWords, let info = wordDay {
            next("每日背词 · 约 6 分钟", info.subtitle, info.detail, info.button, symbol: "character.book.closed.fill") {
                practicingWords = true
            }
        } else if app.vocabDue > 0 && activity.vocabCount == 0 {
            next("到期复习", "回想 \(min(10, app.vocabDue)) 个单词", "结合收词时的原句，先回忆，再核对。", "开始认词", symbol: "character.book.closed") {
                show(.vocab)
            }
        } else if app.spellDue > 0 && activity.spellCount == 0 {
            next("今日拼写", "拼写 \(min(SpellPlan.limit, app.spellDue)) 个词", "先听再写，拼错先看提示自己改，约 6 分钟。", "开始拼写", symbol: "character.cursor.ibeam") {
                show(.spelling)
            }
        } else {
            let completed = target > 0 && doneCount >= target
            let label = completed ? "今日目标已完成 · 选做" : "阅读热身 · 约 5 分钟"
            let detail = warmupScore.map { "首答 \($0)/3 · 已计入连续学习，热身单独计分。" } ?? "3 道原创判断题 · 附中文解析 · 不占整篇目标"
            next(label, DailyWarmup.forDay(now).title, detail, warmupScore == nil ? "开始热身" : "回顾解析", symbol: completed ? "checkmark.seal" : "book.pages") {
                show(.warmup)
            }
        }
    }

    private func writingNote(_ essay: DailyPlan.Essay) -> String {
        essay.label + (essay.resume ? " · 上次未写完" : " · \(essay.minutes) 分钟")
    }

    private func essayAction(_ essay: DailyPlan.Essay) -> some View {
        next("今日写作", essay.unit.title, writingNote(essay), essay.resume ? "继续草稿" : "开始写作", symbol: "square.and.pencil") {
            openWindow(id: "writing", value: essay.unit.id)
        }
    }

    private func next(_ label: String, _ title: String, _ detail: String, _ button: String, symbol: String,
                      action: @escaping () -> Void) -> some View {
        GlassCard(tint: .indigo) {
            HStack(spacing: 16) {
                Image(systemName: symbol).font(.title2.weight(.medium)).foregroundStyle(.white)
                    .frame(width: 44, height: 44).background(.indigo.gradient, in: .rect(cornerRadius: 13))
                VStack(alignment: .leading, spacing: 4) {
                    Text(label).font(.callout.weight(.semibold)).foregroundStyle(.indigo)
                    Text(title).font(.title2.bold()).lineLimit(2)
                    Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Button(button, action: action).buttonStyle(.glassProminent).tint(.indigo).controlSize(.large)
            }
        }
    }

    private func goalLine(_ item: SidebarItem, done: Int, target: Int) -> some View {
        HStack(spacing: 10) {
            Image(systemName: item.symbol).foregroundStyle(item == .speaking ? Color.speaking : .channel(item.rawValue)).frame(width: 20)
            Text(item.title).font(.body.weight(.medium))
            ProgressView(value: Double(min(done, target)), total: Double(target))
                .tint(item == .speaking ? Color.speaking : .channel(item.rawValue)).padding(.horizontal, 8)
            Text("\(done)/\(target) \(item == .speaking ? "次" : "篇")").monospacedDigit().foregroundStyle(.secondary)
            if done >= target { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.correct) }
        }.contentShape(.rect)
    }

    private func subject(_ item: SidebarItem, count: Int, picks: [DailyBank.Pick]) -> some View {
        let done = day.attempts.filter { $0.channel == item.rawValue }
        return VStack(spacing: 10) {
            goalLine(item, done: done.count, target: count)
            ForEach(done.prefix(3)) { attempt in
                HStack {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.correct)
                    Text(attempt.title).lineLimit(1)
                    Spacer()
                    Text("\(attempt.correct)/\(attempt.total)").monospacedDigit()
                }.font(.callout).foregroundStyle(.secondary)
            }
            ForEach(picks) { pick in
                practice(pick.unit, note: pick.reason, focus: pick.focus)
            }
        }
    }

    private func practice(_ unit: UnitSummary, note: String, focus: Bool) -> some View {
        let tint = Color.channel(unit.channel)
        return Button { openWindow(id: unit.channel == "writing" ? "writing" : "exam", value: unit.id) } label: {
            HStack(spacing: 10) {
                if focus { Image(systemName: "scope").foregroundStyle(tint).frame(width: 20) }
                else { PartBadge(part: unit.partNo, tint: tint) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(unit.title).lineLimit(1)
                    Text(note).font(.caption).foregroundStyle(focus ? Color.indigo : Color.secondary).lineLimit(2)
                }
                Spacer(minLength: 4)
                Image(systemName: "play.circle.fill").font(.title3).foregroundStyle(tint.gradient)
            }.contentShape(.rect)
        }.buttonStyle(.plain).help(unit.titleZh ?? unit.title)
    }

    private var speakingPlan: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(speakingDone.prefix(2)) { r in
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.correct)
                    Text(r.mode.title).strikethrough(color: .secondary).foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    if let o = r.report?.overall {
                        Text(String(format: "%.1f", o)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            }
            if hasKey == false {
                SettingsLink { Text("设置 Gemini API key") }.buttonStyle(.link)
            } else if hasKey == true, let p = speakingPick {
                Text(p.mode.title + " · " + (p.summary.isEmpty ? p.mode.subtitle : p.summary))
                    .font(.callout.weight(.medium)).lineLimit(3)
                Button { speakingActive = p } label: {
                    Label(speakingDone.isEmpty ? "开始" : "再练一次", systemImage: "mic.fill")
                }
                .buttonStyle(.glass)
            }
        }
    }

    private var todaySpeakingMode: SpeakingMode {
        let cal = Calendar.current
        if cal.component(.weekday, from: Date()) == 1 { return .full }
        return [SpeakingMode.part1, .part2, .part3][Int(SpeakingPlanner.todaySeed % 3)]
    }

    // MARK: 四科估分

    private var estimateSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "四科估分", subtitle: "按最近的成绩估算") {
                Menu {
                    ForEach(Array(stride(from: 5.0, through: 9.0, by: 0.5)), id: \.self) { b in
                        Button(Band.text(b)) { targetBand = b }
                    }
                } label: {
                    Label("目标 \(Band.text(targetBand))", systemImage: "target")
                }
                .menuStyle(.button).buttonStyle(.glass).fixedSize()
            }
            GlassEffectContainer(spacing: 4) {
                HStack(spacing: Metrics.gap) {
                    skillTile("听力", symbol: "headphones", tint: .channel("listening"), estimate.listening)
                    skillTile("阅读", symbol: "book.pages", tint: .channel("reading"), estimate.reading)
                    skillTile("写作", symbol: "pencil.and.scribble", tint: .channel("writing"), estimate.writing)
                    skillTile("口语", symbol: "mic", tint: .speaking, estimate.speaking)
                    overallTile
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// 离目标差得最多的一科
    private var weakest: String? {
        let list = [("听力", estimate.listening.band), ("阅读", estimate.reading.band),
                    ("写作", estimate.writing.band), ("口语", estimate.speaking.band)]
        return list.compactMap { n, b in b.map { (n, targetBand - $0) } }.filter { $0.1 > 0 }.max { $0.1 < $1.1 }?.0
    }

    private func skillTile(_ title: String, symbol: String, tint: Color, _ s: SkillEstimate.Skill) -> some View {
        let isWeakest = weakest == title
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(title, systemImage: symbol).font(.callout).foregroundStyle(tint)
                Spacer()
                if isWeakest { Pill(text: "最需要补", color: .orange) }
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(s.band.map(Band.text) ?? "–")
                    .font(.system(size: 26, weight: .bold, design: .rounded)).monospacedDigit()
                    .contentTransition(.numericText())
                if let b = s.band {
                    let gap = targetBand - b
                    Text(gap > 0 ? "差 \(Band.text(gap))" : "已达标")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(gap > 0 ? Color.orange : Color.correct)
                }
            }
            Text(s.basis).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .glassEffect(.regular.tint((isWeakest ? Color.orange : tint).opacity(isWeakest ? 0.14 : 0.08)),
                     in: .rect(cornerRadius: Metrics.corner))
    }

    private var overallTile: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("总分", systemImage: "sum").font(.callout).foregroundStyle(.indigo)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(estimate.overall.map(Band.text) ?? "–")
                    .font(.system(size: 26, weight: .heavy, design: .rounded)).monospacedDigit()
                    .foregroundStyle(LinearGradient(colors: [.indigo, .cyan], startPoint: .leading, endPoint: .trailing))
                if let o = estimate.overall {
                    let gap = targetBand - o
                    Text(gap > 0 ? "差 \(Band.text(gap))" : "已达标")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(gap > 0 ? Color.orange : Color.correct)
                }
            }
            Text(estimate.overall == nil ? "四科都有成绩后计算" : "目标 \(Band.text(targetBand))")
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .glassEffect(.regular.tint(Color.indigo.opacity(0.1)), in: .rect(cornerRadius: Metrics.corner))
    }

    private var reviewCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 14) {
                Text("复习与加练").font(.headline)
                shortcut(.wrongBook, app.dueCount > 0 ? "\(app.dueCount) 题到期" : "无到期") { show(.wrong) }
                shortcut(.vocab, app.vocabDue > 0 ? "\(app.vocabDue) 词到期" : "无到期") { show(.vocab) }
                shortcut(.vocab, app.spellDue > 0 ? "\(app.spellDue) 个到期" : "加练", title: "今日拼写",
                         symbol: "character.cursor.ibeam") { show(.spelling) }
                if needsWords || !listeningPlan.isEmpty || !readingPlan.isEmpty || writingPick != nil ||
                    (goals.speaking && activity.speakingCount == 0) ||
                    (app.dueCount > 0 && activity.wrongCount == 0 && hasBank) ||
                    (app.vocabDue > 0 && activity.vocabCount == 0) ||
                    (app.spellDue > 0 && activity.spellCount == 0) {
                    shortcut(.reading, warmupScore.map { "首答 \($0)/3" } ?? "3 道题", title: "阅读热身") { show(.warmup) }
                }
                Divider()
                if !goals.speaking {
                    Label("口语加练", systemImage: "mic").foregroundStyle(Color.speaking)
                    speakingPlan
                    Divider()
                }
                shortcut(.coach, "查看分析") { app.selection = .coach }
                if let skill = weak.first, hasBank {
                    Text("\(skill.title) · 首答 \(skill.total - skill.missed)/\(skill.total)")
                        .font(.callout).foregroundStyle(.secondary)
                    Button("同题型新题复测") { openWindow(id: "retest", value: RetestSpec(skill: skill, days: 30)) }
                        .buttonStyle(.glass)
                } else {
                    Text("按近 30 天首答选题。每种题型至少做过 5 道、错过 2 道且正确率低于 80% 时优先推荐。")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func shortcut(_ item: SidebarItem, _ detail: String, title: String? = nil, symbol: String? = nil,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol ?? item.symbol).foregroundStyle(.indigo).frame(width: 20)
                Text(title ?? item.title)
                Spacer()
                Text(detail).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }.contentShape(.rect)
        }.buttonStyle(.plain)
    }

    // MARK: 新题

    private var newSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "最近 30 天新入库", subtitle: "\(newUnits.count) 篇")
            ListPanel {
                ForEach(Array(newUnits.prefix(6).enumerated()), id: \.element.id) { i, u in
                    if i > 0 { RowDivider() }
                    UnitRow(unit: u, progress: app.progress[u.id], tint: .channel(u.channel)) {
                        openWindow(id: "exam", value: u.id)
                    }
                }
            }
        }
    }

    // MARK: 热榜

    private var hotSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "7 天热榜", subtitle: "最近大家都在做的题")
            HStack(alignment: .top, spacing: Metrics.gap) {
                if !hotListening.isEmpty { hotColumn("听力", rows: hotListening, tint: .channel("listening")) }
                if !hotReading.isEmpty { hotColumn("阅读", rows: hotReading, tint: .channel("reading")) }
            }
        }
    }

    private func hotColumn(_ title: String, rows: [UnitSummary], tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: title == "听力" ? "headphones" : "book.pages")
                .font(.headline).foregroundStyle(tint).padding(.leading, 4)
            ListPanel {
                ForEach(Array(rows.enumerated()), id: \.element.id) { i, u in
                    if i > 0 { RowDivider(inset: 90) }
                    UnitRow(unit: u, progress: app.progress[u.id], tint: tint, rank: i + 1) {
                        openWindow(id: "exam", value: u.id)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// 今日计划里的听力提前把录音下载到本地，打开就能播，机考模式也不用再等
    private func prefetchAudio(_ units: [UnitSummary]) {
        let items: [(URL, String)] = units.compactMap { u in
            guard let p = app.bank.loadExam(u.id)?.parts.first, let url = p.audioURL, !AudioController.isCached(p.id) else { return nil }
            return (url, p.id)
        }
        guard !items.isEmpty else { return }
        Task.detached(priority: .utility) {
            for (url, key) in items { _ = await AudioController.prefetch(url, cacheKey: key) }
        }
    }

    private func loadWords(on date: Date) {
        wordDay = goals.minutes > 0 ? try? app.study.roundDashboard(exam: examDate > 0 ? Date(timeIntervalSince1970: examDate) : nil, on: date) : nil
    }

    private func reviewableCards() -> [ReviewCard] {
        guard app.dueCount > 0, app.bank.isReady else { return [] }
        return Array(app.study.dueCards().lazy.filter { card in
            let keys = app.bank.answerKeys(card.unitId)
            guard keys[card.qNumber] != nil, let unit = app.bank.loadExam(card.unitId),
                  let group = unit.groups.first(where: { $0.questionNumbers.contains(card.qNumber) }) else { return false }
            return Grader.completeKeys(keys, for: group.kind == .multiple ? group.questionNumbers : [card.qNumber])
        }.prefix(5))
    }

    private func loadPlan(on date: Date) {
        guard var recent = try? app.study.breakActivity(on: date) else { plan = nil; return }
        if wordDay?.legacyComplete == true { recent.otherPractice = true }
        let use = wordDay.flatMap { try? app.study.wordUsePlan($0) }
        plan = FlexiblePlan(activity: recent, weak: weak.compactMap { BriefSubject(rawValue: $0.channel) },
                            dueWords: wordDay?.day.due.count ?? 0, wordsAvailable: wordDay?.available == true,
                            resumeWords: wordDay?.resuming == true, resumeApplied: use?.current != nil,
                            appliedAvailable: use?.local != nil, wrong: reviewableCards().count,
                            notebook: app.vocabDue, spelling: app.spellDue, spellingNew: app.spellNewLeft > 0,
                            profile: (try? app.study.briefProfile(on: date)) ?? .init())
    }

    private func load() async {
        let date = Date()
        now = date
        day = app.study.dayProgress(on: date)
        warmupScore = app.study.warmupScore(on: date)
        activity = app.study.dailyActivity(on: date)
        loadWords(on: date)
        estimate = app.study.skillEstimate()
        speakingDone = app.study.speakingToday().filter { record in
            (record.report?.overall ?? 0) > 0 || record.turns.contains {
                $0.role == "candidate" && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        }
        speakingPick = SpeakingLaunch.make(todaySpeakingMode, study: app.study,
                                            seed: SpeakingPlanner.todaySeed &+ UInt64(activity.speakingCount))
        weak = DailyPlan.priorities((try? CoachSnapshot.read(store: app.study, days: 30, now: date).skills) ?? [])
        loadPlan(on: date)
        if catalog?.revision != app.bankRevision {
            // 只在题库变了、需要重建目录时显示“正在选题”，平时刷新保留原来的推荐直到新结果出来
            loading = true
            let fresh = await DailyBank.catalog(revision: app.bankRevision)
            guard !Task.isCancelled else { return }
            catalog = fresh
        }
        let leftListening = goals.listening - day.attempts.filter { $0.channel == "listening" }.count
        let leftReading = goals.reading - day.attempts.filter { $0.channel == "reading" }.count
        writingPick = hasBank && goals.writing && day.writingCount == 0
            ? DailyPlan.essay(catalog?.choices["writing"] ?? [], drafts: activity.writingDrafts,
                              done: app.study.writingDone(), on: date)
            : nil
        let exclude = app.study.attemptedUnits().union(app.openRetestUnits)
        func candidates(_ channel: String) -> [UnitSummary] {
            catalog?.choices[channel]?.filter { !exclude.contains($0.id) } ?? []
        }
        let hear = leftListening > 0 ? candidates("listening") : []
        let read = leftReading > 0 ? candidates("reading") : []
        let priorities = weak
        async let listening = DailyBank.recommendations(channel: "listening", candidates: hear, weak: priorities, limit: leftListening)
        async let reading = DailyBank.recommendations(channel: "reading", candidates: read, weak: priorities, limit: leftReading)
        let picks = await (listening, reading)
        guard !Task.isCancelled else { return }
        listeningPlan = picks.0
        readingPlan = picks.1
        prefetchAudio(listeningPlan.map(\.unit))
        loading = false
    }
}
