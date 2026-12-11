import SwiftUI
import Combine

struct WritingLibraryView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @State private var units: [UnitSummary] = []
    @State private var task = 1
    @State private var query = ""
    @State private var done: Set<String> = []
    @State private var scores: [String: Double] = [:]

    private let tint = Color.channel("writing")

    private var visible: [UnitSummary] {
        units.filter { ($0.taskType?.hasPrefix("task1") ?? false) == (task == 1) }
            .filter { query.isEmpty || $0.title.lowercased().contains(query.lowercased()) || ($0.titleZh ?? "").contains(query) || ($0.cardBody ?? "").lowercased().contains(query.lowercased()) }
    }

    var body: some View {
        let t1 = units.filter { $0.taskType?.hasPrefix("task1") ?? false }.count
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PageHeader(title: "写作", subtitle: "小作文 \(t1) 题 · 大作文 \(units.count - t1) 题 · 已完成 \(done.count) 篇",
                           symbol: "pencil.and.scribble", tint: tint) {
                    Button {
                        if let u = visible.filter({ !done.contains($0.id) }).randomElement() ?? visible.randomElement() {
                            openWindow(id: "writing", value: u.id)
                        }
                    } label: { Label("随机一题", systemImage: "shuffle") }
                        .buttonStyle(.glass)
                        .controlSize(.large)
                }
                ChipPicker(options: [.init(value: 1, title: "小作文 Task 1", count: t1),
                                     .init(value: 2, title: "大作文 Task 2", count: units.count - t1)],
                           selection: $task, tint: tint)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 260, maximum: 360), spacing: Metrics.gap)], spacing: Metrics.gap) {
                    ForEach(visible) { u in
                        WritingCard(unit: u, done: done.contains(u.id), score: scores[u.id], tint: tint) { openWindow(id: "writing", value: u.id) }
                    }
                }
            }
            .pageContent()
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .pageChrome("写作", tint: tint)
        .searchable(text: $query, placement: .toolbar, prompt: "搜索题目")
        .onChange(of: "\(app.bankRevision)-\(app.revision)", initial: true) {
            units = app.bank.units(channel: "writing")
            done = app.study.writingDone()
            scores = app.study.writingScores()
        }
    }
}

struct WritingCard: View {
    let unit: UnitSummary
    let done: Bool
    var score: Double? = nil
    let tint: Color
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                if let url = unit.thumbnail {
                    AsyncImage(url: url) { img in img.resizable().scaledToFill() } placeholder: { Rectangle().fill(.quaternary) }
                        .frame(height: 120)
                        .frame(maxWidth: .infinity)
                        .clipShape(.rect(cornerRadius: 14))
                } else if let body = unit.cardBody {
                    Text(body).font(.callout).foregroundStyle(.secondary).lineLimit(5)
                        .frame(maxWidth: .infinity, minHeight: 120, maxHeight: 120, alignment: .topLeading)
                }
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(unit.title).font(.headline).lineLimit(1)
                        if let zh = unit.titleZh { Text(zh).font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    if let score {
                        Text(Band.text(score))
                            .font(.system(.callout, design: .rounded).weight(.bold))
                            .foregroundStyle(tint)
                            .padding(.horizontal, 8).padding(.vertical, 2)
                            .background(tint.opacity(0.14), in: .capsule)
                            .help("最近一次 Claude 批改的估分")
                    } else if done {
                        Image(systemName: "checkmark.seal.fill").foregroundStyle(Color.correct)
                    }
                }
            }
            .padding(14)
            .contentShape(.rect(cornerRadius: 20))
        }
        .buttonStyle(.plain)
        .glassEffect(hover ? .regular.tint(tint.opacity(0.12)).interactive() : .regular.interactive(), in: .rect(cornerRadius: 20))
        .scaleEffect(hover ? 1.015 : 1)
        .animation(.spring(duration: 0.25), value: hover)
        .onHover { hover = $0 }
        .disabled(!unit.hasContent)
        .opacity(unit.hasContent ? 1 : 0.5)
    }
}
