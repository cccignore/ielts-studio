import SwiftUI

struct WordUseHome: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var source = WordSentenceSource(rawValue: UserDefaults.standard.string(forKey: "wordSentenceSource") ?? "") ?? .claude
    @State private var ai = WordPracticeAI()
    @State private var active: WordUseRound?
    @State private var plan: WordUsePlan?
    @State private var issue: String?
    @State private var history: WordUseRound?

    var body: some View {
        Group {
            if let active {
                WordUseSession(initial: active, source: $source, more: load).id(active.id)
            } else {
                VStack(alignment: .leading, spacing: 18) {
                    HStack {
                        Label("语境实练", systemImage: "text.book.closed").font(.title2.bold())
                        Pill(text: "约 6 分钟", color: .orange)
                        Spacer()
                        Button("返回") { dismiss() }.keyboardShortcut(.cancelAction)
                    }
                    if let plan {
                        intro(plan)
                        if let problem = issue ?? ai.issue {
                            Text(problem).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                        }
                        if !plan.recent.isEmpty { recent(plan.recent) }
                    } else if let issue {
                        Text(issue)
                        Button("重新加载") { load() }
                    } else { ProgressView() }
                    Spacer(minLength: 0)
                }.padding(28)
            }
        }
        .frame(width: 790, height: 575)
        .background(AmbientBackground(tint: .orange))
        .onAppear { if plan == nil { load() } }
        .onDisappear { ai.cancel() }
        .sheet(item: $history) { record in
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(record.scene.title).font(.title2.bold())
                    Spacer()
                    Button("完成") { history = nil }.keyboardShortcut(.cancelAction)
                }
                ScrollView { WordUseRecap(round: record) }
            }.padding(24).frame(width: 700, height: 520)
        }
    }

    private func intro(_ plan: WordUsePlan) -> some View {
        GlassCard(tint: .orange, padding: 20) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(plan.title).font(.title.bold())
                    if let current = plan.current { Pill(text: "已保存 · \(current.stage)", color: .orange) }
                    Spacer()
                    if plan.current != nil || plan.local != nil {
                        Button(plan.current == nil ? "开始实练" : "继续实练") {
                            if let current = plan.current { active = current }
                            else if let local = plan.local { begin(local, plan) }
                        }.buttonStyle(.glassProminent).controlSize(.large).tint(.orange).disabled(ai.running)
                    }
                }
                Text("从一篇短文里找回 3 个词，听写 2 个新句子，再选 1 个词写自己的句子。")
                    .font(.body)
                Divider()
                HStack(spacing: 12) {
                    WordUseProvider(source: $source).disabled(ai.running)
                        .onChange(of: source) { _, _ in ai.issue = nil }
                    Spacer()
                    if ai.running {
                        ProgressView().controlSize(.small)
                        Text("正在生成新短文…").font(.callout)
                        Button("取消生成") { ai.cancel() }.buttonStyle(.glass)
                    } else if let provider = source.provider, plan.current == nil {
                        Button("按弱项生成新题") {
                            issue = nil
                            ai.generate(plan.targets, provider: provider) { begin($0, plan) }
                        }.buttonStyle(.glass)
                    }
                }
                Text(source == .local ? "本轮全程离线。造句可核对目标词和基本格式。" :
                     "内置练习不调用 AI。生成新题会发送 3 个优先复习的内置词条和释义、搭配。造句可单独选择批改。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func recent(_ rounds: [WordUseRound]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("最近实练").font(.headline)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(rounds) { record in
                        Button { history = record } label: {
                            HStack {
                                Text(record.scene.title).font(.body.weight(.medium))
                                Text(record.summary).font(.callout).foregroundStyle(.secondary)
                                Spacer()
                                if let date = record.finished {
                                    Text(date.formatted(.dateTime.month().day().hour().minute())).font(.caption).foregroundStyle(.secondary)
                                }
                                Image(systemName: "chevron.right").font(.caption)
                            }.padding(.vertical, 6).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        Divider()
                    }
                }
            }
        }
    }

    private func load() {
        active = nil
        issue = nil
        ai.issue = nil
        do { plan = try app.study.wordUsePlan(app.study.roundDashboard()) }
        catch { plan = nil; issue = error.localizedDescription }
    }

    private func begin(_ scene: WordScene, _ plan: WordUsePlan) {
        do { active = try app.study.openWordUse(scene, preferred: plan.targets.map(\.word)) }
        catch { issue = error.localizedDescription }
    }
}

struct WordUseProvider: View {
    @Binding var source: WordSentenceSource
    var body: some View {
        Picker("本次服务", selection: $source) {
            ForEach(WordSentenceSource.allCases) { value in Text(value.label).tag(value) }
        }.pickerStyle(.menu).fixedSize()
    }
}

struct WordUseRecap: View {
    let round: WordUseRound
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text(round.summary).font(.headline)
            if !round.missed.isEmpty {
                Text("再练这些词   " + round.missed.joined(separator: " · ")).foregroundStyle(.orange)
            }
            Divider()
            Text("我的造句 · \(round.target)").font(.headline)
            if let first = round.previousDraft, first != round.writing {
                Text("初稿  \(first)").foregroundStyle(.secondary)
            }
            Text(round.writing).font(.system(size: 18, design: .serif))
            if let reply = round.feedback {
                WritingAdvice(reply: reply, provider: round.provider)
            } else {
                Text("已在本地核对目标词和基本格式，未评估语法与搭配。").font(.callout).foregroundStyle(.secondary)
            }
            Divider()
            Text("短文串词").font(.headline)
            ForEach(0..<3, id: \.self) { i in
                let line = round.scene.reading[i]
                Text(line.sentence).font(.system(size: 17, design: .serif))
                Text(line.translation).foregroundStyle(.secondary)
                if !round.gapMatches[i] {
                    Text("你的答案  \(round.gaps[i].isEmpty ? "留空" : round.gaps[i])  →  \(line.answer)").foregroundStyle(Color.wrong)
                }
            }
            Divider()
            Text("整句听写").font(.headline)
            ForEach(0..<2, id: \.self) { i in
                ListeningAdvice(line: round.scene.listening[i], attempt: round.dictations[i])
            }
        }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled).padding(.trailing, 10)
    }
}

struct WritingAdvice: View {
    let reply: SentenceFeedback
    let provider: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Pill(text: reply.natural ? "表达自然" : "建议修改", color: reply.natural ? .correct : .orange)
                Text(provider ?? "AI 批改").font(.caption).foregroundStyle(.secondary)
            }
            Text(reply.revision).font(.system(size: 18, design: .serif))
            Text(reply.feedback)
            Text("可用搭配   \(reply.collocation)").font(.callout).foregroundStyle(.secondary)
        }.textSelection(.enabled)
    }
}

struct ListeningAdvice: View {
    let line: WordExample
    let attempt: String
    var body: some View {
        let match = SentenceMatch(line, input: attempt)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("整句匹配 \(match.percent)%").font(.headline.monospacedDigit())
                Pill(text: "\(line.answer)  ·  " + (match.targetCorrect ? "听写正确" : "再练一次"),
                     color: match.targetCorrect ? .correct : .orange)
            }
            Text(WordDiff.attributed(match.reference, wrong: .wrong, strike: false))
                .font(.system(size: 19, design: .serif))
            Text(line.translation).foregroundStyle(.secondary)
            if !match.typed.isEmpty && match.percent < 100 {
                Text(WordDiff.attributed(match.typed, wrong: .orange, strike: true)).font(.system(size: 16))
            }
        }.textSelection(.enabled)
    }
}
