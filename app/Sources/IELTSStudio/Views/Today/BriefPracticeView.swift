import SwiftUI

struct BriefPracticeView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State var round: BriefRound
    @State private var timing = false
    @State private var active = NSApp.isActive
    @State private var dirty = false
    @State private var failure: String?

    private var item: BriefPrompt { round.current }
    private var measure: Bool {
        active && !round.revealed && (round.subject == .reading || (round.subject == .listening && round.played))
    }
    private var origin: String {
        if let source = item.source, let provider = TutorProvider(rawValue: source) {
            return "AI 原创 · \(provider.title)"
        }
        return "内置原创"
    }
    private var input: Binding<String> {
        Binding(get: { round.answer }, set: { round.answer = $0; dirty = true })
    }
    private var checkTitle: String {
        switch round.subject {
        case .listening, .reading: return "检查答案"
        case .writing: return "对照示例"
        case .speaking: return "我说完了"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("\(round.subject.title)短练", systemImage: round.subject.symbol).font(.title3.bold())
                Pill(text: "\(origin) · 约 \(round.minutes) 分钟", color: .indigo)
                Spacer()
                Text("\(round.index + 1) / \(round.prompts.count)").monospacedDigit()
                Button(round.completed ? "返回" : "稍后继续") { close() }.keyboardShortcut(.cancelAction)
            }.padding(20)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    GlassCard(tint: .indigo, padding: 16) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text(item.title).font(.headline).foregroundStyle(.indigo)
                                if let focus = item.trainingFocus { Pill(text: focus.title, color: .teal) }
                                if let level = item.level { Pill(text: level.title, color: .secondary) }
                            }
                            if let strategy = item.strategy, !round.revealed {
                                Label(strategy, systemImage: "sparkles").font(.callout).foregroundStyle(.secondary)
                            }
                            if round.subject == .listening {
                                Button { play() } label: {
                                    Label(round.played ? "再听一遍" : "播放录音", systemImage: "speaker.wave.2.fill")
                                }.buttonStyle(.glass)
                                Text("系统英音朗读 · 听出关键信息，填写一个单词或数字。")
                                    .font(.callout).foregroundStyle(.secondary)
                            } else {
                                Text(item.passage).font(.system(size: 18, design: .serif)).lineSpacing(4)
                            }
                            Text(item.question).font(.body.weight(.medium))
                            if round.subject == .speaking && round.minutes == 6 {
                                Text("追问  \(item.key)").foregroundStyle(.secondary)
                            }
                        }.fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                    if round.revealed { feedback } else { exercise }
                }.padding(20)
            }
            Divider()
            HStack {
                if let failure {
                    Text(failure).foregroundStyle(.orange)
                } else {
                    Text(round.completed ? "本轮已完成 · 计入学习天数" : "可中途退出 · 短练不计入整篇和估分")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Group {
                    if round.completed {
                        Button("完成") { close() }
                    } else if round.revealed {
                        Button("下一题") {
                            var updated = round
                            updated.advance()
                            save(updated)
                        }
                    } else {
                        Button(checkTitle) { check() }.disabled(!round.canCheck)
                    }
                }.buttonStyle(.glassProminent).tint(.indigo)
            }.padding(20)
        }
        .frame(width: 730, height: 585)
        .background(AmbientBackground(tint: .indigo))
        .task(id: round.answer) {
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { checkpoint() }
        }
        .task(id: timing) {
            while timing && !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard timing, !round.revealed else { return }
                round.spokenSeconds += 1
                dirty = true
                if round.spokenSeconds.isMultiple(of: 5) { checkpoint() }
            }
        }
        .task(id: measure) {
            while measure && !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                if measure { round.tick() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in active = true }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in
            active = false
            pause()
        }
        .onDisappear { pause() }
    }

    @ViewBuilder private var exercise: some View {
        switch round.subject {
        case .listening:
            TextField("输入听到的答案", text: input)
                .textFieldStyle(.roundedBorder).font(.title3).onSubmit { check() }
        case .reading:
            Text("判断陈述与原文是否相符。原文没有足够信息时选 NOT GIVEN。").foregroundStyle(.secondary)
            HStack(spacing: 12) {
                ForEach(BriefPrompt.choices, id: \.self) { choice in
                    Button { input.wrappedValue = choice } label: {
                        Text(choice).fontWeight(.semibold).frame(width: 126, height: 34)
                            .foregroundStyle(round.answer == choice ? Color.white : .primary)
                            .background(round.answer == choice ? Color.indigo : Color.primary.opacity(0.08), in: Capsule())
                    }.buttonStyle(.plain).accessibilityAddTraits(round.answer == choice ? .isSelected : [])
                }
            }
        case .writing:
            HStack {
                Text(round.minutes == 3 ? "用英文写一个观点句，补充理由。" : "用英文写一小段，给出观点、理由和例子。")
                Spacer()
                Text("\(round.wordCount) 词 · 至少 \(round.requiredWords) 词").monospacedDigit().foregroundStyle(.secondary)
            }
            TextEditor(text: input).font(.system(size: 16)).scrollContentBackground(.hidden)
                .padding(10).frame(height: 140).background(.background.opacity(0.55), in: .rect(cornerRadius: 12))
        case .speaking:
            Text(round.minutes == 3 ? "想一个具体例子，开口说 30–60 秒。" : "先准备一分钟，开口讲 1–2 分钟，再回答追问。")
            HStack(spacing: 16) {
                Text("\(round.spokenSeconds) 秒").font(.title.bold()).monospacedDigit()
                Button(timing ? "暂停" : round.spokenSeconds == 0 ? "开始计时" : "继续计时") {
                    timing.toggle()
                    if !timing { checkpoint() }
                }.buttonStyle(.glass)
                Text("至少 \(round.requiredSeconds) 秒 · 仅计时，不录音").foregroundStyle(.secondary)
            }
        }
    }

    private var feedback: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let correct = round.correct {
                Label(correct ? "答对了 · \(round.answer)" : "你的答案  \(round.answer)   ·   正确答案  \(item.key.replacingOccurrences(of: "|", with: " / "))",
                      systemImage: correct ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .foregroundStyle(correct ? Color.correct : Color.wrong).font(.headline)
                if round.subject == .listening { Text(item.passage).lineSpacing(3) }
            } else if round.subject == .writing {
                Text("你的回答").font(.headline)
                Text(round.answer)
                Text("参考表达").font(.headline)
                Text(item.key)
            } else {
                Text("已练习 \(round.spokenSeconds) 秒 · 试着再说一遍").font(.headline)
                if round.minutes == 3 { Text(item.key) }
            }
            Text(item.note).foregroundStyle(.secondary)
            if round.correct == nil {
                HStack(spacing: 10) {
                    Text("这次表达得怎么样？").font(.callout)
                    Button(round.rating == .difficult ? "✓ 有点吃力" : "有点吃力") { record(.difficult) }
                    Button(round.rating == .smooth ? "✓ 很顺利" : "很顺利") { record(.smooth) }
                }.buttonStyle(.glass)
                Text("自评只用于下次选题。跳过自评也能完成本轮。").font(.caption).foregroundStyle(.secondary)
            } else if round.excluded?.contains(round.index) == true {
                Label("本题存疑，已从推荐依据中排除。", systemImage: "flag.fill").foregroundStyle(.orange)
            } else {
                HStack {
                    if let seconds = round.seconds?[round.index], seconds > 0 {
                        Text("前台作答 \(seconds) 秒").monospacedDigit().foregroundStyle(.secondary)
                    }
                    Button("答案存疑，不用于推荐") { record(nil) }.buttonStyle(.link)
                }.font(.callout)
            }
        }.fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }

    private func record(_ rating: BriefRating?) {
        do {
            round = try app.study.updateBriefFeedback(round, rating: rating, exclude: rating == nil)
            failure = nil
        } catch { failure = "反馈未保存，请重试。" }
    }

    private func play() {
        Speaker.shared.say(item.passage)
        if !round.played { round.played = true; dirty = true }
    }
    private func check() {
        guard round.canCheck else { return }
        timing = false
        if round.subject == .listening { Speaker.shared.stop() }
        var updated = round
        updated.check()
        save(updated)
    }
    private func save(_ updated: BriefRound) {
        do {
            round = try app.study.saveBrief(updated, finish: updated.canFinish)
            dirty = false
            failure = nil
        } catch {
            failure = "保存失败，请检查是否有其他窗口在练习这一题。"
        }
    }
    private func checkpoint() {
        if dirty && !round.completed { save(round) }
    }
    private func pause() {
        timing = false
        if round.subject == .listening { Speaker.shared.stop() }
        checkpoint()
    }
    private func close() {
        pause()
        dismiss()
    }
}
