import SwiftUI

enum VocabReviewMode: String, Identifiable {
    case recall, spell
    var id: String { rawValue }
    var title: String { self == .recall ? "认词" : "拼写" }
}

/// 一轮单词复习。认词：看词和原句回想意思，再自评；拼写：看中文释义和挖空的原句，写出这个词。
struct VocabReview: View {
    let mode: VocabReviewMode
    let queue: [VocabItem]
    var onFinish: () -> Void
    @Environment(AppModel.self) private var app
    @State private var list: [VocabItem] = []
    @State private var requeued: [String: Int] = [:]
    @State private var index = 0
    @State private var revealed = false
    @State private var typed = ""
    @State private var checked: Bool?
    @State private var source: VocabSource?
    @State private var audio = AudioController()
    @State private var loadedUnit: String?
    @State private var tally: [VocabGrade: Int] = [:]
    @FocusState private var focused: Bool

    private let tint = Color.orange
    private var item: VocabItem? { list.indices.contains(index) ? list[index] : nil }

    var body: some View {
        GlassCard(cornerRadius: 28, padding: 28) {
            if let item {
                VStack(alignment: .leading, spacing: 22) {
                    topBar
                    if mode == .recall { recall(item) } else { spell(item) }
                }
                .animation(.smooth, value: revealed)
                .animation(.smooth, value: checked)
                .task(id: "\(index)-\(item.key)") { await prepare(item) }
            } else {
                finished
            }
        }
        .frame(maxWidth: 820)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear { list = queue }
        .onDisappear { audio.stop() }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Pill(text: mode.title, symbol: mode == .recall ? "eye" : "character.cursor.ibeam", color: tint)
            Text("\(min(index + 1, list.count)) / \(list.count)").font(.headline).monospacedDigit()
            ProgressView(value: Double(index), total: Double(max(list.count, 1))).tint(tint).frame(maxWidth: 260)
            Spacer()
            Button("结束") { audio.stop(); onFinish() }.buttonStyle(.borderless)
        }
    }

    // MARK: 认词

    @ViewBuilder private func recall(_ v: VocabItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text(v.word).font(.system(size: 44, weight: .bold, design: .serif))
                if let p = v.phonetic { Text(p).font(.title3).foregroundStyle(.secondary) }
                Button { Speaker.shared.say(v.word) } label: { Image(systemName: "speaker.wave.2.fill").font(.title3) }
                    .buttonStyle(.borderless)
                    .foregroundStyle(tint)
            }
            if let s = source, !s.sentence.isEmpty { sentenceLine(s, blank: false, word: v) }
        }
        if revealed {
            VStack(alignment: .leading, spacing: 10) {
                if let b = v.brief, !b.isEmpty { Text(b).font(.title2.weight(.medium)) }
                if let e = v.entry {
                    ForEach(Array(e.blocks.prefix(2).enumerated()), id: \.offset) { _, b in
                        ForEach(Array(b.senses.prefix(3).enumerated()), id: \.offset) { _, s in
                            if let x = s.examples.first {
                                (Text(x.en).italic().foregroundStyle(.secondary) + Text("  " + x.zh)).font(.callout)
                            }
                        }
                    }
                }
                if !v.note.isEmpty {
                    Label(v.note, systemImage: "square.and.pencil").font(.callout).foregroundStyle(.secondary)
                }
            }
            .transition(.opacity.combined(with: .move(edge: .top)))
            gradeButtons(v)
        } else {
            Button { revealed = true } label: {
                Label("显示意思", systemImage: "eye").padding(.horizontal, 10).padding(.vertical, 4)
            }
            .buttonStyle(.glassProminent)
            .tint(tint)
            .controlSize(.large)
            .keyboardShortcut(.space, modifiers: [])
            .help("空格键")
        }
    }

    private func gradeButtons(_ v: VocabItem) -> some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                ForEach(VocabGrade.allCases, id: \.self) { g in
                    Button { grade(v, g) } label: {
                        VStack(spacing: 2) {
                            Text(g.title).font(.headline)
                            Text(VocabSchedule.preview(v, g)).font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(minWidth: 86)
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.glass)
                    .tint(g == .again ? Color.wrong : (g == .good ? Color.correct : nil))
                    .keyboardShortcut(KeyEquivalent(Character("\(g.rawValue + 1)")), modifiers: [])
                    .help("按 \(g.rawValue + 1)")
                }
            }
        }
    }

    // MARK: 拼写

    @ViewBuilder private func spell(_ v: VocabItem) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(v.brief?.isEmpty == false ? v.brief! : (v.note.isEmpty ? "（没有释义，听发音写出来）" : v.note))
                .font(.title2.weight(.medium))
            HStack(spacing: 10) {
                Button { playHint(v) } label: {
                    Image(systemName: audio.isPlaying ? "speaker.wave.2.fill" : "play.fill").font(.title3).frame(width: 30, height: 30)
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.circle)
                .tint(tint)
                .keyboardShortcut("r", modifiers: .command)
                .help(source?.audioStart != nil ? "播放原句（⌘R）" : "朗读这个词（⌘R）")
                if let s = source, !s.sentence.isEmpty { sentenceLine(s, blank: checked == nil, word: v) }
            }
        }
        TextField("写出这个词，按 Return 检查", text: $typed)
            .textFieldStyle(.plain)
            .font(.system(size: 24, weight: .medium))
            .autocorrectionDisabled()
            .focused($focused)
            .padding(14)
            .background(.background.opacity(0.8), in: .rect(cornerRadius: 14))
            .onSubmit { checked == nil ? check(v) : next() }
            .disabled(checked != nil)
        if let ok = checked {
            HStack(spacing: 10) {
                Image(systemName: ok ? "checkmark.seal.fill" : "xmark.seal.fill")
                    .foregroundStyle(ok ? Color.correct : Color.wrong)
                    .symbolEffect(.bounce, value: ok)
                Text(ok ? "拼对了" : "正确拼写：").font(.headline)
                if !ok { Text(v.word).font(.title3.weight(.bold)).foregroundStyle(Color.correct) }
                if let p = v.phonetic { Text(p).foregroundStyle(.secondary) }
                Spacer()
                Button { next() } label: { Label("下一个", systemImage: "arrow.right") }
                    .buttonStyle(.glassProminent).tint(tint)
                    .keyboardShortcut(.return, modifiers: [])
            }
            .transition(.opacity.combined(with: .move(edge: .top)))
        }
    }

    private func sentenceLine(_ s: VocabSource, blank: Bool, word v: VocabItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(blank ? Self.blanked(s.sentence, forms: [s.form, v.word]) : Self.marked(s.sentence, forms: [s.form, v.word], tint: tint))
                .font(.system(size: 17, design: .serif))
                .lineSpacing(3)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text([s.title, s.part].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    static func blanked(_ text: String, forms: [String]) -> AttributedString {
        var out = text
        for f in forms.filter({ !$0.isEmpty }).sorted(by: { $0.count > $1.count }) {
            let pattern = #"\b"# + NSRegularExpression.escapedPattern(for: f) + #"\w*"#
            if out.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil {
                out = out.replacingOccurrences(of: pattern, with: "______", options: [.regularExpression, .caseInsensitive])
                break
            }
        }
        return AttributedString(out)
    }

    static func marked(_ text: String, forms: [String], tint: Color) -> AttributedString {
        var a = AttributedString(text)
        for f in forms where !f.isEmpty {
            if let r = a.range(of: f, options: .caseInsensitive) {
                a[r].foregroundColor = tint
                a[r].font = .system(size: 17, weight: .bold, design: .serif)
                break
            }
        }
        return a
    }

    // MARK: 结束

    private var finished: some View {
        VStack(spacing: 14) {
            Image(systemName: "party.popper.fill").font(.system(size: 40)).foregroundStyle(tint)
            Text("这一轮完成").font(.title2.weight(.bold))
            HStack(spacing: 18) {
                ForEach(VocabGrade.allCases, id: \.self) { g in
                    if let n = tally[g], n > 0 {
                        VStack(spacing: 2) {
                            Text("\(n)").font(.system(.title2, design: .rounded).weight(.bold))
                            Text(mode == .spell ? (g == .again ? "拼错" : "拼对") : g.title).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Button("返回单词本") { onFinish() }.buttonStyle(.glassProminent).tint(tint).controlSize(.large)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
    }

    // MARK: 动作

    private func prepare(_ v: VocabItem) async {
        revealed = false
        typed = ""
        checked = nil
        let all = app.study.vocabSources(v.key)
        source = mode == .spell
            ? (all.first { $0.audioStart != nil && !$0.sentence.isEmpty } ?? all.first { !$0.sentence.isEmpty })
            : all.first { !$0.sentence.isEmpty }
        // 调试截图用：-vocabReveal YES 直接显示意思
        if UserDefaults.standard.bool(forKey: "vocabReveal") { revealed = true }
        if mode == .recall {
            Speaker.shared.say(v.word)
        } else {
            focused = true
            playHint(v)
        }
    }

    private func playHint(_ v: VocabItem) {
        guard let s = source, let start = s.audioStart else { Speaker.shared.say(v.word); return }
        if loadedUnit != s.unitId {
            guard let part = app.bank.loadExam(s.unitId)?.parts.first, let url = part.audioURL else { Speaker.shared.say(v.word); return }
            audio.load(remote: url, cacheKey: part.id)
            loadedUnit = s.unitId
        }
        Task { if await audio.waitUntilReady() { audio.play(from: start, to: s.audioEnd) } }
    }

    private func check(_ v: VocabItem) {
        let t = Lexicon.key(Lexicon.clean(typed))
        let ok = !t.isEmpty && (t == v.key || t == Lexicon.key(source?.form ?? "\u{0}"))
        checked = ok
        app.study.reviewVocab(v, grade: ok ? .good : .again, mode: "spell", answer: typed)
        tally[ok ? .good : .again, default: 0] += 1
        if !ok { requeue(v) }
    }

    private func grade(_ v: VocabItem, _ g: VocabGrade) {
        app.study.reviewVocab(v, grade: g, mode: "recall")
        tally[g, default: 0] += 1
        if g == .again { requeue(v) }
        next()
    }

    /// 不认识的词本轮最后再出一次
    private func requeue(_ v: VocabItem) {
        guard requeued[v.key, default: 0] < 1, let fresh = app.study.vocabItem(v.key) else { return }
        requeued[v.key, default: 0] += 1
        list.append(fresh)
    }

    private func next() {
        audio.stop()
        withAnimation(.smooth) { index += 1 }
        if index >= list.count { app.refresh() }
    }
}

/// 复习间隔，复习按钮上显示的“下次”提示与实际调度用同一套规则
enum VocabSchedule {
    static func next(_ v: VocabItem, _ g: VocabGrade) -> (interval: Double, reps: Int, lapses: Int) {
        var interval = v.interval, reps = v.reps, lapses = v.lapses
        switch g {
        case .again:
            reps = 0; lapses += 1; interval = 0
        case .hard:
            interval = reps == 0 ? 1 : max(1, (interval * 1.3).rounded()); reps += 1
        case .good:
            interval = reps == 0 ? 1 : reps == 1 ? 3 : (interval * 2.5).rounded(); reps += 1
        case .easy:
            interval = reps == 0 ? 4 : (max(interval, 1) * 3.5).rounded(); reps += 1
        }
        return (interval, reps, lapses)
    }

    static func preview(_ v: VocabItem, _ g: VocabGrade) -> String {
        let d = next(v, g).interval
        if d == 0 { return "10 分钟后" }
        if d >= 60 { return "掌握" }
        return d < 30 ? "\(Int(d)) 天后" : "\(Int((d / 30).rounded())) 个月后"
    }
}
