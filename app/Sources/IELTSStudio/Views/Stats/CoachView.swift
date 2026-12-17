import SwiftUI

struct CoachView: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(AppModel.self) private var app
    @AppStorage("diagnosisProvider") private var provider = TutorProvider.claude
    @AppStorage("coachDays") private var days = 30
    @State private var snapshot = CoachSnapshot()
    @State private var report: CoachReport?
    @State private var issue: String?
    @State private var runner = TutorProcess()
    @State private var running = false
    @State private var partial = ""
    @State private var queue: [ReviewCard] = []
    @State private var reviewing = false
    @State private var preview = false
    @State private var missing = false
    @State private var lessonError: SpellError?
    @AppStorage("vocabTab") private var vocabTab = "words"

    private var period: String { days == 0 ? "全部记录" : "近 \(days) 天" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.sectionGap) {
                PageHeader(title: "弱项提升", subtitle: "找出反复失分的题型，安排今天的专项训练", symbol: "scope", tint: .indigo) {
                    Picker("范围", selection: $days) {
                        Text("近 7 天").tag(7)
                        Text("近 30 天").tag(30)
                        Text("全部").tag(0)
                    }.labelsHidden().pickerStyle(.segmented).fixedSize().disabled(running)
                }
                coach
                if snapshot.isEmpty {
                    GlassCard {
                        VStack(spacing: 14) {
                            Image(systemName: "chart.bar.doc.horizontal").font(.largeTitle).foregroundStyle(.indigo)
                            Text(days == 0 ? "还没有可分析的记录" : "\(period)没有可分析的记录").font(.title3.bold())
                            Text("交卷并核对答案，或完成一次写作、口语批改。复盘时标注错因，诊断会更具体。")
                                .foregroundStyle(.secondary)
                            HStack {
                                if days != 0 { Button("查看全部记录") { days = 0 } }
                                Button("去练听力") { app.selection = .listening }
                                Button("去练阅读") { app.selection = .reading }
                            }.buttonStyle(.glass)
                        }.frame(maxWidth: .infinity).padding(.vertical, 32)
                    }
                } else {
                    if !snapshot.skills.isEmpty { skills }
                    if snapshot.spellLine != nil { spelling }
                    if !snapshot.scores.isEmpty {
                        GlassCard {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("写作与口语 · AI 估分").font(.headline)
                                ForEach(snapshot.scores, id: \.self) { line in
                                    HStack {
                                        Text(line).monospacedDigit()
                                        Spacer()
                                        Button("去练习") { app.selection = line.hasPrefix("口语") ? .speaking : .writing }
                                    }
                                }
                            }
                        }
                    }
                }
            }.pageContent()
        }
        .pageChrome("弱项提升", tint: .indigo)
        .onChange(of: "\(app.revision)-\(days)-\(provider.id)", initial: true) { reload() }
        .onDisappear { runner.stop() }
        .sheet(isPresented: $reviewing, onDismiss: { app.refresh() }) {
            ReviewSessionView(queue: queue) { reviewing = false }.environment(app)
                .frame(minWidth: 920, minHeight: 630)
        }
        .sheet(item: $lessonError, onDismiss: { app.refresh() }) { error in
            SpellLessonView(error: error) { lessonError = nil }
                .environment(app).padding(20).frame(width: 860, height: 600)
        }
        .alert("本机没有对应的题目或答案", isPresented: $missing) {
            Button("知道了", role: .cancel) {}
        }
    }

    private var coach: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Label("AI 诊断", systemImage: "sparkles").font(.headline).foregroundStyle(.indigo)
                    Spacer()
                    TutorPicker(selection: $provider).disabled(running)
                    if running {
                        ProgressView().controlSize(.small)
                        Button("停止") { runner.stop() }
                    } else {
                        Button(report == nil ? "生成训练计划" : "重新诊断") { diagnose() }
                            .buttonStyle(.glassProminent).tint(.indigo).disabled(snapshot.isEmpty)
                    }
                }
                Text("点击生成时，仅发送题型统计、错因标签计数、复习结果和评分均值。本次诊断不附带题目、答案、作文或录音。")
                    .font(.callout).foregroundStyle(.secondary)
                if !snapshot.isEmpty {
                    DisclosureGroup("查看将发送的统计", isExpanded: $preview) {
                        Text(snapshot.summary).font(.callout).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
                    }.font(.callout)
                }
                if let issue { Text(issue).foregroundStyle(.orange).textSelection(.enabled) }
                if running {
                    if partial.isEmpty { Text("正在分析 \(period)的学习记录…").foregroundStyle(.secondary) }
                    else { MarkdownBlocks(text: partial) }
                } else if let report, !snapshot.isEmpty {
                    Divider()
                    Text("\(provider.title) · \(report.date.formatted())" + (report.summary == snapshot.summary ? "" : " · 记录已变化，可重新诊断"))
                        .font(.caption).foregroundStyle(.secondary)
                    MarkdownBlocks(text: report.text).textSelection(.enabled)
                }
            }
        }
    }

    private var skills: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("听读专项 · \(snapshot.count) 道首答").font(.headline)
            Text("按第一次有答案的交卷时间统计，排除存疑题。优先展示样本至少 5 题的题型。每次可练 5 道以内的错题，或从未做过的篇目中选取同题型复测。")
                .font(.callout).foregroundStyle(.secondary)
            GlassCard {
                VStack(spacing: 12) {
                    ForEach(snapshot.skills) { skill in
                        if skill.id != snapshot.skills.first?.id { Divider() }
                        HStack(spacing: 16) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(skill.title).font(.headline)
                                if let recent = skill.latestRetest {
                                    Text(recent).font(.caption).foregroundStyle(.indigo)
                                }
                                Text(skill.causeText.isEmpty ? "暂无错因标注" : skill.causeText)
                                    .font(.callout).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            VStack(alignment: .leading, spacing: 5) {
                                Text("首答 \(skill.total-skill.missed)/\(skill.total) · \(skill.accuracy.formatted(.percent.precision(.fractionLength(0))))" + (skill.total < 5 ? " · 样本少" : ""))
                                    .font(.callout).monospacedDigit()
                                ProgressView(value: skill.accuracy).tint(.channel(skill.channel))
                            }.frame(width: 180)
                            Text(skill.reviewCount == 0 ? "暂无复习" : "复习错 \(skill.reviewMisses)/\(skill.reviewCount)")
                                .font(.callout).foregroundStyle(.secondary).frame(width: 110)
                            VStack(spacing: 6) {
                                Button("新题复测") {
                                    openWindow(id: "retest", value: RetestSpec(skill: skill, days: days))
                                }.buttonStyle(.glassProminent).tint(.indigo)
                                Button(skill.cards.isEmpty ? "无待练错题" : "练 \(min(5,skill.cards.count)) 道错题") {
                                    practice(skill)
                                }.buttonStyle(.glass).disabled(skill.cards.isEmpty)
                            }.frame(width: 110)
                        }
                    }
                }
            }
        }
    }

    private var spelling: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("拼写 · 错误类型").font(.headline)
            Text("做题时拼错的答案和拼写练习的第一次作答，按错误类型自动归类。同类错误出现 3 次后，拼写页会推荐规律专项。")
                .font(.callout).foregroundStyle(.secondary)
            GlassCard {
                VStack(spacing: 12) {
                    let top = snapshot.spelling.first?.count ?? 1
                    ForEach(snapshot.spelling.prefix(6)) { e in
                        HStack(spacing: 16) {
                            Label(e.error.title, systemImage: e.error.symbol)
                                .frame(width: 150, alignment: .leading)
                            ProgressView(value: Double(e.count), total: Double(max(top, 1))).tint(.mint)
                            Text("\(e.count) 次").monospacedDigit().foregroundStyle(.secondary).frame(width: 60, alignment: .trailing)
                            Button("规律专项") { lessonError = e.error }
                                .buttonStyle(.glass).disabled(e.error.lesson == nil).frame(width: 110)
                        }
                    }
                    if snapshot.spelling.isEmpty {
                        Text("\(period)没有拼错记录").foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Divider()
                    HStack {
                        let first = snapshot.spellFirst
                        Text(first.total > 0 ? "拼写练习第一次拼对 \(first.correct)/\(first.total)" : "\(period)还没有做拼写练习")
                            .monospacedDigit().foregroundStyle(.secondary)
                        Spacer()
                        Button("去拼写练习") {
                            vocabTab = "spelling"
                            app.selection = .vocab
                        }
                        .buttonStyle(.glassProminent).tint(.mint)
                    }
                }
            }
        }
    }

    private func practice(_ skill: CoachSnapshot.Skill) {
        let sorted = skill.cards.sorted { $0.lapses == $1.lapses ? $0.due < $1.due : $0.lapses > $1.lapses }
        queue = Array(sorted.lazy.filter { card in
            app.bank.loadExam(card.unitId)?.questionNumbers.contains(card.qNumber) == true &&
            !(app.bank.answerKeys(card.unitId)[card.qNumber] ?? "").isEmpty
        }.prefix(5))
        if queue.isEmpty { missing = true } else { reviewing = true }
    }

    private func reload() {
        issue = nil
        do { snapshot = try .read(store: app.study, days: days) }
        catch { snapshot = .init(); issue = error.localizedDescription }
        report = CoachReport.load(app.study, provider: provider, days: days)
    }

    private func diagnose() {
        let service = provider, window = days, summary = snapshot.summary
        guard !running, !summary.isEmpty else { return }
        issue = nil
        partial = ""
        running = true
        runner.ask(service, system: CoachSnapshot.system, prompt: period + "\n" + summary, onText: { partial = $0 }) { out in
            running = false
            guard !out.stopped, service == provider, window == days else { return }
            if out.failed { issue = service.failure(out.failureText); return }
            let value = CoachReport(summary: summary, text: out.text, date: Date())
            report = value
            do { try value.save(in: app.study, provider: service, days: window) }
            catch { issue = "报告未能保存，请复制留存。" }
        }
    }
}
