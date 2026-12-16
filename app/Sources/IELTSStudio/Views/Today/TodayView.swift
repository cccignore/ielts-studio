import SwiftUI

struct TodayView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @AppStorage("examDate") private var examDate: Double = Date().addingTimeInterval(60 * 86400).timeIntervalSince1970
    @AppStorage("dailyListening") private var dailyListening = 2
    @AppStorage("dailyReading") private var dailyReading = 2
    @AppStorage("targetBand") private var targetBand = 7.0

    @State private var listeningPlan: [UnitSummary] = []
    @State private var readingPlan: [UnitSummary] = []
    @State private var writingPick: UnitSummary?
    @State private var doneToday: [AttemptRecord] = []
    @State private var hotListening: [UnitSummary] = []
    @State private var hotReading: [UnitSummary] = []
    @State private var newUnits: [UnitSummary] = []
    @State private var streak = 0
    @State private var estimate = SkillEstimate()
    @State private var speakingDone: [SpeakingRecord] = []
    @State private var speakingPick: SpeakingLaunch?
    @State private var speakingActive: SpeakingLaunch?
    @State private var hasKey: Bool?

    private var daysLeft: Int {
        let cal = Calendar.current
        return max(0, cal.dateComponents([.day], from: cal.startOfDay(for: Date()),
                                         to: cal.startOfDay(for: Date(timeIntervalSince1970: examDate))).day ?? 0)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.sectionGap) {
                hero
                estimateSection
                planSection
                if !newUnits.isEmpty { newSection }
                hotSection
            }
            .pageContent()
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .pageChrome("今日", tint: .indigo)
        .onChange(of: "\(app.revision)-\(app.bankRevision)-\(dailyListening)-\(dailyReading)", initial: true) { load() }
        .sheet(item: $speakingActive, onDismiss: load) { launch in
            SpeakingSessionSheet(launch: launch).environment(app)
        }
        .task {
            let has = await Task.detached { Gemini.key() != nil }.value
            hasKey = has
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

    /// 听力、阅读各几篇，写作一篇，口语一次
    private var target: Int { dailyListening + dailyReading + 2 }
    private var doneCount: Int { min(target, doneToday.count + min(1, speakingDone.count)) }

    private var hero: some View {
        HStack(alignment: .center, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(greeting).font(.callout).foregroundStyle(.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("距离考试").font(.system(size: 24, weight: .bold, design: .rounded))
                    Text("\(daysLeft)")
                        .font(.system(size: 46, weight: .heavy, design: .rounded))
                        .foregroundStyle(LinearGradient(colors: [.indigo, .cyan], startPoint: .leading, endPoint: .trailing))
                        .contentTransition(.numericText(value: Double(daysLeft)))
                    Text("天").font(.system(size: 24, weight: .bold, design: .rounded))
                }
                Text(Date(timeIntervalSince1970: examDate).formatted(.dateTime.year().month().day().weekday()))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 20)
            metric("连续学习", "\(streak)", unit: "天", color: .orange)
            heroDivider
            metric("待复习错题", "\(app.dueCount)", unit: "题", color: .pink)
            heroDivider
            metric("今日已做", "\(doneToday.count)", unit: "篇", color: .green)
            heroDivider
            ZStack {
                ProgressRing(value: Double(doneCount) / Double(max(target, 1)), color: .indigo, lineWidth: 7)
                VStack(spacing: 0) {
                    Text("\(doneCount)/\(target)").font(.system(size: 17, weight: .bold, design: .rounded)).monospacedDigit()
                    Text("今日任务").font(.system(size: 9)).foregroundStyle(.secondary)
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
        .frame(width: 96)
    }

    // MARK: 今日计划：四张等高卡片

    private var planSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "今日计划", subtitle: "按专辑顺序和热度挑还没做过的题")
            // 同一行的玻璃卡片放进一个容器，合成一次（间距小于卡片间隔，不会融在一起）
            GlassEffectContainer(spacing: 4) {
                HStack(alignment: .top, spacing: Metrics.gap) {
                    planColumn(title: "听力", channel: "listening", items: listeningPlan, symbol: "headphones")
                    planColumn(title: "阅读", channel: "reading", items: readingPlan, symbol: "book.pages")
                    writingCard
                    speakingCard
                    reviewCard
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func planCard<Content: View>(_ title: String, symbol: String, tint: Color, note: String?,
                                         @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(title, systemImage: symbol).font(.headline).foregroundStyle(tint)
                Spacer()
                if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
            }
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .glassEffect(.regular.tint(tint.opacity(0.08)), in: .rect(cornerRadius: Metrics.corner))
    }

    private func planColumn(title: String, channel: String, items: [UnitSummary], symbol: String) -> some View {
        let tint = Color.channel(channel)
        let done = doneToday.filter { $0.channel == channel }
        return planCard(title, symbol: symbol, tint: tint, note: "已完成 \(done.count)") {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(done.prefix(3)) { a in
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.correct)
                        Text(a.title).lineLimit(1).strikethrough(color: .secondary).foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        Text("\(a.correct)/\(a.total)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                if items.isEmpty && done.isEmpty {
                    Text("题目同步完成后会出现在这里").font(.callout).foregroundStyle(.secondary)
                }
                ForEach(items) { u in
                    Button { openWindow(id: "exam", value: u.id) } label: {
                        HStack(spacing: 10) {
                            PartBadge(part: u.partNo, tint: tint)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(u.title).lineLimit(1)
                                if let zh = u.titleZh { Text(zh).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                            }
                            Spacer(minLength: 4)
                            Image(systemName: "play.circle.fill").font(.title3).foregroundStyle(tint.gradient)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var writingCard: some View {
        planCard("写作", symbol: "pencil.and.scribble", tint: .channel("writing"),
                 note: writingPick.map { $0.taskType?.hasPrefix("task1") == true ? "小作文 · 20 分钟" : "大作文 · 40 分钟" }) {
            VStack(alignment: .leading, spacing: 10) {
                if let w = writingPick {
                    Text(w.title).font(.callout.weight(.medium)).lineLimit(2)
                    if let zh = w.titleZh { Text(zh).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    Spacer(minLength: 0)
                    Button { openWindow(id: "writing", value: w.id) } label: { Label("写这一篇", systemImage: "square.and.pencil") }
                        .buttonStyle(.glass)
                } else {
                    Text("写作题同步后会推荐一题").font(.callout).foregroundStyle(.secondary)
                }
            }
            .frame(maxHeight: .infinity, alignment: .topLeading)
        }
    }

    /// 口语：周日完整模考，其余日子 Part 1、2、3 轮流；题目从题库里挑没练过的，一天之内不变
    private var speakingCard: some View {
        planCard("口语", symbol: "mic", tint: .speaking,
                 note: speakingDone.isEmpty ? speakingPick?.mode.title : "已完成 \(speakingDone.count)") {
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
                    Text("先在设置 › AI 口语 里填 Gemini API key").font(.callout).foregroundStyle(.secondary)
                } else if let p = speakingPick {
                    Text(p.summary.isEmpty ? p.mode.subtitle : p.summary)
                        .font(.callout.weight(.medium)).lineLimit(3)
                    Spacer(minLength: 0)
                    Button { speakingActive = p } label: {
                        Label(speakingDone.isEmpty ? "开始" : "再练一次", systemImage: "mic.fill")
                    }
                    .buttonStyle(.glass)
                }
            }
            .frame(maxHeight: .infinity, alignment: .topLeading)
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
        planCard("复习", symbol: "arrow.triangle.2.circlepath", tint: .pink, note: nil) {
            VStack(alignment: .leading, spacing: 10) {
                reviewLine("错题", count: app.dueCount, symbol: "xmark.seal") { app.selection = .wrongBook }
                reviewLine("单词", count: app.vocabDue, symbol: "character.book.closed") { app.selection = .vocab }
                Spacer(minLength: 0)
                Text(app.dueCount + app.vocabDue == 0 ? "今天没有到期的复习" : "先复习再做新题，记得更牢")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func reviewLine(_ title: String, count: Int, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).foregroundStyle(.pink).frame(width: 20)
                Text(title)
                Spacer()
                Text(count == 0 ? "无" : "\(count) 个到期")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(count == 0 ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.pink))
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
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
                hotColumn("听力", rows: hotListening, tint: .channel("listening"))
                hotColumn("阅读", rows: hotReading, tint: .channel("reading"))
            }
        }
    }

    private func hotColumn(_ title: String, rows: [UnitSummary], tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: title == "听力" ? "headphones" : "book.pages")
                .font(.headline).foregroundStyle(tint).padding(.leading, 4)
            ListPanel {
                if rows.isEmpty { Text("暂无数据").foregroundStyle(.secondary).padding(14) }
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

    // MARK: 数据

    private func load() {
        let cal = Calendar.current
        doneToday = app.study.recentAttempts(limit: 50).filter { cal.isDateInToday($0.startedAt) }
        streak = app.study.streak()
        estimate = app.study.skillEstimate()
        speakingDone = app.study.speakingToday()
        // 今天练过之后换一组题，种子跟着练习次数变
        speakingPick = SpeakingLaunch.make(todaySpeakingMode, study: app.study,
                                           seed: SpeakingPlanner.todaySeed &+ UInt64(speakingDone.count))
        let progress = app.progress
        listeningPlan = plan(channel: "listening", count: dailyListening - doneToday.filter { $0.channel == "listening" }.count, progress: progress)
        readingPlan = plan(channel: "reading", count: dailyReading - doneToday.filter { $0.channel == "reading" }.count, progress: progress)
        prefetchAudio(listeningPlan)
        let done = app.study.writingDone()
        let writing = app.bank.units(channel: "writing").filter { $0.hasContent && !done.contains($0.id) }
        let wantTask1 = cal.component(.day, from: Date()) % 2 == 0
        writingPick = writing.first { ($0.taskType?.hasPrefix("task1") ?? false) == wantTask1 } ?? writing.first
        hotListening = app.bank.hotRows(channel: "listening").sorted { ($0.heat ?? 0) > ($1.heat ?? 0) }
            .prefix(8).compactMap { app.bank.unit($0.id) }
        hotReading = app.bank.hotRows(channel: "reading").sorted { ($0.heat ?? 0) > ($1.heat ?? 0) }
            .prefix(8).compactMap { app.bank.unit($0.id) }
        newUnits = (app.bank.units(channel: "listening") + app.bank.units(channel: "reading"))
            .filter { $0.isNew && $0.hasContent }
            .sorted { $0.id > $1.id }
            .prefix(12).map { $0 }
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

    /// 按专辑顺序（当月高频优先）+ 热度，挑还没做过的题
    private func plan(channel: String, count: Int, progress: [String: UnitProgress]) -> [UnitSummary] {
        guard count > 0 else { return [] }
        var seen = Set<String>()
        var picked: [UnitSummary] = []
        let albums = app.bank.albums().filter { $0.kind == "album" && $0.channel == channel }
        for a in albums {
            let candidates = app.bank.units(inAlbum: a.id)
                .filter { $0.hasContent && progress[$0.id] == nil && !seen.contains($0.id) }
                .sorted { ($0.heat ?? 0) > ($1.heat ?? 0) }
            for u in candidates where picked.count < count {
                picked.append(u)
                seen.insert(u.id)
            }
            if picked.count >= count { break }
        }
        return picked
    }
}
