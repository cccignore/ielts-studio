import SwiftUI

struct WordUseSession: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @AppStorage("wordAutoSpeak") private var autoSpeak = true
    @Binding var source: WordSentenceSource
    let more: () -> Void
    @State private var round: WordUseRound
    @State private var started: Date?
    @State private var ai = WordPracticeAI()
    @State private var issue: String?
    @FocusState private var field: Int?

    init(initial: WordUseRound, source: Binding<WordSentenceSource>, more: @escaping () -> Void) {
        _round = State(initialValue: initial)
        _source = source
        self.more = more
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Label(round.scene.title, systemImage: "text.book.closed").font(.headline).lineLimit(1)
                Pill(text: round.scene.source, color: .orange)
                Spacer()
                if round.finished == nil {
                    TimelineView(.periodic(from: .now, by: 1)) { tick in
                        let time = round.elapsed + round.spent + (started.map { max(0, tick.date.timeIntervalSince($0)) } ?? 0)
                        Text(time >= WordRound.duration ? "已到 6 分钟 · 可暂停" : "\(WordRound.clock(time)) / 6:00")
                            .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                Button(round.finished == nil ? "暂停返回" : "完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let issue {
                ContentUnavailableView("进度保存失败", systemImage: "exclamationmark.triangle", description: Text(issue))
            } else if round.finished != nil {
                recap
            } else {
                HStack(spacing: 12) {
                    ForEach(0..<4, id: \.self) { i in
                        VStack(alignment: .leading, spacing: 6) {
                            Capsule().fill(i <= round.step ? Color.orange : Color.secondary.opacity(0.18)).frame(height: 4)
                            Text(["01   短文串词", "02   整句听写", "03   换句听写", "04   自主造句"][i])
                                .font(.callout.weight(.medium))
                                .foregroundStyle(i == round.step ? Color.primary : Color.secondary)
                        }
                    }
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if round.step == 0 { paragraph }
                        else if let clip = round.clip { listening(clip) }
                        else if let item = WordBank.shared.byWord[round.target] { composition(item) }
                        if let message = ai.issue {
                            Text(message).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6).padding(.horizontal, 4)
                }.id("\(round.step)-\(round.checked)-\(round.feedback != nil)")
                Divider()
                actions
            }
        }.padding(26)
        .task(id: round.step) {
            guard !round.checked && round.feedback == nil else { return }
            resume()
            if let line = round.clip, autoSpeak { Speaker.shared.say(line.sentence) }
            do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
            field = round.step == 0 ? 0 : 3
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in
            pause()
            if !round.checked && round.finished == nil { persist() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in resume() }
        .onChange(of: ai.issue) { _, value in
            if value != nil && NSApplication.shared.isActive { resume() }
        }
        .onDisappear {
            ai.cancel()
            Speaker.shared.stop()
            pause()
            if !round.checked && round.finished == nil { persist() }
        }
    }

    private var recap: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("实练完成 · \(WordRound.clock(round.elapsed))", systemImage: "checkmark.seal.fill")
                    .font(.title2.bold()).foregroundStyle(Color.correct)
                Spacer()
                Button("再练一轮") { more() }.buttonStyle(.glassProminent).tint(.orange)
            }
            ScrollView { WordUseRecap(round: round) }
        }
    }

    @ViewBuilder private var paragraph: some View {
        if !round.checked {
            Text("按顺序填入 3 个完整单词。按 Tab 切换，注意句中词形。")
                .font(.callout).foregroundStyle(.secondary)
            let text = round.scene.reading.enumerated().map { i, line in
                line.blank.replacingOccurrences(of: String(line.answer.prefix(1)) + "_______",
                                                with: "〔\(i + 1)〕\(line.answer.prefix(1))_____")
            }.joined(separator: " ")
            Text(text).font(.system(size: 22, design: .serif)).lineSpacing(7).fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: 14) {
                ForEach(0..<3, id: \.self) { i in
                    VStack(alignment: .leading, spacing: 8) {
                        let line = round.scene.reading[i]
                        TextField("第 \(i + 1) 空", text: $round.gaps[i]).focused($field, equals: i)
                            .onSubmit { if i < 2 { field = i + 1 } else if gapsFilled { check() } }
                            .onChange(of: round.gaps[i]) { _, text in
                                if text.count > 50 { round.gaps[i] = String(text.prefix(50)) }
                            }
                            .useField()
                        if round.hints { Text(WordBank.shared.byWord[line.word]?.meaning ?? "").font(.callout) }
                    }
                }
            }.padding(.top, 8)
        } else {
            ForEach(0..<3, id: \.self) { i in
                let line = round.scene.reading[i]
                let ok = round.gapMatches[i]
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(ok ? Color.correct : Color.wrong)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(line.sentence).font(.system(size: 18, design: .serif))
                        Text(line.translation).foregroundStyle(.secondary)
                        if !ok { Text("\(round.gaps[i].isEmpty ? "留空" : round.gaps[i])  →  \(line.answer)").foregroundStyle(Color.wrong) }
                    }.textSelection(.enabled)
                    Spacer()
                    Button { Speaker.shared.say(line.sentence) } label: {
                        Image(systemName: "speaker.wave.2.fill")
                    }.buttonStyle(.glass).accessibilityLabel("朗读第 \(i + 1) 句")
                }
            }
        }
    }

    @ViewBuilder private func listening(_ line: WordExample) -> some View {
        HStack(spacing: 14) {
            Button { Speaker.shared.say(line.sentence) } label: {
                Label("播放整句", systemImage: "speaker.wave.2.fill")
            }.buttonStyle(.glassProminent).controlSize(.large).tint(.orange).keyboardShortcut("r", modifiers: .command)
            Button { Speaker.shared.say(line.sentence, rate: 0.34) } label: {
                Label("慢速", systemImage: "tortoise")
            }.buttonStyle(.glass).controlSize(.large)
            Text("⌘R 重听 · 系统英音").foregroundStyle(.secondary).font(.callout)
            Spacer()
            Toggle("自动发音", isOn: $autoSpeak).toggleStyle(.switch).controlSize(.small)
        }
        if round.checked {
            ListeningAdvice(line: line, attempt: round.dictations[round.step - 1])
        } else {
            Text("把听到的整句话写下来。可以多听几次，大小写和句末标点不影响得分。")
                .foregroundStyle(.secondary)
            let index = round.step - 1
            TextField("输入整句英文", text: $round.dictations[index], axis: .vertical)
                .focused($field, equals: 3).lineLimit(3...5)
                .onChange(of: round.dictations[index]) { _, text in
                    if text.count > 500 { round.dictations[index] = String(text.prefix(500)) }
                }.useField()
        }
    }

    @ViewBuilder private func composition(_ item: StudyWord) -> some View {
        HStack {
            Text("用这个词写一句和「\(round.scene.title)」有关的新句子。").font(.headline)
            Spacer()
            WordUseProvider(source: $source).disabled(ai.running || round.feedback != nil)
        }
        HStack(spacing: 12) {
            Picker("目标词", selection: $round.target) {
                ForEach(round.scene.words, id: \.self) { key in Text(key).tag(key) }
            }.fixedSize().disabled(ai.running || round.feedback != nil)
                .onChange(of: round.target) { _, _ in ai.issue = nil }
            Text(item.meaning).lineLimit(2)
            if !item.phrase.isEmpty { Text(item.phrase).italic().foregroundStyle(.secondary) }
        }
        if let reply = round.feedback {
            Text(round.writing).font(.system(size: 17, design: .serif)).textSelection(.enabled)
            WritingAdvice(reply: reply, provider: round.provider)
        } else {
            TextField("写你自己的英文句子", text: $round.writing, axis: .vertical)
                .focused($field, equals: 3).lineLimit(2...5).useField().disabled(ai.running)
                .onChange(of: round.writing) { _, text in
                    if text.count > 400 { round.writing = String(text.prefix(400)) }
                }
            if let problem = round.writingIssue, !round.writing.isEmpty {
                Text(problem).font(.callout).foregroundStyle(.orange)
            } else if !round.writing.isEmpty {
                Label("已找到目标词 · \(WordExample.tokens(round.writing).count) 词", systemImage: "checkmark.circle")
                    .font(.callout).foregroundStyle(Color.correct)
            }
            Text(source == .local ? "仅本地检查目标词和基本格式，不判断语法和搭配。" :
                 "仅在点「提交 AI 批改」时，将当前一句和目标词发给 \(source.label)，使用该服务额度。也可本地完成。")
                .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var gapsFilled: Bool {
        round.gaps.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private var actions: some View {
        HStack(spacing: 14) {
            if round.checked {
                Text(round.step == 0 ? "填对 \(round.gapMatches.filter { $0 }.count)/3 空" : "可以重听原句，再跟读一遍。")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button(round.step == 2 ? "去造句" : round.step == 1 ? "听下一句" : "开始听写") { advance() }
                    .buttonStyle(.glassProminent).tint(.orange).keyboardShortcut(.defaultAction)
            } else if round.step == 3 {
                if ai.running {
                    ProgressView().controlSize(.small)
                    Text("正在批改，计时已暂停…")
                    Spacer()
                    Button("取消批改") { ai.cancel(); resume() }.buttonStyle(.glass)
                } else if round.feedback != nil {
                    Button("根据建议重写") {
                        round.previousDraft = round.previousDraft ?? round.writing
                        round.feedback = nil
                        round.provider = nil
                        persist()
                        resume()
                        field = 3
                    }.buttonStyle(.glass)
                    Spacer()
                    Button("保存并完成") { check() }.buttonStyle(.glassProminent).tint(.orange).keyboardShortcut(.defaultAction)
                } else {
                    Text("\(round.writing.count)/400").monospacedDigit().foregroundStyle(.secondary)
                    Spacer()
                    if source.provider != nil {
                        Button("仅本地完成") { check() }.buttonStyle(.glass).disabled(round.writingIssue != nil)
                        Button("提交 AI 批改") { review() }.buttonStyle(.glassProminent).tint(.orange)
                            .disabled(round.writingIssue != nil)
                    } else {
                        Button("本地核对并完成") { check() }.buttonStyle(.glassProminent).tint(.orange)
                            .disabled(round.writingIssue != nil)
                    }
                }
            } else {
                if round.step == 0 {
                    Button("释义提示") { round.hints = true }.buttonStyle(.glass).disabled(round.hints)
                }
                Spacer()
                let empty = round.step == 0 ? !gapsFilled : round.dictations[round.step - 1].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if empty {
                    Button(round.step == 0 ? "留空核对" : "没听出来") { check() }.buttonStyle(.glass)
                }
                Button(round.step == 0 ? "检查短文" : "检查听写") { check() }
                    .buttonStyle(.glassProminent).tint(.orange).disabled(empty).keyboardShortcut(.defaultAction)
            }
        }.controlSize(.large)
    }

    private func check() {
        guard !round.checked, !ai.running else { return }
        field = nil
        Speaker.shared.stop()
        pause()
        persist(submit: true)
    }

    private func advance() {
        guard round.checked, round.step < 3 else { return }
        Speaker.shared.stop()
        round.step += 1
        round.checked = false
        persist()
    }

    private func review() {
        guard let provider = source.provider, let item = WordBank.shared.byWord[round.target],
              round.writingIssue == nil, !ai.running else { return }
        pause()
        persist()
        guard issue == nil else { return }
        ai.review(item, sentence: round.writing, provider: provider) { reply in
            round.feedback = reply
            round.provider = provider.title
            persist()
        }
    }

    private func resume() {
        if started == nil && !round.checked && round.feedback == nil && !ai.running && issue == nil {
            started = Date()
        }
    }

    private func pause() {
        if let started { round.spent += max(0, Date().timeIntervalSince(started)) }
        started = nil
    }

    private func persist(submit: Bool = false) {
        guard issue == nil, round.finished == nil else { return }
        do { round = try app.study.saveWordUse(round, submit: submit) }
        catch { issue = error.localizedDescription }
    }
}

private extension View {
    func useField() -> some View {
        self.textFieldStyle(.plain).font(.system(size: 19, design: .serif))
            .autocorrectionDisabled().padding(14)
            .background(.background.opacity(0.78), in: .rect(cornerRadius: 14))
    }
}
