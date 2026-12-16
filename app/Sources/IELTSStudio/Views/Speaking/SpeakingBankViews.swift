import SwiftUI

/// 浏览口语题库：按 Part 筛选、搜索，看每个话题练过几次，点「练」直接开考
struct SpeakingBankSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let bank: SpeakingBankInfo
    var onPractice: (SpeakingLaunch) -> Void

    @State private var topics: [SpeakingTopic] = []
    @State private var stats: [Int64: SpeakingTopicStat] = [:]
    @State private var part = 1
    @State private var query = ""
    @State private var freshOnly = false
    @State private var expanded: Set<Int64> = []

    private var shown: [SpeakingTopic] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return topics.filter { t in
            t.part == part
                && (!freshOnly || (stats[t.id]?.count ?? 0) == 0)
                && (q.isEmpty || t.title.lowercased().contains(q)
                    || t.questions.contains { $0.lowercased().contains(q) }
                    || t.followups.contains { $0.lowercased().contains(q) })
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header.padding(.horizontal, 24).padding(.vertical, 16)
            Divider().opacity(0.4)
            filters.padding(.horizontal, 24).padding(.vertical, 12)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if shown.isEmpty {
                        Text(freshOnly ? "这一部分的话题都练过了" : "没有符合条件的话题")
                            .foregroundStyle(.secondary).padding(24)
                    }
                    ForEach(Array(shown.enumerated()), id: \.element.id) { i, t in
                        if i > 0 { RowDivider() }
                        row(t)
                    }
                }
                .padding(.vertical, 6)
                .glassEffect(.regular, in: .rect(cornerRadius: Metrics.corner))
                .padding(.horizontal, 24).padding(.bottom, 24)
            }
        }
        .frame(width: 860, height: 680)
        .background(AmbientBackground(tint: .speaking))
        .onAppear {
            topics = app.study.speakingTopics(bank: bank.name)
            stats = app.study.speakingTopicStats()
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(systemName: "books.vertical")
                .font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(Color.speaking.gradient, in: .rect(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 1) {
                Text(bank.season.isEmpty ? "口语题库" : "\(bank.season)口语题库").font(.title3.bold())
                Text("\(bank.name) · Part 1 \(bank.part1) 个话题 · Part 2 \(bank.part2) 张题卡")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Button("完成") { dismiss() }.buttonStyle(.glassProminent).keyboardShortcut(.defaultAction)
        }
        .controlSize(.large)
    }

    private var filters: some View {
        HStack(spacing: 12) {
            ChipPicker(options: [
                .init(value: 1, title: "Part 1", count: topics.filter { $0.part == 1 }.count),
                .init(value: 2, title: "Part 2 和 3", count: topics.filter { $0.part == 2 }.count),
            ], selection: $part, tint: .speaking)
            Toggle("只看没练过的", isOn: $freshOnly).toggleStyle(.checkbox)
            Spacer()
            TextField("搜索话题或问题", text: $query)
                .textFieldStyle(.roundedBorder)
                .frame(width: 220)
        }
    }

    private func row(_ t: SpeakingTopic) -> some View {
        let open = expanded.contains(t.id)
        let stat = stats[t.id]
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Button {
                    withAnimation(.snappy(duration: 0.25)) {
                        if open { expanded.remove(t.id) } else { expanded.insert(t.id) }
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                            .rotationEffect(.degrees(open ? 90 : 0)).foregroundStyle(.secondary)
                            .frame(width: 12)
                        Text(t.title).font(.callout.weight(.medium)).lineLimit(open ? nil : 1)
                            .multilineTextAlignment(.leading)
                        if t.isNew { Pill(text: "新题", color: .speaking) }
                        Spacer(minLength: 8)
                        Text(t.part == 1 ? "\(t.questions.count) 问" : "Part 3 \(t.followups.count) 问")
                            .font(.caption).foregroundStyle(.secondary)
                        Group {
                            if let stat, stat.count > 0 {
                                Text("练过 \(stat.count) 次" + (stat.last.map { " · \(String(format: "%.1f", $0))" } ?? ""))
                                    .foregroundStyle(Color.speaking)
                            } else {
                                Text("没练过").foregroundStyle(.tertiary)
                            }
                        }
                        .font(.caption.monospacedDigit())
                        .frame(width: 96, alignment: .trailing)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                practiceButton(t)
            }
            if open { detail(t).padding(.leading, 22) }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    @ViewBuilder
    private func practiceButton(_ t: SpeakingTopic) -> some View {
        if t.part == 1 {
            Button("练这个") { practice(.part1, t) }
                .buttonStyle(.glass).controlSize(.small)
        } else {
            Menu("练这张") {
                Button("Part 2：题卡和追问") { practice(.part2, t) }
                Button("Part 3：深入讨论") { practice(.part3, t) }
                Button("完整模考（用这张题卡）") { practice(.full, t) }
            }
            .menuStyle(.button).buttonStyle(.glass).controlSize(.small).fixedSize()
        }
    }

    private func detail(_ t: SpeakingTopic) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if t.part == 1 {
                ForEach(Array(t.questions.enumerated()), id: \.offset) { i, q in
                    Text("\(i + 1). \(q)").font(.callout).foregroundStyle(.secondary)
                }
            } else {
                Text("You should say:").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(t.questions, id: \.self) { Text("• \($0)").font(.callout).foregroundStyle(.secondary) }
                if !t.ending.isEmpty { Text(t.ending).font(.callout).foregroundStyle(.secondary) }
                if !t.followups.isEmpty {
                    Text("Part 3").font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 4)
                    ForEach(Array(t.followups.enumerated()), id: \.offset) { i, q in
                        Text("\(i + 1). \(q)").font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .textSelection(.enabled)
    }

    private func practice(_ mode: SpeakingMode, _ t: SpeakingTopic) {
        onPractice(SpeakingLaunch.make(mode, study: app.study, pick: t))
        dismiss()
    }
}

/// 粘贴题库文字（比如从网页复制的题目列表）
struct SpeakingPasteSheet: View {
    @Environment(\.dismiss) private var dismiss
    var onImport: (String) -> Void
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("粘贴口语题库").font(.title3.bold())
            Text("把 Part 1 话题、Part 2 题卡和 Part 3 问题整段粘贴进来，格式不限，中文说明和范文会被忽略。")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $text)
                .font(.system(size: 13))
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(.background.opacity(0.5), in: .rect(cornerRadius: 12))
            HStack {
                Text("\(text.count) 字").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }.buttonStyle(.glass).keyboardShortcut(.cancelAction)
                Button("导入") {
                    onImport(text)
                    dismiss()
                }
                .buttonStyle(.glassProminent)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).count < 20)
            }
        }
        .padding(22)
        .frame(width: 640, height: 520)
    }
}
