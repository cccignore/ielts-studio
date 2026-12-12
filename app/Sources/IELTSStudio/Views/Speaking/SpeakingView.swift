import SwiftUI

extension Color {
    static let speaking = Color(red: 0.86, green: 0.34, blue: 0.55)
}

/// 口语页：选练习方式、当季题单、历史记录
struct SpeakingView: View {
    @Environment(AppModel.self) private var app
    @AppStorage("speakingTopics") private var topics = ""
    @State private var hasKey: Bool?
    @State private var active: SpeakingLaunch?
    @State private var records: [SpeakingRecord] = []
    @State private var opened: SpeakingRecord?
    @State private var showTopics = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.sectionGap) {
                PageHeader(title: "口语", subtitle: subtitle, symbol: "mic", tint: .speaking)

                if hasKey == false { keyCard }

                VStack(alignment: .leading, spacing: 12) {
                    SectionHeader(title: "和 AI 考官对话", subtitle: "实时语音，说完后按四项评分标准批改，包括发音")
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 14)], spacing: 14) {
                        ForEach(SpeakingMode.allCases) { mode in modeCard(mode) }
                    }
                }

                topicsCard

                if !records.isEmpty { history }
            }
            .pageContent()
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .pageChrome("口语", tint: .speaking)
        .onAppear {
            reload()
            checkKey()
            if let m = UserDefaults.standard.string(forKey: "speakingAutoStart"), let mode = SpeakingMode(rawValue: m), active == nil {
                active = SpeakingLaunch(mode: mode)
            }
        }
        .sheet(item: $active, onDismiss: reload) { launch in
            SpeakingSessionSheet(mode: launch.mode, topics: topics).environment(app)
        }
        .sheet(item: $opened, onDismiss: reload) { r in
            SpeakingRecordSheet(record: r).environment(app)
        }
    }

    private var subtitle: String {
        let graded = records.compactMap { $0.report?.overall }
        if let last = graded.first { return "最近一次 \(String(format: "%.1f", last)) 分 · 共练 \(records.count) 次" }
        return "实时语音对话，像真实考试一样练"
    }

    private func reload() { records = app.study.speakingSessions() }

    private func checkKey() {
        DispatchQueue.global(qos: .userInitiated).async {
            let has = Gemini.key() != nil
            DispatchQueue.main.async { hasKey = has }
        }
    }

    private var keyCard: some View {
        GlassCard(tint: .orange) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "key.horizontal").font(.title2).foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 6) {
                    Text("先填一个 Gemini API key").font(.headline)
                    Text("口语对话用 Google 的 Gemini 实时语音模型。订阅了 Google AI Pro 或 Ultra 的话，每月附带的 Google Cloud 额度可以抵扣用量：先在 Google 开发者计划里领取额度，再到 Google AI Studio 生成 key，然后粘贴到设置 › AI 口语。")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                SettingsLink { Text("打开设置") }.buttonStyle(.glassProminent)
            }
        }
    }

    private func modeCard(_ mode: SpeakingMode) -> some View {
        Button {
            active = SpeakingLaunch(mode: mode)
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: mode.symbol)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(mode == .full ? .white : Color.speaking)
                    .frame(width: 40, height: 40)
                    .background(mode == .full ? AnyShapeStyle(Color.speaking.gradient) : AnyShapeStyle(Color.speaking.opacity(0.14)),
                                in: .rect(cornerRadius: 11))
                Text(mode.title).font(.headline)
                Text(mode.subtitle).font(.callout).foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
            .contentShape(.rect(cornerRadius: 20))
        }
        .buttonStyle(.plain)
        .glassEffect(mode == .full ? .regular.tint(Color.speaking.opacity(0.16)).interactive() : .regular.interactive(),
                     in: .rect(cornerRadius: 20))
        .disabled(hasKey == false)
        .opacity(hasKey == false ? 0.55 : 1)
    }

    private var topicsCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("当季题单", systemImage: "list.bullet.rectangle").font(.headline)
                    Text(topics.isEmpty ? "未填写，考官自己出题" : "已填写 \(topics.count) 字，考官从里面选题")
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button(showTopics ? "收起" : (topics.isEmpty ? "粘贴题单" : "编辑")) {
                        withAnimation(.snappy(duration: 0.25)) { showTopics.toggle() }
                    }
                    .buttonStyle(.glass)
                }
                if showTopics {
                    TextEditor(text: $topics)
                        .font(.system(size: 13))
                        .scrollContentBackground(.hidden)
                        .padding(8)
                        .frame(height: 200)
                        .background(.background.opacity(0.5), in: .rect(cornerRadius: 12))
                    Text("把这一季的 Part 1 话题、Part 2 题卡和 Part 3 问题直接粘贴进来，格式不限。题单只发给考官模型，用来选题。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var history: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "练习记录", subtitle: "点开看批改和对话")
            ListPanel {
                ForEach(Array(records.enumerated()), id: \.element.id) { i, r in
                    if i > 0 { RowDivider() }
                    Button { opened = r } label: { historyRow(r) }.buttonStyle(.plain)
                }
            }
        }
    }

    private func historyRow(_ r: SpeakingRecord) -> some View {
        HStack(spacing: 14) {
            Image(systemName: r.mode.symbol).foregroundStyle(Color.speaking).frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(r.mode.title).font(.callout.weight(.semibold))
                Text("\(r.startedAt.formatted(.dateTime.month().day().hour().minute())) · \(Int(r.duration / 60)) 分 \(Int(r.duration) % 60) 秒")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let rep = r.report {
                HStack(spacing: 10) {
                    ForEach([("流利", rep.fc), ("词汇", rep.lr), ("语法", rep.gra), ("发音", rep.p)], id: \.0) { name, v in
                        VStack(spacing: 0) {
                            Text(String(format: "%.1f", v)).font(.callout.monospacedDigit())
                            Text(name).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    Text(String(format: "%.1f", rep.overall))
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.speaking)
                        .frame(minWidth: 44)
                }
            } else {
                Text(r.error == nil ? "未批改" : "批改失败").font(.callout).foregroundStyle(.secondary)
            }
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 16).padding(.vertical, 11)
        .contentShape(.rect)
    }
}

struct SpeakingLaunch: Identifiable {
    let id = UUID()
    let mode: SpeakingMode
}
