import Charts
import SwiftUI

struct StatsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @State private var types: [TypeStat] = []
    @State private var days: [DayStat] = []
    @State private var recent: [AttemptRecord] = []
    @State private var totals = (attempts: 0, questions: 0, correct: 0, minutes: 0)
    @State private var streak = 0
    @State private var causes: [CauseStat] = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.sectionGap) {
                PageHeader(title: "统计", subtitle: "做题量、正确率、题型弱项和失分原因", symbol: "chart.bar.xaxis", tint: .teal) {
                    Button { app.selection = .coach } label: { Label("弱项提升", systemImage: "scope") }
                        .buttonStyle(.glass)
                }
                kpis
                HStack(alignment: .top, spacing: 16) {
                    activityChart
                    accuracyTrend
                }
                HStack(alignment: .top, spacing: 16) {
                    typeChart
                    causeChart.frame(maxWidth: 420)
                }
                recentList
            }
            .pageContent()
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .pageChrome("统计", tint: .teal)
        .onChange(of: app.revision, initial: true) {
            types = app.study.typeStats()
            days = app.study.dayStats(days: 30)
            recent = app.study.recentAttempts(limit: 15)
            totals = app.study.totals()
            streak = app.study.streak()
            causes = app.study.causeStats()
        }
    }

    private var kpis: some View {
        GlassEffectContainer(spacing: 4) { HStack(spacing: 14) {
            kpi("做过的题", "\(totals.questions)", "square.stack.3d.up", .indigo)
            kpi("总正确率", totals.questions == 0 ? "–" : "\(Int(Double(totals.correct) / Double(totals.questions) * 100))%", "target", .green)
            kpi("学习时长", "\(totals.minutes) 分钟", "clock", .orange)
            kpi("连续天数", "\(streak) 天", "flame", .pink)
        } }
    }

    private func kpi(_ title: String, _ value: String, _ symbol: String, _ color: Color) -> some View {
        StatTile(title: title, value: value, symbol: symbol, color: color)
    }

    private var activityChart: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("最近 30 天做题量").font(.headline)
                Chart(days) { d in
                    BarMark(x: .value("日期", d.day, unit: .day), y: .value("答对", d.correct))
                        .foregroundStyle(Color.correct.gradient)
                    BarMark(x: .value("日期", d.day, unit: .day), y: .value("答错", d.questions - d.correct))
                        .foregroundStyle(Color.wrong.opacity(0.7).gradient)
                }
                .chartXAxis { AxisMarks(values: .stride(by: .day, count: 5)) { _ in AxisValueLabel(format: .dateTime.month().day()) } }
                .frame(height: 200)
            }
        }
    }

    private var accuracyTrend: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("正确率趋势").font(.headline)
                let pts = days.filter { $0.questions > 0 }
                if pts.isEmpty {
                    Text("做几套题后这里会显示趋势").foregroundStyle(.secondary).frame(height: 200)
                } else {
                    Chart(pts) { d in
                        LineMark(x: .value("日期", d.day, unit: .day), y: .value("正确率", Double(d.correct) / Double(d.questions)))
                            .interpolationMethod(.catmullRom)
                            .foregroundStyle(Color.indigo.gradient)
                        PointMark(x: .value("日期", d.day, unit: .day), y: .value("正确率", Double(d.correct) / Double(d.questions)))
                            .foregroundStyle(Color.indigo)
                    }
                    .chartYScale(domain: 0...1)
                    .chartYAxis { AxisMarks(format: FloatingPointFormatStyle<Double>.Percent()) }
                    .frame(height: 200)
                }
            }
        }
    }

    private var typeChart: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("各题型正确率").font(.headline)
                    Text("从低到高，最上面的是最需要加练的").font(.caption).foregroundStyle(.secondary)
                }
                if types.isEmpty {
                    Text("还没有做题记录").foregroundStyle(.secondary).frame(height: 120)
                } else {
                    let sorted = types.sorted { $0.accuracy < $1.accuracy }
                    Chart(sorted) { t in
                        BarMark(x: .value("正确率", t.accuracy), y: .value("题型", "\(t.channel == "listening" ? "听" : "读") · \(t.typeName)"))
                            .foregroundStyle(Color.channel(t.channel).gradient)
                            .annotation(position: .trailing) {
                                Text("\(Int(t.accuracy * 100))% · \(t.total) 题").font(.caption).foregroundStyle(.secondary)
                            }
                    }
                    .chartXScale(domain: 0...1.15)
                    .chartXAxis { AxisMarks(values: [0, 0.25, 0.5, 0.75, 1]) { v in AxisGridLine(); AxisValueLabel(format: FloatingPointFormatStyle<Double>.Percent()) } }
                    .frame(height: CGFloat(max(120, sorted.count * 34)))
                }
            }
        }
    }

    /// 失分原因：来自复盘时给错题打的标签
    private var causeChart: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("失分原因").font(.headline)
                    Text("复盘时给错题标注").font(.caption).foregroundStyle(.secondary)
                }
                if causes.isEmpty {
                    Text("在复盘页点错题旁的「错因」标注后，这里会按原因汇总，帮你看清是定位、同义替换还是拼写在丢分。")
                        .font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
                } else {
                    let order = WrongCause.allCases.map(\.rawValue).filter { c in causes.contains { $0.cause == c } }
                    Chart(causes) { c in
                        BarMark(x: .value("题数", c.count), y: .value("原因", c.cause))
                            .foregroundStyle(by: .value("科目", c.channel == "listening" ? "听力" : "阅读"))
                    }
                    .chartForegroundStyleScale(["听力": Color.channel("listening"), "阅读": Color.channel("reading")])
                    .chartYScale(domain: order)
                    .chartLegend(position: .bottom)
                    .frame(height: CGFloat(max(140, order.count * 36 + 40)))
                }
            }
        }
    }

    private var recentList: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("最近做过").font(.headline)
                if recent.isEmpty { Text("还没有记录").foregroundStyle(.secondary) }
                ForEach(recent) { a in
                    Button { openWindow(id: "exam", value: a.unitId) } label: {
                        HStack {
                            Image(systemName: a.channel == "listening" ? "headphones" : "book.pages").foregroundStyle(Color.channel(a.channel))
                            Text(a.title).lineLimit(1)
                            Spacer()
                            Text(a.startedAt, format: .dateTime.month().day().hour().minute()).font(.caption).foregroundStyle(.secondary)
                            Text("\(a.correct)/\(a.total)").monospacedDigit().fontWeight(.semibold)
                                .foregroundStyle(a.accuracy >= 0.7 ? Color.correct : Color.wrong)
                                .frame(width: 50, alignment: .trailing)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}
