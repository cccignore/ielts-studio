import SwiftUI
import AppKit

struct ExamView: View {
    let session: ExamSession
    /// 机考模式下“再做一次”回到开考前说明页；为空时就地重置
    var onRetry: (() -> Void)? = nil
    @Environment(AppModel.self) private var app
    @State private var audio = AudioController()
    @State private var showTranscript = true
    @State private var fetchingKeys = false
    @State private var marks: Set<String> = []
    @State private var showClaude = false
    @State private var claudeDraft = ""
    @State private var narrowQuestions = false
    @AppStorage("passageFontSize") private var fontSize: Double = 17
    @Namespace private var ns

    private var tint: Color { .channel(session.unit.channel) }
    private var title: String { session.summary?.title ?? session.unit.title }

    var body: some View {
        ZStack {
            AmbientBackground(tint: tint)
            if session.isListening { listeningLayout } else { readingLayout }
            if session.showResult { resultOverlay.transition(.scale(scale: 0.92).combined(with: .opacity)) }
        }
        .animation(.spring(duration: 0.45, bounce: 0.25), value: session.showResult)
        .navigationTitle(title)
        .navigationSubtitle(subtitle)
        .toolbar { toolbar }
        .onAppear {
            if session.isListening, let url = session.unit.parts.first?.audioURL {
                audio.load(remote: url, cacheKey: session.unit.parts.first?.id ?? session.unit.id)
            }
        }
        .onDisappear {
            audio.stop()
            keepPartial()
        }
        .onChange(of: app.revision, initial: true) {
            marks = app.study.vocabMarks()
            session.collected = app.study.vocabKeys(unitId: session.unit.id)
        }
        .task(id: session.phase == .review) {
            // 调试用：启动参数 -vocabCollect YES，进入复盘后自动收集本篇答案词
            if session.phase == .review, session.hasKeys, UserDefaults.standard.bool(forKey: "vocabCollect") {
                try? await Task.sleep(for: .seconds(1.5))
                session.showResult = false
                collectAnswerWords()
            }
        }
        .vocabToast(scope: vocabScope, bottom: session.isListening ? 96 : 24)
        .inspector(isPresented: Binding(get: { showClaude && session.phase == .review }, set: { showClaude = $0 })) {
            ClaudePanel(session: session, title: title, draft: $claudeDraft)
                .inspectorColumnWidth(min: 320, ideal: 400, max: 600)
        }
        .onAppear {
            // 调试用：启动参数 -openClaude YES，复盘时直接打开侧边栏
            if UserDefaults.standard.bool(forKey: "openClaude") { showClaude = true }
        }
    }

    /// 原文里选中文字后右键“问 AI”
    private func ask(_ text: String, _ s: Sentence?) {
        guard session.phase == .review else { return }
        let quote = text.count > 300 ? String(text.prefix(300)) + "…" : text
        let isSentence = quote.split(separator: " ").count > 6
        claudeDraft = isSentence ? "「\(quote)」这句话怎么理解？和哪道题有关？"
                                 : "「\(quote)」在这里是什么意思？\(s.map { "原句：\($0.text)" } ?? "")"
        showClaude = true
    }

    private var vocabScope: String { "exam-" + session.unit.id }

    /// 复盘时从原文、逐句原文收词
    private func capture(_ text: String, _ s: Sentence?) {
        var c = VocabCapture(text: text, sentence: s?.text)
        c.unitId = session.unit.id
        c.channel = session.unit.channel
        c.title = title
        c.part = session.summary?.partNo ?? session.unit.parts.first?.partNum ?? ""
        c.sentenceIndex = s?.index ?? -1
        c.kind = .text
        if session.isListening {
            c.audioStart = s?.start
            c.audioEnd = s?.end
        }
        if app.captureVocab(c, scope: vocabScope) == nil { NSSound.beep() }
    }

    /// 一次收集本篇所有答案词（单词和短语，不含选项字母、数字）
    private func collectAnswerWords() {
        var n = 0
        for g in session.unit.groups {
            for q in g.questions {
                guard let key = session.keys[q.qNumber], let word = AnswerWord.word(from: key) else { continue }
                if app.captureVocab(AnswerWord.capture(word, question: q, session: session, title: title), announce: false) != nil {
                    n += 1
                }
            }
        }
        app.lastVocab = VocabAdded(key: "", word: n > 0 ? "\(n) 个答案词" : "这篇没有可收的答案词",
                                   phonetic: nil, brief: n > 0 ? "已加入单词本，可在单词本里复习和拼写" : nil,
                                   isNew: true, sourceId: nil, scope: vocabScope)
    }

    private var subtitle: String {
        let part = session.summary?.partNo ?? session.unit.parts.first?.partNum ?? ""
        let zh = session.summary?.titleZh ?? ""
        return [part, zh].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    // MARK: 阅读：左原文、右题目

    private var readingLayout: some View {
        HSplitView {
            PassageView(doc: session.document, fallbackTitle: title, highlight: session.highlight, fontSize: fontSize, tint: tint,
                        marked: marks, onCapture: capture, onAsk: session.phase == .review ? ask : nil)
                .frame(minWidth: 420, idealWidth: 640)
            questionsColumn
                .frame(minWidth: 420, idealWidth: 600)
        }
    }

    // MARK: 听力：题目居中，复盘时右侧显示逐句原文，底部悬浮播放条

    private var listeningLayout: some View {
        HStack(spacing: 0) {
            questionsColumn
                .frame(maxWidth: .infinity)
                // 原文栏滑入滑出时，题目栏一次到位，不跟着逐帧重排长文本
                .animation(nil, value: showTranscript)
            if session.phase == .review && showTranscript, let doc = session.document {
                TranscriptView(doc: doc, audio: audio, highlight: session.highlight, tint: tint, marked: marks, onCapture: capture,
                               onAsk: ask)
                    .frame(width: 420)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .safeAreaBar(edge: .bottom) {
            HStack(spacing: 12) {
                AudioDock(audio: audio, tint: tint, reviewing: session.phase == .review)
                if session.phase == .answering {
                    Button { submit() } label: {
                        Label("交卷 \(session.answeredCount)/\(session.total)", systemImage: "paperplane.fill")
                            .monospacedDigit()
                            .padding(.horizontal, 6).padding(.vertical, 6)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(tint)
                    .controlSize(.large)
                    .keyboardShortcut(.return, modifiers: .command)
                    .transition(.scale.combined(with: .opacity))
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 16)
        }
        .animation(.smooth(duration: 0.35), value: showTranscript)
        .animation(.smooth(duration: 0.35), value: session.phase == .review)
    }

    private var questionsColumn: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    if session.phase == .review { reviewBanner }
                    ForEach(session.unit.groups) { g in
                        QuestionGroupView(group: g, session: session, tint: tint, onLocate: locate, onDispute: dispute)
                            .id(g.id)
                    }
                    // 听力的交卷按钮在底部播放条旁边，阅读放在题目末尾
                    if session.phase == .answering && !session.isListening { submitFooter }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
                .frame(maxWidth: 900)
                .frame(maxWidth: .infinity)
            }
            .scrollEdgeEffectStyle(.soft, for: .all)
            .onGeometryChange(for: Bool.self) { $0.size.width < 760 } action: { narrowQuestions = $0 }
            .environment(\.reviewCompact, narrowQuestions)
            // 交卷时几十道题同时换成复盘样式，直接换好比逐帧重排更顺；成绩卡片照常弹出
            .animation(nil, value: session.phase)
            .onChange(of: session.scrollToReview) { _, q in
                guard let q else { return }
                withAnimation(.smooth(duration: 0.5)) { proxy.scrollTo("review-" + q, anchor: .top) }
                session.scrollToReview = nil
            }
        }
    }

    private var submitFooter: some View {
        HStack {
            Spacer()
            Button { submit() } label: {
                Label("交卷（已答 \(session.answeredCount)/\(session.total)）", systemImage: "paperplane.fill")
                    .padding(.horizontal, 10).padding(.vertical, 4)
            }
            .buttonStyle(.glassProminent)
            .tint(tint)
            .controlSize(.large)
            .keyboardShortcut(.return, modifiers: .command)
            Spacer()
        }
        .padding(.top, 8)
        .padding(.bottom, session.isListening ? 80 : 20)
    }

    private var reviewBanner: some View {
        HStack(spacing: 16) {
            ZStack {
                ProgressRing(value: session.hasKeys ? session.accuracy : 0, color: session.accuracy >= 0.7 ? .correct : .wrong, lineWidth: 5)
                Text(session.hasKeys ? "\(session.correctCount)" : "–").font(.system(.title3, design: .rounded).weight(.bold))
            }
            .frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(session.hasKeys ? "答对 \(session.correctCount) / \(session.total) 题"
                     : session.partialSaved ? "已按有答案的 \(session.keyedCount) 题记录" : "答案尚未同步").font(.headline)
                Text("用时 \(session.elapsed.mmss) · 点击题目旁的「定位」查看出处").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !session.hasKeys { fetchKeysButton }
            if session.hasKeys && session.unit.groups.contains(where: { g in
                g.questions.contains { q in session.keys[q.qNumber].flatMap(AnswerWord.word(from:)) != nil }
            }) {
                Button { collectAnswerWords() } label: { Label("收集答案词", systemImage: "character.book.closed") }
                    .buttonStyle(.glass)
                    .help("把本篇的答案词（单词、短语）一次加入单词本，并记下出题的原句")
            }
        }
        .padding(16)
        .glassEffect(.regular.tint(tint.opacity(0.12)), in: .rect(cornerRadius: 20))
    }

    private var fetchKeysButton: some View {
        Button {
            fetchKeys()
        } label: {
            if fetchingKeys { ProgressView().controlSize(.small) } else { Label("立即获取答案", systemImage: "key.fill") }
        }
        .buttonStyle(.glassProminent)
        .tint(tint)
        .disabled(fetchingKeys || app.sync.isRunning)
    }

    // MARK: 工具栏

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let e = session.elapsed
                let over = !session.isListening && e > 20 * 60 && session.phase == .answering
                Label(e.mmss, systemImage: "timer")
                    .labelStyle(.titleAndIcon)
                    .monospacedDigit()
                    .foregroundStyle(over ? Color.wrong : .primary)
                    .contentTransition(.numericText())
                    .padding(.horizontal, 8)
                    .fixedSize()
                    .help(session.isListening ? "已用时间" : "建议一篇阅读控制在 20 分钟内")
            }
        }
        ToolbarItem {
            Gauge(value: Double(session.answeredCount), in: 0...Double(max(session.total, 1))) {
                Text("进度")
            } currentValueLabel: {
                Text("\(session.answeredCount)/\(session.total)")
            }
            .gaugeStyle(.accessoryCircularCapacity)
            .tint(tint)
            .scaleEffect(0.6)
            .frame(width: 34, height: 30)
            .help("已作答题数")
        }
        if !session.isListening {
            ToolbarItem {
                ControlGroup {
                    Button { fontSize = max(13, fontSize - 1) } label: { Image(systemName: "textformat.size.smaller") }
                    Button { fontSize = min(26, fontSize + 1) } label: { Image(systemName: "textformat.size.larger") }
                }
                .help("原文字号")
            }
        } else if session.phase == .review {
            ToolbarItem {
                Toggle(isOn: $showTranscript) { Label("原文", systemImage: "text.quote") }
                    .help("显示逐句原文")
            }
        }
        ToolbarSpacer(.flexible)
        if session.phase == .review {
            ToolbarItem {
                Toggle(isOn: $showClaude) { Label("问 AI", systemImage: "sparkles") }
                    .help("在侧边栏问 AI 这篇题的问题")
                    .keyboardShortcut("j", modifiers: .command)
            }
        }
        ToolbarItem {
            if session.phase == .answering {
                Button { submit() } label: { Label("交卷", systemImage: "paperplane.fill") }
                    .buttonStyle(.glassProminent)
                    .tint(tint)
            } else {
                Button {
                    retry()
                } label: { Label("再做一次", systemImage: "arrow.counterclockwise") }
            }
        }
    }

    // MARK: 结果浮层

    private var resultOverlay: some View {
        ZStack {
            Color.black.opacity(0.18).ignoresSafeArea()
                .onTapGesture { session.showResult = false }
            VStack(spacing: 18) {
                ZStack {
                    ProgressRing(value: session.hasKeys ? session.accuracy : 0, color: session.accuracy >= 0.7 ? .correct : .wrong, lineWidth: 12)
                        .frame(width: 150, height: 150)
                    VStack(spacing: 0) {
                        Text(session.hasKeys ? "\(session.correctCount)" : "?")
                            .font(.system(size: 54, weight: .bold, design: .rounded))
                            .contentTransition(.numericText(value: Double(session.correctCount)))
                        Text("/ \(session.total)").font(.title3).foregroundStyle(.secondary)
                    }
                }
                if let spec = session.retest {
                    Text(session.repeated ? "同题重练" : "新题复测").font(.title2.bold())
                    Text(spec.baseline).foregroundStyle(.secondary)
                    Text("本次 \(session.correctCount)/\(session.total) · \(session.accuracy.formatted(.percent.precision(.fractionLength(0))))")
                        .font(.headline).foregroundStyle(tint)
                    if session.total < 5 || spec.total < 5 {
                        Text("题量较少，建议再做一篇验证。").font(.callout).foregroundStyle(.secondary)
                    }
                } else {
                    Text(resultMessage).font(.title2.weight(.semibold))
                }
                HStack(spacing: 18) {
                    Label(session.elapsed.mmss, systemImage: "timer")
                    if session.hasKeys {
                        Label("\(session.total - session.correctCount) 题进错题本", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
                .foregroundStyle(.secondary)
                GlassEffectContainer(spacing: 12) {
                    HStack(spacing: 12) {
                        if !session.hasKeys { fetchKeysButton }
                        Button { session.showResult = false } label: { Label("查看解析", systemImage: "lightbulb") }
                            .buttonStyle(.glassProminent).tint(tint)
                        Button {
                            retry()
                        } label: { Label("再做一次", systemImage: "arrow.counterclockwise") }
                            .buttonStyle(.glass)
                    }
                }
                .controlSize(.large)
            }
            .padding(36)
            .frame(width: 440)
            .glassEffect(.regular, in: .rect(cornerRadius: 34))
        }
    }

    private var resultMessage: String {
        guard session.hasKeys else { return session.partialSaved ? "部分题目没有标准答案" : "答案还没同步" }
        switch session.accuracy {
        case 0.9...: return "非常稳！"
        case 0.75..<0.9: return "不错，看看错在哪"
        case 0.5..<0.75: return "还有提升空间"
        default: return "先把错题弄懂"
        }
    }

    // MARK: 动作

    private func submit() {
        audio.pause()
        withAnimation(.spring(duration: 0.5)) { session.submit(store: app.study) }
        app.refresh()
    }

    /// 答案不全时，离开或重做前先把有答案的题记下来，免得作答丢失
    private func keepPartial() {
        guard session.phase == .review, !session.hasKeys, !session.partialSaved else { return }
        session.savePartial(store: app.study)
        if session.partialSaved { app.refresh() }
    }

    private func retry() {
        keepPartial()
        if let onRetry { audio.stop(); onRetry(); return }
        audio.pause()
        withAnimation(.smooth) { session.restart() }
        audio.seek(to: 0)
    }

    private func locate(_ q: Question) {
        guard let r = q.evidence else { return }
        withAnimation(.smooth) {
            session.highlight = r
            session.focusedQuestion = q.qNumber
        }
        if session.isListening, let (s, e) = session.timeRange(for: r) {
            showTranscript = true
            audio.play(from: s, to: e)
        }
    }

    private func dispute(_ qNumber: String) {
        app.study.addDispute(unitId: session.unit.id, qNumber: qNumber, note: "")
        fetchKeys()
    }

    private func fetchKeys() {
        fetchingKeys = true
        app.sync.run(["recheck", session.unit.id]) { _ in
            fetchingKeys = false
            app.bank.reopen()
            let keys = app.bank.answerKeys(session.unit.id)
            if !keys.isEmpty {
                withAnimation(.smooth) { session.regrade(keys: keys, store: app.study) }
            }
            // 重新获取后仍然不全：服务器上就缺这几题的答案，按有答案的题记录
            if !session.hasKeys { session.savePartial(store: app.study) }
            app.refresh()
        }
    }
}

// MARK: - 阅读原文

struct PassageView: View {
    let doc: ArticleDoc?
    let fallbackTitle: String
    let highlight: ClosedRange<Int>?
    let fontSize: Double
    let tint: Color
    var marked: Set<String> = []
    var onCapture: ((String, Sentence?) -> Void)? = nil
    var onAsk: ((String, Sentence?) -> Void)? = nil

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: fontSize * 0.9) {
                    Text(doc?.title ?? fallbackTitle)
                        .font(.system(size: fontSize + 9, weight: .bold, design: .serif))
                        .padding(.bottom, 4)
                    if let doc {
                        ForEach(Array(doc.segments.enumerated()), id: \.offset) { i, seg in
                            paragraph(seg)
                                .id(i)
                        }
                    } else {
                        Text("这篇没有原文数据。").foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 40)
                .padding(.vertical, 34)
                .frame(maxWidth: 780, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(.background.opacity(0.72))
            .scrollEdgeEffectStyle(.soft, for: .all)
            .onChange(of: highlight) { _, h in
                guard let h, let idx = doc?.segmentIndex(containing: h.lowerBound) else { return }
                withAnimation(.smooth(duration: 0.5)) { proxy.scrollTo(idx, anchor: .center) }
            }
        }
    }

    @ViewBuilder private func paragraph(_ seg: Segment) -> some View {
        if let onCapture {
            let serif = NSFont.systemFont(ofSize: fontSize).fontDescriptor.withDesign(.serif)
            SelectableText(
                runs: seg.sentences.map { .init(text: $0.text + " ", tag: $0.index, highlight: highlight?.contains($0.index) == true) },
                font: serif.flatMap { NSFont(descriptor: $0, size: fontSize) } ?? .systemFont(ofSize: fontSize),
                lineSpacing: fontSize * 0.42,
                highlightColor: NSColor(tint).withAlphaComponent(0.22),
                marked: marked,
                onCapture: { t, tag in onCapture(t, seg.sentences.first { $0.index == tag }) },
                onAsk: onAsk.map { ask in { t, tag in ask(t, seg.sentences.first { $0.index == tag }) } }
            )
        } else {
            plainParagraph(seg)
        }
    }

    private func plainParagraph(_ seg: Segment) -> some View {
        var s = AttributedString()
        for sentence in seg.sentences {
            var a = AttributedString(sentence.text + " ")
            if let h = highlight, h.contains(sentence.index) {
                a.backgroundColor = tint.opacity(0.22)
                a.underlineStyle = .single
                a.underlineColor = NSColor(tint)
            }
            s += a
        }
        return Text(s)
            .font(.system(size: fontSize, design: .serif))
            .lineSpacing(fontSize * 0.42)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - 听力逐句原文

struct TranscriptView: View {
    let doc: ArticleDoc
    let audio: AudioController
    let highlight: ClosedRange<Int>?
    let tint: Color
    var marked: Set<String> = []
    var onCapture: ((String, Sentence?) -> Void)? = nil
    var onAsk: ((String, Sentence?) -> Void)? = nil
    @State private var follow = true
    /// 正在播的句子。只在换句时更新，播放进度每 0.1 秒变一次不会让整段原文重绘
    @State private var current: Int?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("逐句原文", systemImage: "text.quote").font(.headline)
                Spacer()
                Toggle("跟随播放", isOn: $follow).toggleStyle(.switch).controlSize(.mini)
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
            SentenceTracker(audio: audio, sentences: doc.sentences, current: $current)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(doc.segments) { seg in
                            if let sp = seg.speaker, !sp.isEmpty {
                                Text(sp).font(.caption.weight(.bold)).foregroundStyle(tint).padding(.top, 8)
                            }
                            ForEach(seg.sentences) { s in
                                sentenceRow(s).id(s.index)
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 90)
                }
                .onChange(of: current) { _, c in
                    guard follow, let c else { return }
                    withAnimation(.smooth) { proxy.scrollTo(c, anchor: .center) }
                }
                .onChange(of: highlight) { _, h in
                    guard let h else { return }
                    withAnimation(.smooth) { proxy.scrollTo(h.lowerBound, anchor: .center) }
                }
            }
        }
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
        .padding(.vertical, 16)
        .padding(.trailing, 16)
    }

    private func sentenceRow(_ s: Sentence) -> some View {
        let isCurrent = current == s.index
        let isEvidence = highlight?.contains(s.index) == true
        let play = { if let a = s.start { audio.play(from: a, to: s.end) } }
        // 单击句子播放这一句；拖选或双击选词后可右键 / ⌘D 加入单词本
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: isCurrent ? "speaker.wave.2.fill" : "play.fill")
                .font(.caption2)
                .foregroundStyle(isCurrent ? tint : .secondary.opacity(0.5))
                .symbolEffect(.variableColor.iterative, isActive: isCurrent && audio.isPlaying)
                .frame(width: 14, height: 16)
            SelectableText(
                runs: [.init(text: s.text, tag: s.index, dim: !isCurrent)],
                font: .preferredFont(forTextStyle: .callout),
                marked: marked,
                onCapture: { t, _ in onCapture?(t, s) },
                onClick: { _ in play() },
                onAsk: onAsk.map { ask in { t, _ in ask(t, s) } }
            )
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(isEvidence ? tint.opacity(0.18) : (isCurrent ? tint.opacity(0.09) : .clear))
        )
        .contentShape(.rect)
        .onTapGesture { play() }
        .animation(.smooth(duration: 0.2), value: isCurrent)
    }
}

// MARK: - 悬浮播放条

struct AudioDock: View {
    let audio: AudioController
    let tint: Color
    let reviewing: Bool

    var body: some View {
        GlassEffectContainer(spacing: 14) {
            HStack(spacing: 14) {
                Button { audio.toggle() } label: {
                    Image(systemName: audio.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title2)
                        .frame(width: 30, height: 30)
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.circle)
                .tint(tint)
                .keyboardShortcut(.space, modifiers: [])
                .disabled(!audio.isReady && audio.duration == 0)

                HStack(spacing: 10) {
                    Button { audio.skip(-5) } label: { Image(systemName: "gobackward.5") }
                        .buttonStyle(.borderless)
                        .keyboardShortcut(.leftArrow, modifiers: [])
                    Text(audio.currentTime.clock).monospacedDigit().font(.callout).frame(width: 44, alignment: .trailing)
                    Slider(value: Binding(get: { audio.currentTime }, set: { audio.seek(to: $0) }),
                           in: 0...max(audio.duration, 1))
                        .tint(tint)
                    Text(audio.duration.clock).monospacedDigit().font(.callout).foregroundStyle(.secondary).frame(width: 44, alignment: .leading)
                    Button { audio.skip(5) } label: { Image(systemName: "goforward.5") }
                        .buttonStyle(.borderless)
                        .keyboardShortcut(.rightArrow, modifiers: [])
                    Menu {
                        ForEach([0.75, 0.9, 1.0, 1.1, 1.25, 1.5], id: \.self) { r in
                            Button("\(r, specifier: "%.2g")×") { audio.setRate(Float(r)) }
                        }
                    } label: {
                        Text("\(Double(audio.rate), specifier: "%.2g")×").monospacedDigit().font(.callout.weight(.semibold))
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("播放速度")
                    if reviewing {
                        Toggle(isOn: Binding(get: { audio.loopSentence }, set: { audio.loopSentence = $0 })) {
                            Image(systemName: "repeat.1")
                        }
                        .toggleStyle(.button)
                        .buttonStyle(.borderless)
                        .help("精听：循环播放当前定位的句子")
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .glassEffect(.regular.interactive(), in: .capsule)
            }
        }
        .frame(maxWidth: 820)
    }
}


/// 只读播放进度、算出当前句子的小视图：进度每次变化只重算它自己
private struct SentenceTracker: View {
    let audio: AudioController
    let sentences: [Sentence]
    @Binding var current: Int?

    var body: some View {
        let t = audio.currentTime
        let idx = sentences.first { s in
            guard let a = s.start, let b = s.end else { return false }
            return t >= a - 0.05 && t <= b + 0.05
        }?.index
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: idx, initial: true) { _, new in
                if current != new { current = new }
            }
    }
}
