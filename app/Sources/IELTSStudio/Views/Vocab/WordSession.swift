import SwiftUI

/// The store advances on submit. The just-answered card stays visible until the learner continues.
struct WordSession: View {
    var focusOnly = false
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @AppStorage("examDate") private var examDate: Double = 0
    @AppStorage("wordAutoSpeak") private var autoSpeak = true
    @AppStorage("wordSentenceSource") private var source = WordSentenceSource.claude
    @State private var generator = ExampleGenerator()
    @State private var round: WordRound?
    @State private var memory = [String: WordMemory]()
    @State private var card: RoundCard?
    @State private var started: Date?
    @State private var seconds = 0.0
    @State private var typed = ""
    @State private var correction = ""
    @State private var checked: Bool?
    @State private var revealed = false
    @State private var collected = Set<String>()
    @State private var issue: String?
    @State private var previewWords = [String]()
    @FocusState private var focus: Field?
    private enum Field { case answer, copy }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Label(card?.title ?? "本轮小结", systemImage: "character.book.closed.fill")
                    .font(.headline).foregroundStyle(.orange)
                if let round, card != nil {
                    ProgressView(value: round.progress).frame(width: 100).tint(.orange)
                    Text("\(round.answered)/\(round.answered + round.queue.count)").font(.callout.monospacedDigit())
                    TimelineView(.periodic(from: .now, by: 1)) { tick in
                        let time = round.elapsed + seconds + (started.map { max(0, tick.date.timeIntervalSince($0)) } ?? 0)
                        Text(time >= WordRound.duration ? "答完本题收尾" : "\(WordRound.clock(time)) / 6:00")
                            .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Toggle("自动发音", isOn: $autoSpeak).toggleStyle(.switch).controlSize(.small)
                Button("返回") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(.horizontal, 24).padding(.vertical, 16)
            Divider()
            if let issue {
                ContentUnavailableView {
                    Label("学习已暂停", systemImage: "pause.circle")
                } description: { Text(issue) } actions: { Button("返回计划") { dismiss() } }
            } else if let card, let item = WordBank.shared.byWord[card.word] {
                VStack(spacing: 14) {
                    HStack {
                        if !card.task.choice || checked != nil {
                            Pill(text: item.topic, color: .orange)
                            Text(item.uses.map(\.rawValue).joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                        }
                        if let origin = card.example?.source {
                            Text(origin).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if card.stage == .look || checked != nil {
                            Button { saveWord(item) } label: {
                                Label(collected.contains(item.word) ? "已收进生词" : "收进生词",
                                      systemImage: collected.contains(item.word) ? "bookmark.fill" : "bookmark")
                            }.buttonStyle(.glass).disabled(collected.contains(item.word))
                        }
                    }
                    Spacer(minLength: 0)
                    if card.stage == .look {
                        look(item)
                    } else if card.stage.isSentence && card.example == nil {
                        unavailable
                    } else if card.task.choice {
                        choice(card, item)
                    } else {
                        question(card, item)
                    }
                    Spacer(minLength: 0)
                    controls(card, item)
                    HStack {
                        Text(generator.status)
                        Spacer()
                        ExampleSourcePicker().labelsHidden().fixedSize().controlSize(.small)
                            .help("例句来源 · 仅发送内置词条、释义与搭配")
                    }.font(.caption).foregroundStyle(.secondary)
                }.padding(.horizontal, 32).padding(.vertical, 18)
            } else if let round, round.finished != nil {
                summary(round)
            } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .frame(width: 780, height: 550)
        .background(AmbientBackground(tint: .orange))
        .onAppear { if round == nil { start() } }
        .onDisappear {
            pauseClock()
            if let round, checked == nil, card != nil, issue == nil {
                try? app.study.checkpoint(round, seconds: seconds, hint: card?.hint == true)
            }
            generator.cancel()
            Speaker.shared.stop()
        }
        .onChange(of: source) { prefetch() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in pauseClock() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if started == nil && card != nil && checked == nil { started = Date() }
        }
    }

    @ViewBuilder private func look(_ item: StudyWord) -> some View {
        HStack(spacing: 14) {
            Text(item.word).font(.system(size: 48, weight: .bold, design: .serif))
                .lineLimit(1).minimumScaleFactor(0.6).textSelection(.enabled)
            speak(item.word)
        }
        if !item.phonetic.isEmpty { Text("/\(item.phonetic)/").font(.title3).foregroundStyle(.secondary) }
        if revealed {
            Text(item.meaning).font(.title2.weight(.medium)).multilineTextAlignment(.center)
            if !item.phrase.isEmpty { Text(item.phrase).font(.system(size: 20, design: .serif)).italic() }
            if !item.alternate.isEmpty { Text("另一种拼法  \(item.alternate)").foregroundStyle(.secondary) }
        } else {
            Text("跟读一遍，试着想起词义。").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var unavailable: some View {
        Label("这个词暂时没有新例句", systemImage: "text.book.closed").font(.title2.bold())
        Text("可以重新检查缓存，或先继续。跳过不会扣分，有新句后会安排补练。")
            .foregroundStyle(.secondary)
    }

    private func speak(_ text: String) -> some View {
        Button { Speaker.shared.say(text) } label: {
            Image(systemName: "speaker.wave.2.fill").font(.title3).frame(width: 32, height: 32)
        }.buttonStyle(.glass).buttonBorderShape(.circle).tint(.orange)
            .keyboardShortcut("r", modifiers: .command).help("重听发音 ⌘R").accessibilityLabel("重听发音")
    }

    @ViewBuilder private func choice(_ card: RoundCard, _ item: StudyWord) -> some View {
        if let example = card.example {
            Text(example.sentence).font(.system(size: 23, design: .serif)).multilineTextAlignment(.center)
            if checked == nil { Text("句中的 \(example.answer) 是什么意思？").foregroundStyle(.secondary) }
            else { Text(example.translation).foregroundStyle(.secondary) }
        } else if card.task == .paraphrase {
            Text(WordFocus.guides[item.word]?.paraphrase ?? item.meaning)
                .font(.system(size: 26, design: .serif)).multilineTextAlignment(.center)
            if checked == nil { Text("选择含义最接近的单词").foregroundStyle(.secondary) }
        } else {
            HStack(spacing: 14) {
                if card.task == .meaning {
                    Text(item.word).font(.system(size: 38, weight: .bold, design: .serif))
                } else if checked == nil {
                    Text("听发音，选择对应的词义").font(.title2.weight(.medium))
                }
                speak(item.word)
            }
        }
        if let checked {
            Label("\(item.word)  ·  \(item.meaning)", systemImage: checked ? "checkmark.circle.fill" : "xmark.circle.fill")
                .font(.title3.bold()).foregroundStyle(checked ? Color.correct : Color.wrong)
            if !checked, let selected = WordBank.shared.byWord[typed] {
                Text("你选了 \(selected.word)  ·  \(selected.meaning)").foregroundStyle(.secondary)
            }
            if !checked || card.intensive == true { coaching(card, item) }
        } else {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                ForEach(Array((card.options ?? []).enumerated()), id: \.element) { index, key in
                    if let option = WordBank.shared.byWord[key] {
                        Button {
                            typed = key
                            check(card, item)
                        } label: {
                            HStack(spacing: 12) {
                                Text("\(index + 1)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                                Text(card.task == .paraphrase ? key : option.meaning)
                                    .font(.title3).multilineTextAlignment(.leading).lineLimit(3).minimumScaleFactor(0.75)
                                Spacer(minLength: 0)
                            }.frame(maxWidth: .infinity, minHeight: 55).padding(.horizontal, 12)
                        }.buttonStyle(.glass).buttonBorderShape(.roundedRectangle(radius: 14))
                            .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [])
                    }
                }
            }.frame(maxWidth: 610)
        }
    }

    @ViewBuilder private func coaching(_ card: RoundCard, _ item: StudyWord) -> some View {
        let skill = card.assessedSkill(grade: checked == true ? .good : .again, input: typed)
        if skill == .form, let answer = (card.example ?? card.transformation)?.answer, !item.accepts(answer) {
            Text("词形变化   \(item.word)  →  \(answer)").font(.headline).foregroundStyle(.orange)
        } else {
            let note = WordFocus.tip(item, skill: skill)
            if !note.isEmpty { Text(note).font(.headline).foregroundStyle(.secondary).lineLimit(2) }
        }
    }

    @ViewBuilder private func question(_ card: RoundCard, _ item: StudyWord) -> some View {
        if let form = card.transformation {
            Text(item.word).font(.system(size: 36, weight: .bold, design: .serif))
            Text("写出这个词的\(form.transformationLabel ?? "另一种形式")").font(.title3)
            if card.hint && checked == nil { Text("首字母 \(form.answer.prefix(1)) · \(form.answer.count) 个字母") }
        } else if let example = card.example {
            HStack(alignment: .center) {
                Text(checked == nil ? example.blank(showInitial: card.task == .initial) : example.sentence)
                    .font(.system(size: 24, weight: .medium, design: .serif))
                    .multilineTextAlignment(.center).lineLimit(4).minimumScaleFactor(0.75)
                if checked != nil { speak(example.sentence) }
            }
            if checked != nil { Text(example.translation).foregroundStyle(.secondary).multilineTextAlignment(.center) }
            else if card.task == .form {
                let label = WordExample.families[item.word]?.first { $0.answer == example.answer }?.transformationLabel
                let clue = label ?? "\(example.answer.count) 个字母"
                Text("用 \(item.word) 的正确形式填空" + (card.hint ? "  ·  \(clue)" : "")).foregroundStyle(.secondary)
            } else {
                let guide = card.task == .initial ? "根据首字母和语境，填入完整单词。注意词形。" : "根据语境，填入学过的单词。注意词形。"
                Text(card.hint ? item.meaning : guide).foregroundStyle(.secondary)
            }
        } else {
            HStack(spacing: 14) {
                speak(item.word)
                Text(item.meaning).font(.title2.weight(.medium)).multilineTextAlignment(.center)
            }
            if checked == nil && card.intensive == true && card.hint {
                Text(WordFocus.spellingHint(item)).font(.system(.title3, design: .monospaced))
                    .foregroundStyle(.secondary)
            } else if checked == nil {
                Text(card.hint ? "首字母 \(item.word.prefix(1)) · \(item.word.count) 个字母" : "听发音，拼出完整单词。⌘R 重听。")
                    .foregroundStyle(.secondary)
            }
        }
        if let correct = checked {
            result(card, item, correct: correct)
        } else {
            TextField(card.example == nil ? "输入英文单词" : "填入完整单词", text: $typed)
                .focused($focus, equals: .answer)
                .onSubmit { check(card, item) }
                .task { await focusField(.answer) }
                .roundTextField()
        }
    }

    @ViewBuilder private func result(_ card: RoundCard, _ item: StudyWord, correct: Bool) -> some View {
        let expected = (card.example ?? card.transformation)?.answer ?? item.word
        if correct {
            Label("\(expected) · \(card.hint ? "提示后答对" : "正确")", systemImage: "checkmark.circle.fill")
                .foregroundStyle(Color.correct).font(.title3.bold())
            if card.intensive == true { coaching(card, item) }
            else if card.example == nil && !item.phrase.isEmpty { Text(item.phrase).italic().foregroundStyle(.secondary) }
        } else {
            if card.task == .dictation, let r = slip(expected) {
                HStack(spacing: 16) {
                    Text(SpellDiff.typed(r))
                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                    Text(SpellDiff.reveal(r))
                }.font(.system(size: 23, weight: .medium, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.6)
                if let e = r.error {
                    Label(e.hint + (r.detail.map { "（\($0)）" } ?? ""), systemImage: e.symbol)
                        .font(.headline).foregroundStyle(.orange)
                }
            } else {
                SpellingDifference(input: typed, expected: expected)
            }
            coaching(card, item)
            if card.task == .dictation {
                TextField("对照正确拼法再打一遍", text: $correction)
                    .focused($focus, equals: .copy)
                    .onSubmit { if item.accepts(correction) { prepare() } }
                    .task { await focusField(.copy) }
                    .roundTextField()
            }
        }
    }

    @ViewBuilder private func controls(_ card: RoundCard, _ item: StudyWord) -> some View {
        if card.stage == .look {
            if revealed {
                HStack(spacing: 14) {
                    ForEach([VocabGrade.again, .hard, .good], id: \.rawValue) { grade in
                        Button(["1  不认识", "2  模糊", "3  秒懂"][grade.rawValue]) { submit(grade) }
                            .keyboardShortcut(KeyEquivalent(Character("\(grade.rawValue + 1)")), modifiers: [])
                            .buttonStyle(.glass).controlSize(.large)
                    }
                    Button("4  已认识，跳过") { skipKnown() }
                        .keyboardShortcut("4", modifiers: [])
                        .buttonStyle(.glass).controlSize(.large)
                        .help("早就会拼会用的词：跳过听写和填空，几天后抽查一次")
                }
            } else {
                Button("显示释义") { revealed = true }.keyboardShortcut(.space, modifiers: [])
                    .buttonStyle(.glassProminent).controlSize(.large).tint(.orange).help("空格键翻卡")
            }
        } else if card.stage.isSentence && card.example == nil {
            HStack {
                Button("检查新例句") { prepare() }
                Button("留待补练") { submit(nil) }.buttonStyle(.glassProminent).tint(.orange)
            }.controlSize(.large)
        } else if let checked {
            if !checked && card.task == .dictation && !item.accepts(correction) {
                Button("跳过抄写，稍后重测") { prepare() }.buttonStyle(.glass)
            } else {
                Button(round?.finished == nil ? "下一题" : "查看本轮结果") { prepare() }
                    .buttonStyle(.glassProminent).tint(.orange).controlSize(.large).keyboardShortcut(.defaultAction)
            }
        } else if card.task.choice {
            Button("想不起来") { typed = ""; submit(.again) }.buttonStyle(.glass)
        } else {
            HStack(spacing: 14) {
                Button("想不起来") { typed = ""; submit(.again) }.buttonStyle(.glass)
                Button(card.intensive == true && card.task == .dictation ? "拆词提示" : "提示") {
                    self.card?.hint = true
                    focus = .answer
                }.disabled(card.hint)
                Button(card.task == .form ? "检查词形" : card.stage.isSentence ? "检查填空" : "检查拼写") { check(card, item) }
                    .buttonStyle(.glassProminent).tint(.orange)
                    .disabled(typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.controlSize(.large)
        }
    }

    private func summary(_ done: WordRound) -> some View {
        VStack(spacing: 17) {
            Image(systemName: "checkmark.seal.fill").font(.system(size: 46)).foregroundStyle(.orange.gradient)
            Text("本轮完成 · \(WordRound.clock(done.elapsed))").font(.title.bold()).monospacedDigit()
            HStack(spacing: 16) {
                Pill(text: "新学 \(done.newWords.count) 词", color: .orange)
                if let known = done.known, !known.isEmpty { Pill(text: "已认识 \(known.count) 词", color: .green) }
                Pill(text: "复习 \(done.oldWords.count) 词", color: .indigo)
                if done.spelling.total > 0 { Pill(text: "拼写 \(done.spelling.rate)", color: .correct) }
                if done.context.total > 0 { Pill(text: "语境 \(done.context.rate)", color: .correct) }
            }
            if let extras = done.otherResults {
                HStack {
                    ForEach(extras.keys.sorted(), id: \.self) { key in
                        Pill(text: "\(key) \(extras[key]?.rate ?? "—")", color: .indigo)
                    }
                }
            }
            if !done.errors.isEmpty {
                Text("需要巩固").font(.headline)
                Text(done.errors.keys.sorted().prefix(6).map { "\($0) · \(done.errors[$0] ?? "")" }.joined(separator: "    "))
                    .lineLimit(3).multilineTextAlignment(.center).foregroundStyle(.secondary)
            }
            if !done.deferred.isEmpty { Text("有 \(done.deferred.count) 个词待补练例句").foregroundStyle(.secondary) }
            Text(done.queue.isEmpty ? "已保存本轮记录，错词将优先复习。" : "剩余 \(done.queue.count) 题会在下一轮继续。")
                .foregroundStyle(.secondary)
            HStack(spacing: 16) {
                Button("先到这里") { dismiss() }.buttonStyle(.glass)
                Button("再学一轮 · 6 分钟") { start() }.buttonStyle(.glassProminent).tint(.orange)
            }.controlSize(.large)
        }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(.horizontal, 40)
    }

    private func start() {
        do {
            let info = try app.study.roundDashboard(exam: examDate > 0 ? Date(timeIntervalSince1970: examDate) : nil,
                                                    focusOnly: focusOnly && round == nil)
            guard info.available else { issue = "暂时没有新词或到期词，稍后再来。"; return }
            round = try app.study.openRound(info)
            memory = info.day.memory
            collected = app.study.allVocabKeys()
            previewWords = focusOnly && info.round.queue.allSatisfy({ !$0.stage.isNew }) ? [] :
                Array(info.pending.prefix(2)) + info.upcoming
            prefetch()
            prepare()
        } catch { issue = error.localizedDescription }
    }

    private func prefetch() {
        guard let round, round.finished == nil else { return }
        let targets = round.queue.filter { $0.stage.isSentence }.map(\.word)
        generator.prepare(words: targets + previewWords, source: source, store: app.study)
    }

    private func prepare() {
        guard let state = round else { return }
        Speaker.shared.stop()
        focus = nil
        do {
            let ready = try app.study.prepareCard(state)
            round = ready
            card = ready.current
            checked = nil
            revealed = false
            typed = ""
            correction = ""
            seconds = ready.current?.spent ?? 0
            started = card == nil ? nil : Date()
            if let card {
                if !card.stage.isSentence && autoSpeak && card.task != .paraphrase {
                    Speaker.shared.say(card.word, rate: Float(Speaker.practiceRate))
                }
            }
        } catch { issue = error.localizedDescription }
    }

    private func focusField(_ field: Field) async {
        // Wait for AppKit to finish replacing the previous first responder in the sheet.
        do { try await Task.sleep(for: .milliseconds(65)) } catch { return }
        focus = field
    }

    private func check(_ card: RoundCard, _ item: StudyWord) {
        guard !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        submit(card.accepts(typed, item: item) ? (card.hint ? .hard : .good) : .again)
    }

    /// 拼错但看得出是想拼这个词时，给出错误类型；空着或完全写成别的词时返回 nil
    private func slip(_ expected: String) -> SpellResult? {
        let r = SpellCheck.analyze(typed: typed, key: expected)
        guard !r.isCorrect, let e = r.error, e != .blank, e != .unrelated else { return nil }
        return r
    }

    private func skipKnown() {
        guard let round, let card, card.stage == .look, round.current?.word == card.word else { return }
        pauseClock()
        do {
            self.round = try app.study.recordKnown(round, seconds: seconds, memory: memory)
            seconds = 0
            prepare()
        } catch { issue = error.localizedDescription }
    }

    private func submit(_ grade: VocabGrade?) {
        guard let round, let card, checked == nil, round.current?.word == card.word else { return }
        pauseClock()
        do {
            self.round = try app.study.recordRound(round, grade: grade, seconds: seconds, memory: memory, input: typed)
            seconds = 0
            if card.stage == .look || grade == nil { prepare(); return }
            // 拼错的类型记进拼写统计，拼写页的规律专项和教练页都能看到
            if grade == .again, !card.task.choice {
                let expected = (card.example ?? card.transformation)?.answer ?? card.word
                if let e = SpellCheck.slip(user: typed, key: expected) {
                    app.study.recordSpellError(key: "daily:\(card.word)", word: expected, typed: typed, error: e, origin: "daily")
                }
            }
            focus = nil
            checked = grade != .again
            if let example = card.example, autoSpeak { Speaker.shared.say(example.sentence) }
        } catch { issue = error.localizedDescription }
    }

    private func pauseClock() {
        if let started { seconds += max(0, Date().timeIntervalSince(started)) }
        started = nil
    }

    private func saveWord(_ item: StudyWord) {
        let capture = VocabCapture(text: item.word, sentence: card?.example?.sentence ?? item.phrase,
                                   title: "雅思词汇 · \(item.topic)", kind: .manual)
        app.study.addVocab(key: item.word, word: item.word, entry: Lexicon.lookup(item.word),
                           brief: item.meaning, capture: capture)
        if app.study.vocabItem(item.word) != nil { collected.insert(item.word) }
    }
}

private extension View {
    func roundTextField() -> some View {
        textFieldStyle(.plain).font(.system(size: 25, weight: .medium, design: .serif))
            .multilineTextAlignment(.center).autocorrectionDisabled()
            .padding(13).frame(maxWidth: 465).background(.background.opacity(0.75), in: .rect(cornerRadius: 14))
    }
}

struct SpellingDifference: View {
    let input: String
    let expected: String

    static func differences(_ answer: String, _ expected: String) -> (extra: Set<Int>, missing: Set<Int>) {
        var extra = Set<Int>(), missing = Set<Int>()
        for edit in expected.difference(from: answer) {
            switch edit {
            case .remove(let i, _, _): extra.insert(i)
            case .insert(let i, _, _): missing.insert(i)
            }
        }
        return (extra, missing)
    }

    private func highlighted(_ text: String, _ offsets: Set<Int>, color: Color) -> Text {
        var value = AttributedString(text)
        for index in offsets {
            let start = value.characters.index(value.startIndex, offsetBy: index)
            let end = value.characters.index(after: start)
            value[start..<end].foregroundColor = color
            value[start..<end].underlineStyle = .single
        }
        return Text(value)
    }

    var body: some View {
        let attempt = String(input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().prefix(45))
        let edits = Self.differences(attempt, expected)
        HStack(spacing: 16) {
            if !attempt.isEmpty {
                highlighted(attempt, edits.extra, color: .wrong)
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
            }
            highlighted(expected, edits.missing, color: .correct)
        }.font(.system(size: 23, weight: .medium, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.6)
    }
}
