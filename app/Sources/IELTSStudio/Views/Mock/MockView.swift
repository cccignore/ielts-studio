import Charts
import SwiftUI

/// 按真实考试结构组一套题：听力 Part 1–4、阅读 Part 1–3、写作 Task 1 + Task 2。
enum MockPlanner {
    static let channels = ["listening", "reading", "writing"]

    static func slots(_ channel: String) -> [String] {
        switch channel {
        case "listening": return ["Part 1", "Part 2", "Part 3", "Part 4"]
        case "reading": return ["Part 1", "Part 2", "Part 3"]
        default: return ["Task 1", "Task 2"]
        }
    }

    /// 每个位置优先选：已有答案（交卷即出分）> 没做过 > 热度高，再在前几名里随机，避免每次都是同一套
    static func pick(_ channel: String, units: [UnitSummary], done: Set<String>, exclude: Set<String> = []) -> [UnitSummary] {
        slots(channel).compactMap { slot in
            let pool = units.filter { $0.hasContent && !$0.isMemoryLink && fits($0, slot: slot, channel: channel) }
            let fresh = pool.filter { !exclude.contains($0.id) }
            let ranked = (fresh.isEmpty ? pool : fresh).sorted { score($0, done) > score($1, done) }
            return ranked.prefix(8).randomElement()
        }
    }

    private static func fits(_ u: UnitSummary, slot: String, channel: String) -> Bool {
        if channel == "writing" { return (u.taskType?.hasPrefix("task1") ?? false) == (slot == "Task 1") }
        return u.partNo == slot
    }

    private static func score(_ u: UnitSummary, _ done: Set<String>) -> Int {
        (u.hasAnswers ? 2000 : 0) + (done.contains(u.id) ? 0 : 1000) + min(u.heat ?? 0, 999)
    }

    static func title(_ channel: String) -> String {
        switch channel {
        case "listening": return "听力模考"
        case "reading": return "阅读模考"
        default: return "写作模考"
        }
    }

    static func spec(_ channel: String) -> String {
        switch channel {
        case "listening": return "4 个 Part · 40 题 · 约 30 分钟"
        case "reading": return "3 篇文章 · 40 题 · 60 分钟"
        default: return "Task 1 + Task 2 · 60 分钟"
        }
    }

    static func symbol(_ channel: String) -> String {
        Channel(rawValue: channel)?.symbol ?? "doc"
    }
}

struct MockView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @State private var units: [String: [UnitSummary]] = [:]
    @State private var plans: [String: [UnitSummary]] = [:]
    @State private var history: [MockRecord] = []
    @State private var drafts: [String: Int] = [:]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.sectionGap) {
                header
                HStack(alignment: .top, spacing: Metrics.gap) {
                    ForEach(MockPlanner.channels, id: \.self) { mockCard($0) }
                }
                HStack(alignment: .top, spacing: Metrics.gap) {
                    bandChart
                    historyList
                }
            }
            .pageContent()
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .pageChrome("模考", tint: .indigo)
        .onChange(of: app.bankRevision, initial: true) { loadUnits() }
        .onChange(of: app.revision, initial: true) { replan() }
    }

    // MARK: 顶部

    private var header: some View {
        PageHeader(title: "模考", subtitle: "按真实考试的题量、时长和机考界面整套做完，听力阅读交卷后换算分数",
                   symbol: "stopwatch", tint: .indigo) {
            HStack(spacing: 10) {
                ForEach(["listening", "reading", "writing"], id: \.self) { c in
                    if let last = history.first(where: { $0.kind == c && $0.band >= 0 }) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(c == "listening" ? "听力" : c == "reading" ? "阅读" : "写作").font(.caption).foregroundStyle(.secondary)
                            Text(Band.text(last.band))
                                .font(.system(size: 22, weight: .bold, design: .rounded))
                                .foregroundStyle(Color.channel(c))
                        }
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .glassEffect(.regular, in: .capsule)
                        .help("最近一次模考分数")
                    }
                }
            }
        }
    }

    // MARK: 三张模考卡片

    private func mockCard(_ c: String) -> some View {
        let tint = Color.channel(c)
        let plan = plans[c] ?? []
        let missing = c == "writing" ? 0 : plan.filter { !$0.hasAnswers }.count
        let slots = MockPlanner.slots(c)
        return GlassCard(tint: tint) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Image(systemName: MockPlanner.symbol(c))
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(tint.gradient, in: .circle)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(MockPlanner.title(c)).font(.title3.weight(.bold))
                        Text(MockPlanner.spec(c)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(plan.enumerated()), id: \.element.id) { i, u in
                        HStack(spacing: 8) {
                            Text(i < slots.count ? slots[i] : "")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(tint)
                                .frame(width: 48, alignment: .leading)
                            Text(u.title).font(.callout).lineLimit(1)
                            Spacer(minLength: 4)
                            if c != "writing" {
                                Image(systemName: u.hasAnswers ? "key.fill" : "key")
                                    .font(.caption2)
                                    .foregroundStyle(u.hasAnswers ? Color.correct : Color.secondary.opacity(0.6))
                                    .help(u.hasAnswers ? "已有答案，交卷即出分" : "还没有答案，交卷后自动核对")
                            }
                        }
                        .transition(.opacity.combined(with: .move(edge: .leading)))
                    }
                    if plan.count < slots.count {
                        Text("题库里这一类题还不够组一整套").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(minHeight: 132, alignment: .top)
                .animation(.smooth, value: plan.map(\.id))
                Text(missing > 0 ? "有 \(missing) 篇还没有答案，交卷后会自动核对（每篇需要几秒）" : (c == "writing" ? "关闭拼写检查和自动更正，和考场一样" : "这一套都有答案，交卷就能出分"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button {
                        withAnimation(.smooth) { reshuffle(c) }
                    } label: { Label("换一套", systemImage: "shuffle") }
                        .buttonStyle(.glass)
                    Spacer()
                    Button {
                        start(c)
                    } label: { Label("开始", systemImage: "play.fill").padding(.horizontal, 6) }
                        .buttonStyle(.glassProminent)
                        .tint(tint)
                        .disabled(plan.count < slots.count)
                }
                .controlSize(.large)
            }
        }
    }

    // MARK: 分数走势和记录

    private var scored: [MockRecord] { history.filter { $0.band >= 0 } }

    private func kindTitle(_ k: String) -> String { k == "listening" ? "听力" : k == "reading" ? "阅读" : "写作" }

    private var bandChart: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("分数走势").font(.headline)
                if scored.isEmpty {
                    Text("做完第一套模考后，这里显示分数变化。写作模考交给 Claude 批改后也会计入。")
                        .font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 200)
                } else {
                    Chart(scored.reversed()) { m in
                        LineMark(x: .value("时间", m.finishedAt), y: .value("Band", m.band))
                            .foregroundStyle(by: .value("科目", kindTitle(m.kind)))
                            .interpolationMethod(.monotone)
                        PointMark(x: .value("时间", m.finishedAt), y: .value("Band", m.band))
                            .foregroundStyle(by: .value("科目", kindTitle(m.kind)))
                    }
                    .chartForegroundStyleScale(["听力": Color.channel("listening"), "阅读": Color.channel("reading"),
                                                "写作": Color.channel("writing")])
                    .chartYScale(domain: 3...9)
                    .chartYAxis { AxisMarks(values: [3, 4, 5, 6, 7, 8, 9]) }
                    .frame(height: 200)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var historyList: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("模考记录").font(.headline)
                if history.isEmpty {
                    Text("还没有模考记录。").font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 200)
                } else {
                    ScrollView {
                        VStack(spacing: 6) {
                            ForEach(history) { m in historyRow(m) }
                        }
                    }
                    .frame(maxHeight: 240)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func historyRow(_ m: MockRecord) -> some View {
        let tint = Color.channel(m.kind)
        return HStack(spacing: 10) {
            Image(systemName: MockPlanner.symbol(m.kind)).foregroundStyle(tint).frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(MockPlanner.title(m.kind)).font(.callout.weight(.medium))
                Text(m.finishedAt.formatted(.dateTime.month().day().hour().minute()))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if m.kind == "writing" {
                Text(m.unitIds.map { "\(drafts[$0] ?? 0) 词" }.joined(separator: " · "))
                    .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                Text(m.band >= 0 ? Band.text(m.band) : "–")
                    .font(.system(.title3, design: .rounded).weight(.bold))
                    .foregroundStyle(m.band >= 0 ? tint : .secondary)
                    .frame(width: 44, alignment: .trailing)
                    .help(m.band >= 0 ? "Claude 批改的估分" : "交卷后在批改页请 Claude 批改，这里会显示估分")
            } else {
                Text("\(m.correct)/\(m.total)").font(.callout).monospacedDigit().foregroundStyle(.secondary)
                Text(Band.text(m.band))
                    .font(.system(.title3, design: .rounded).weight(.bold))
                    .foregroundStyle(tint)
                    .frame(width: 44, alignment: .trailing)
            }
            Text("\(Int(m.finishedAt.timeIntervalSince(m.startedAt) / 60)) 分")
                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                .frame(width: 44, alignment: .trailing)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(tint.opacity(0.06), in: .rect(cornerRadius: 10))
    }

    // MARK: 动作

    private func loadUnits() {
        for c in MockPlanner.channels { units[c] = app.bank.units(channel: c) }
        // 答案陆续同步下来后，更新已选题目的“有无答案”标记，但不换题
        for (c, plan) in plans {
            let byId = Dictionary((units[c] ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            plans[c] = plan.map { byId[$0.id] ?? $0 }
        }
        if plans.isEmpty { replan() }
    }

    private func replan() {
        if units.isEmpty { for c in MockPlanner.channels { units[c] = app.bank.units(channel: c) } }
        let attempted = app.study.attemptedUnits()
        let written = app.study.writingDone()
        for c in MockPlanner.channels {
            plans[c] = MockPlanner.pick(c, units: units[c] ?? [], done: c == "writing" ? written : attempted)
        }
        history = app.study.mocks()
        var d: [String: Int] = [:]
        for m in history where m.kind == "writing" {
            for id in m.unitIds { d[id] = app.study.draft(id).map { $0.text.split(whereSeparator: \.isWhitespace).count } ?? 0 }
        }
        drafts = d
    }

    private func reshuffle(_ c: String) {
        let done = c == "writing" ? app.study.writingDone() : app.study.attemptedUnits()
        let current = Set((plans[c] ?? []).map(\.id))
        plans[c] = MockPlanner.pick(c, units: units[c] ?? [], done: done, exclude: current)
    }

    private func start(_ c: String) {
        let ids = (plans[c] ?? []).map(\.id)
        guard !ids.isEmpty else { return }
        openWindow(id: c == "writing" ? "writing" : "exam", value: TestSpec.mock(c, ids))
    }
}
