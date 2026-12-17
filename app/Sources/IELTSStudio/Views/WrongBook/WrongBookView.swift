import SwiftUI

struct WrongBookView: View {
    @Environment(AppModel.self) private var app
    @State private var cards: [ReviewCard] = []
    @State private var causes: [String: String] = [:]
    @State private var noted: Set<String> = []
    @State private var scope: Scope = .due
    @State private var reviewing = false
    @State private var queue: [ReviewCard] = []

    enum Scope: String, CaseIterable, Identifiable { case due = "待复习", all = "全部错题", mastered = "已掌握"; var id: String { rawValue } }

    private var visible: [ReviewCard] {
        switch scope {
        case .due: return cards.filter { !$0.mastered && $0.due <= Date() }
        case .all: return cards.filter { !$0.mastered }
        case .mastered: return cards.filter(\.mastered)
        }
    }

    private var grouped: [(String, [ReviewCard])] {
        Dictionary(grouping: visible) { "\($0.channel == "listening" ? "听力" : "阅读") · \($0.typeName)" }
            .sorted { $0.value.count > $1.value.count }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                ChipPicker(options: Scope.allCases.map { .init(value: $0, title: $0.rawValue, count: count($0)) },
                           selection: $scope, tint: .pink)
                if visible.isEmpty {
                    EmptyState(symbol: scope == .due ? "checkmark.circle" : "tray",
                               title: scope == .due ? "今天的错题都复习完了" : "还没有错题",
                               message: "做题交卷后，做错的题会自动进入这里，按间隔复习的节奏安排回顾。")
                        .frame(height: 320)
                } else {
                    ForEach(grouped, id: \.0) { title, list in
                        VStack(alignment: .leading, spacing: 10) {
                            SectionTitle(title: title, subtitle: "\(list.count) 题")
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: 12)], spacing: 12) {
                                ForEach(list) { c in cardTile(c) }
                            }
                        }
                    }
                }
            }
            .pageContent()
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .pageChrome("错题本", tint: .pink)
        .onChange(of: app.revision, initial: true) {
            cards = app.study.allCards()
            causes = app.study.allCauses()
            noted = app.study.noteKeys()
        }
        .sheet(isPresented: $reviewing, onDismiss: { app.refresh() }) {
            ReviewSessionView(queue: queue) { reviewing = false }
                .environment(app)
                .frame(minWidth: 980, minHeight: 720)
        }
    }

    private func count(_ sc: Scope) -> Int {
        switch sc {
        case .due: return cards.filter { !$0.mastered && $0.due <= Date() }.count
        case .all: return cards.filter { !$0.mastered }.count
        case .mastered: return cards.filter(\.mastered).count
        }
    }

    private var header: some View {
        let due = cards.filter { !$0.mastered && $0.due <= Date() }
        return PageHeader(title: "错题本", subtitle: "做错的题按间隔复习：只看这道题和它的出处，答对 5 次算掌握",
                          symbol: "arrow.triangle.2.circlepath", tint: .pink) {
            Button {
                queue = due.shuffled()
                reviewing = !queue.isEmpty
            } label: {
                Label("开始复习 \(due.count) 题", systemImage: "play.fill").padding(.horizontal, 6)
            }
            .buttonStyle(.glassProminent)
            .tint(.pink)
            .controlSize(.large)
            .disabled(due.isEmpty)
        }
    }

    private func cardTile(_ c: ReviewCard) -> some View {
        HStack(spacing: 12) {
            Text(c.qNumber)
                .font(.system(.callout, design: .rounded).weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(Circle().fill(Color.channel(c.channel).gradient))
            VStack(alignment: .leading, spacing: 2) {
                Text(c.title).lineLimit(1)
                Text(c.mastered ? "已掌握" : dueText(c)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if noted.contains(c.key) {
                Image(systemName: "note.text").foregroundStyle(.secondary).help("这题有笔记，复习检查答案后显示")
            }
            if let cause = causes[c.key] {
                Pill(text: cause, symbol: WrongCause(rawValue: cause)?.symbol, color: .orange)
            }
            HStack(spacing: 2) {
                ForEach(0..<5) { i in
                    Circle().fill(i < c.reps ? Color.correct : Color.primary.opacity(0.1)).frame(width: 6, height: 6)
                }
            }
            .help("连续答对 \(c.reps) 次，满 5 次算掌握")
            Menu {
                Button(c.mastered ? "移回学习中" : "标记为已掌握") {
                    app.study.setMastered(c.key, !c.mastered)
                    app.refresh()
                }
                Button("单独复习这题") {
                    queue = [c]
                    reviewing = true
                }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }
        .padding(12)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 16))
    }

    private func dueText(_ c: ReviewCard) -> String {
        if c.due <= Date() { return "今天复习 · 错过 \(c.lapses) 次" }
        let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: Date()), to: c.due).day ?? 0
        return "\(days) 天后复习 · 错过 \(c.lapses) 次"
    }
}

/// 逐题复习：只显示这道题和它的出处，作答后立刻判分
struct ReviewSessionView: View {
    let queue: [ReviewCard]
    let close: () -> Void
    @Environment(AppModel.self) private var app
    @State private var index = 0
    @State private var session: ExamSession?
    @State private var checked = false
    @State private var correctCount = 0
    @State private var skipped = 0
    @State private var audio = AudioController()
    @State private var loadedAudioFor = ""

    private var card: ReviewCard? { index < queue.count ? queue[index] : nil }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("错题复习").font(.title2.weight(.bold))
                Spacer()
                Text("\(min(index + 1, queue.count)) / \(queue.count)").monospacedDigit().foregroundStyle(.secondary)
                ProgressView(value: Double(index), total: Double(max(queue.count, 1))).frame(width: 160).tint(.pink)
                Button("结束") { audio.stop(); close() }.keyboardShortcut(.cancelAction)
            }
            .padding(20)
            Divider()
            if let card, let session, let group = session.unit.groups.first(where: { $0.questionNumbers.contains(card.qNumber) }) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        HStack {
                            Pill(text: card.typeName, color: .channel(card.channel))
                            Text(card.title).foregroundStyle(.secondary)
                            Spacer()
                            if let last = card.lastAnswer, !last.isEmpty {
                                Text("上次的答案：\(last)").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        evidence(card: card, session: session)
                        QuestionGroupView(group: group, session: session, tint: .channel(card.channel), only: card.qNumber,
                                          onLocate: { q in locate(q, session: session) })
                    }
                    .padding(24)
                }
                .id(card.key)
                Divider()
                HStack {
                    if checked, let o = session.outcome(card.qNumber) {
                        Label(o.isCorrect ? "答对了，间隔会拉长" : "还是错了，明天再来", systemImage: o.isCorrect ? "checkmark.seal.fill" : "xmark.seal.fill")
                            .foregroundStyle(o.isCorrect ? Color.correct : Color.wrong)
                            .font(.headline)
                    }
                    Spacer()
                    if checked {
                        Button("下一题") { next() }
                            .buttonStyle(.glassProminent).tint(.pink)
                            .keyboardShortcut(.return, modifiers: .command)
                    } else {
                        Button("检查答案") { check(card: card, session: session) }
                            .buttonStyle(.glassProminent).tint(.pink)
                            .keyboardShortcut(.return, modifiers: .command)
                    }
                }
                .padding(20)
            } else if card == nil {
                VStack(spacing: 14) {
                    Image(systemName: "party.popper.fill").font(.system(size: 54)).foregroundStyle(.pink.gradient)
                        .symbolEffect(.bounce, options: .repeat(2))
                    Text("复习完成").font(.title.weight(.bold))
                    Text("答对 \(correctCount) / \(queue.count - skipped)").foregroundStyle(.secondary)
                    if skipped > 0 { Text("跳过 \(skipped) 道缺少题目或答案的题目").foregroundStyle(.secondary) }
                    Button("关闭") { close() }.buttonStyle(.glassProminent).tint(.pink)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 12) {
                    Text("本机缺少这道题或标准答案").font(.headline)
                    Text("先推到明天，不影响这道题的复习间隔。").font(.callout).foregroundStyle(.secondary)
                    Button("跳过，不计分") {
                        if let card { app.study.postpone(card.key) }
                        skipped += 1
                        next()
                    }.buttonStyle(.glass)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(AmbientBackground(tint: .pink))
        .onChange(of: index, initial: true) { load() }
        .onDisappear { audio.stop() }
    }

    @ViewBuilder
    private func evidence(card: ReviewCard, session: ExamSession) -> some View {
        if let q = session.question(card.qNumber), let r = q.evidence, let doc = session.document {
            let sentences = doc.sentences.filter { r.contains($0.index) }
            if session.isListening {
                HStack(spacing: 12) {
                    Button {
                        if let (s, e) = session.timeRange(for: r) { audio.play(from: max(0, s - 2), to: e) }
                    } label: { Label("听出题的这几句", systemImage: "waveform") }
                        .buttonStyle(.glass)
                    if checked {
                        Text(sentences.map(\.text).joined(separator: " ")).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    } else {
                        Text("先听再答，检查后显示原文").font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Label("相关原文", systemImage: "text.quote").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    let seg = doc.segmentIndex(containing: r.lowerBound).map { doc.segments[$0] }
                    let paragraph = seg?.sentences ?? sentences
                    Text(attributed(paragraph, highlight: checked ? r : nil))
                        .font(.system(.body, design: .serif))
                        .lineSpacing(5)
                        .textSelection(.enabled)
                }
                .padding(16)
                .background(.background.opacity(0.7), in: .rect(cornerRadius: 16))
            }
        }
    }

    private func attributed(_ ss: [Sentence], highlight: ClosedRange<Int>?) -> AttributedString {
        var out = AttributedString()
        for s in ss {
            var a = AttributedString(s.text + " ")
            if highlight?.contains(s.index) == true { a.backgroundColor = Color.pink.opacity(0.2) }
            out += a
        }
        return out
    }

    private func load() {
        checked = false
        guard let card, let unit = app.bank.loadExam(card.unitId) else { session = nil; return }
        let s = ExamSession(unit: unit, summary: app.bank.unit(card.unitId), keys: app.bank.answerKeys(card.unitId))
        guard let group = unit.groups.first(where: { $0.questionNumbers.contains(card.qNumber) }),
              Grader.completeKeys(s.keys, for: group.kind == .multiple ? group.questionNumbers : [card.qNumber])
        else { session = nil; return }
        s.causes = app.study.causes(unitId: card.unitId)
        s.notes = app.study.questionNotes(unitId: card.unitId)
        session = s
        if unit.isListening, let url = unit.parts.first?.audioURL, loadedAudioFor != unit.id {
            audio.stop()
            audio = AudioController()
            audio.load(remote: url, cacheKey: unit.parts.first?.id ?? unit.id)
            loadedAudioFor = unit.id
        }
    }

    private func check(card: ReviewCard, session: ExamSession) {
        let all = Grader.grade(unit: session.unit, answers: session.answers, keys: session.keys)
        guard let o = all.first(where: { $0.qNumber == card.qNumber }) else { return }
        withAnimation(.spring) {
            session.outcomes = [card.qNumber: o]
            session.phase = .review
            session.expandedAnalyses.insert(card.qNumber)
            checked = true
        }
        if o.isCorrect { correctCount += 1 }
        app.study.review(card, correct: o.isCorrect, answer: o.user)
    }

    private func locate(_ q: Question, session: ExamSession) {
        guard let r = q.evidence, session.isListening, let (s, e) = session.timeRange(for: r) else { return }
        audio.play(from: s, to: e)
    }

    private func next() {
        audio.pause()
        withAnimation(.smooth) { index += 1 }
    }
}
