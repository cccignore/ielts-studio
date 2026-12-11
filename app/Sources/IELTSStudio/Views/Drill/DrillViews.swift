import SwiftUI

// MARK: - 逐词比对（最长公共子序列）

enum WordDiff {
    struct Token: Identifiable, Hashable {
        let id: Int
        let text: String
        let ok: Bool
    }

    static func words(_ s: String) -> [String] {
        s.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    /// 比较用：小写、去掉首尾标点，统一撇号
    static func key(_ w: String) -> String {
        Grader.normalize(w).trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.symbols))
    }

    /// 返回原文每个词是否听对、用户每个词是否正确，以及得分（原文词的命中比例）
    static func compare(user: String, reference: String) -> (ref: [Token], user: [Token], score: Double) {
        let r = words(reference), u = words(user)
        let rk = r.map(key), uk = u.map(key)
        let n = r.count, m = u.count
        var dp = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        if n > 0 && m > 0 {
            for i in stride(from: n - 1, through: 0, by: -1) {
                for j in stride(from: m - 1, through: 0, by: -1) {
                    dp[i][j] = (!rk[i].isEmpty && rk[i] == uk[j]) ? dp[i + 1][j + 1] + 1 : max(dp[i + 1][j], dp[i][j + 1])
                }
            }
        }
        var rOK = Array(repeating: false, count: n), uOK = Array(repeating: false, count: m)
        var i = 0, j = 0
        while i < n && j < m {
            if !rk[i].isEmpty && rk[i] == uk[j] { rOK[i] = true; uOK[j] = true; i += 1; j += 1 }
            else if dp[i + 1][j] >= dp[i][j + 1] { i += 1 } else { j += 1 }
        }
        // 纯标点的“词”不计分
        for k in 0..<n where rk[k].isEmpty { rOK[k] = true }
        let counted = rk.filter { !$0.isEmpty }.count
        let hit = zip(rk, rOK).filter { !$0.0.isEmpty && $0.1 }.count
        return (r.enumerated().map { Token(id: $0.offset, text: $0.element, ok: rOK[$0.offset]) },
                u.enumerated().map { Token(id: $0.offset, text: $0.element, ok: uOK[$0.offset]) },
                counted == 0 ? 1 : Double(hit) / Double(counted))
    }

    /// 拼出彩色文字：对的正常显示，错的/漏的标红
    static func attributed(_ tokens: [Token], wrong: Color, strike: Bool) -> AttributedString {
        var out = AttributedString()
        for (k, t) in tokens.enumerated() {
            var a = AttributedString(t.text)
            if !t.ok {
                a.foregroundColor = wrong
                a.backgroundColor = wrong.opacity(0.12)
                if strike { a.strikethroughStyle = .single }
            }
            out += a
            if k < tokens.count - 1 { out += AttributedString(" ") }
        }
        return out
    }
}

// MARK: - 逐句听写

struct DictationView: View {
    @Environment(AppModel.self) private var app
    @State private var units: [UnitSummary] = []
    @State private var progress: [String: Int] = [:]
    @State private var attempted: Set<String> = []
    @State private var query = ""
    @State private var selected: String?

    private let tint = Color.channel("listening")

    private var visible: [UnitSummary] {
        let q = query.lowercased()
        return units
            .filter { q.isEmpty || $0.title.lowercased().contains(q) || ($0.titleZh ?? "").contains(query) }
            .sorted { a, b in
                let pa = attempted.contains(a.id), pb = attempted.contains(b.id)
                if pa != pb { return pa }
                return (a.partNo ?? "", a.title) < (b.partNo ?? "", b.title)
            }
    }

    var body: some View {
        HStack(spacing: 0) {
            unitList.frame(width: 300)
            Group {
                if let selected {
                    DictationPractice(unitId: selected) { refreshProgress() }
                        .id(selected)
                } else {
                    EmptyState(symbol: "waveform.and.mic", title: "逐句听写",
                               message: "从左边选一篇听力。每次播放一句，听写下来后逐词比对，适合精听和练拼写。")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .pageChrome("逐句听写", tint: tint)
        .searchable(text: $query, placement: .toolbar, prompt: "搜索听力")
        .onChange(of: app.bankRevision, initial: true) {
            units = app.bank.units(channel: "listening").filter { $0.hasContent && !$0.isMemoryLink }
            attempted = app.study.attemptedUnits()
            refreshProgress()
            // 调试用：启动参数 -openDictation <unitId>
            if selected == nil, let id = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["openDictation"] as? String {
                selected = id
            }
        }
    }

    private func refreshProgress() { progress = app.study.dictationProgress() }

    private var unitList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                ForEach(visible) { u in
                    let on = selected == u.id
                    Button {
                        withAnimation(.smooth) { selected = u.id }
                    } label: {
                        HStack(spacing: 10) {
                            Text(u.partNo?.replacingOccurrences(of: "Part ", with: "P") ?? "")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(on ? .white : tint)
                                .frame(width: 28, height: 22)
                                .background(on ? AnyShapeStyle(tint.gradient) : AnyShapeStyle(tint.opacity(0.12)), in: .rect(cornerRadius: 6))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(u.title).font(.callout).lineLimit(1)
                                HStack(spacing: 6) {
                                    if attempted.contains(u.id) { Text("做过").foregroundStyle(Color.correct) }
                                    if let n = progress[u.id], n > 0 { Text("已听写 \(n) 句") }
                                }
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .background(on ? tint.opacity(0.14) : .clear, in: .rect(cornerRadius: 10))
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(12)
        }
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
        .padding(14)
    }
}

/// 一篇听力的逐句听写
private struct DictationPractice: View {
    let unitId: String
    var onSaved: () -> Void
    @Environment(AppModel.self) private var app
    @State private var audio = AudioController()
    @State private var title = ""
    @State private var sentences: [(s: Sentence, speaker: String?)] = []
    @State private var scores: [Int: Double] = [:]
    @State private var index = 0
    @State private var typed = ""
    @State private var result: (ref: [WordDiff.Token], user: [WordDiff.Token], score: Double)?
    @State private var slow = false
    @State private var added: Set<String> = []
    @FocusState private var focused: Bool

    private let tint = Color.channel("listening")
    private var current: Sentence? { sentences.indices.contains(index) ? sentences[index].s : nil }

    private static let common: Set<String> = ["a", "an", "the", "to", "of", "in", "on", "at", "for", "and", "or", "but", "is", "are",
        "was", "were", "be", "it", "its", "it's", "i", "you", "we", "they", "he", "she", "that", "this", "with", "as", "so",
        "do", "did", "have", "has", "had", "not", "no", "yes", "my", "your", "our", "their", "there", "can", "will", "would",
        "um", "er", "oh", "ok", "okay", "well", "right", "just", "very", "if", "by", "from", "up", "out", "what", "which", "who"]

    /// 这句里没听出来的词（去掉最常见的虚词），可以一键收进单词本
    private func missed(_ r: (ref: [WordDiff.Token], user: [WordDiff.Token], score: Double)) -> [String] {
        var seen = Set<String>()
        return r.ref.filter { !$0.ok }.map { WordDiff.key($0.text) }
            .filter { $0.count >= 3 && $0.rangeOfCharacter(from: .decimalDigits) == nil && !Self.common.contains($0) && seen.insert($0).inserted }
    }

    private func addMissed(_ w: String) {
        guard let s = current else { return }
        var c = VocabCapture(text: w, sentence: s.text)
        c.unitId = unitId
        c.channel = "listening"
        c.title = title
        c.part = app.bank.unit(unitId)?.partNo ?? ""
        c.sentenceIndex = s.index
        c.kind = .dictation
        c.audioStart = s.start
        c.audioEnd = s.end
        if app.captureVocab(c, scope: "dictation") != nil { added.insert(w) }
    }

    var body: some View {
        VStack(spacing: 18) {
            if sentences.isEmpty {
                EmptyState(symbol: "waveform.slash", title: "这篇没有逐句时间轴", message: "换一篇试试。")
            } else {
                header
                practiceCard
                strip
            }
        }
        .padding(.vertical, 20).padding(.trailing, 20)
        .frame(maxWidth: 960, maxHeight: .infinity, alignment: .top)
        .padding(.top, 8)
        .vocabToast(scope: "dictation")
        .task { load() }
        .onDisappear { audio.stop() }
    }

    private var header: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.title2.weight(.bold)).lineLimit(1)
                Text("第 \(index + 1) / \(sentences.count) 句 · 已完成 \(scores.count) 句").foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer()
            if !scores.isEmpty {
                let avg = scores.values.reduce(0, +) / Double(scores.count)
                VStack(alignment: .trailing, spacing: 0) {
                    Text("平均").font(.caption).foregroundStyle(.secondary)
                    Text("\(Int(avg * 100))%").font(.system(.title2, design: .rounded).weight(.bold))
                        .foregroundStyle(avg >= 0.85 ? Color.correct : tint)
                }
            }
        }
    }

    private var practiceCard: some View {
        GlassCard(cornerRadius: 28, padding: 26) {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    Button { play() } label: {
                        Image(systemName: audio.isPlaying ? "speaker.wave.2.fill" : "play.fill")
                            .font(.title2).frame(width: 34, height: 34)
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.circle)
                    .tint(tint)
                    .keyboardShortcut("r", modifiers: .command)
                    .help("播放这一句（⌘R）")
                    Toggle(isOn: $slow) { Label("0.75×", systemImage: "tortoise") }
                        .toggleStyle(.button)
                        .buttonStyle(.glass)
                        .onChange(of: slow) { _, v in audio.setRate(v ? 0.75 : 1) }
                    if let sp = sentences[index].speaker, !sp.isEmpty {
                        Pill(text: sp, symbol: "person.wave.2", color: tint)
                    }
                    Spacer()
                    Button("跳过") { next() }.buttonStyle(.borderless)
                }
                TextField("听到什么写什么，按 Return 检查", text: $typed, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 20))
                    .lineLimit(2...5)
                    .autocorrectionDisabled()
                    .focused($focused)
                    .padding(16)
                    .background(.background.opacity(0.8), in: .rect(cornerRadius: 16))
                    .onSubmit { result == nil ? check() : next() }
                    .disabled(result != nil)
                if let r = result {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Image(systemName: r.score >= 0.999 ? "checkmark.seal.fill" : "text.badge.checkmark")
                                .foregroundStyle(r.score >= 0.85 ? Color.correct : Color.wrong)
                            Text("听对 \(Int(r.score * 100))%").font(.headline)
                            Spacer()
                            Button { next() } label: { Label("下一句", systemImage: "arrow.right") }
                                .buttonStyle(.glassProminent).tint(tint)
                                .keyboardShortcut(.return, modifiers: [])
                        }
                        Text("原文").font(.caption).foregroundStyle(.secondary)
                        Text(WordDiff.attributed(r.ref, wrong: .wrong, strike: false)).font(.system(size: 18)).textSelection(.enabled)
                        Text("你写的").font(.caption).foregroundStyle(.secondary)
                        Text(WordDiff.attributed(r.user, wrong: .orange, strike: true)).font(.system(size: 16))
                        let words = missed(r)
                        if !words.isEmpty {
                            HStack(spacing: 8) {
                                Text("没听出来的词").font(.caption).foregroundStyle(.secondary)
                                ForEach(words.prefix(8), id: \.self) { w in
                                    let done = added.contains(w)
                                    Button { addMissed(w) } label: {
                                        Label(w, systemImage: done ? "checkmark" : "plus")
                                            .font(.callout)
                                    }
                                    .buttonStyle(.glass)
                                    .controlSize(.small)
                                    .disabled(done)
                                    .help(done ? "已加入单词本" : "加入单词本，记下这一句和音频位置")
                                }
                            }
                        }
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
        .animation(.smooth, value: result?.score)
    }

    /// 底部每句一格，颜色表示得分，点击跳到那句
    private var strip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 3) {
                ForEach(sentences.indices, id: \.self) { i in
                    let sc = scores[sentences[i].s.index]
                    RoundedRectangle(cornerRadius: 3)
                        .fill(sc.map { $0 >= 0.85 ? Color.correct : ($0 >= 0.5 ? Color.orange : Color.wrong) } ?? Color.primary.opacity(0.12))
                        .frame(width: 10, height: i == index ? 26 : 18)
                        .onTapGesture { go(i) }
                }
            }
            .padding(10)
        }
        .glassEffect(.regular, in: .capsule)
    }

    private func load() {
        guard let unit = app.bank.loadExam(unitId), let part = unit.parts.first, let doc = part.document else { return }
        title = app.bank.unit(unitId)?.title ?? unit.title
        var list: [(Sentence, String?)] = []
        for seg in doc.segments {
            for s in seg.sentences where s.start != nil && s.end != nil { list.append((s, seg.speaker)) }
        }
        sentences = list.map { (s: $0.0, speaker: $0.1) }
        let saved = app.study.dictationScores(unitId: unitId)
        scores = saved
        index = sentences.firstIndex { saved[$0.s.index] == nil } ?? 0
        if let url = part.audioURL { audio.load(remote: url, cacheKey: part.id) }
        focused = true
        Task {
            if await audio.waitUntilReady() { play() }
        }
    }

    private func play() {
        guard let s = current, let a = s.start else { return }
        audio.loopSentence = false
        audio.play(from: a, to: s.end)
    }

    private func check() {
        guard let s = current else { return }
        let r = WordDiff.compare(user: typed, reference: s.text)
        withAnimation(.smooth) { result = r }
        scores[s.index] = r.score
        app.study.saveDictation(unitId: unitId, sentence: s.index, score: r.score)
        onSaved()
    }

    private func next() { go(min(index + 1, sentences.count - 1)) }

    private func go(_ i: Int) {
        withAnimation(.smooth) {
            index = i
            typed = ""
            result = nil
        }
        focused = true
        play()
    }
}

// MARK: - 答案词拼写

struct SpellingView: View {
    /// 嵌在单词本里时不显示自己的页头和页面背景
    var embedded = false
    @Environment(AppModel.self) private var app
    @AppStorage("spellIncludeUnattempted") private var includeAll = false
    @State private var stats = (total: 0, learned: 0, today: 0)
    @State private var due: [SpellCard] = []
    @State private var queue: [SpellCard] = []
    @State private var practicing = false

    private let tint = Color.mint

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.sectionGap) {
                if !embedded { header }
                GlassEffectContainer(spacing: 4) {
                    HStack(spacing: Metrics.gap) {
                        kpi("词条", "\(stats.total)", "character.book.closed", .indigo)
                        kpi("待复习", "\(due.count)", "clock.arrow.circlepath", .orange)
                        kpi("已熟练", "\(stats.learned)", "checkmark.seal", .green)
                        kpi("今天练了", "\(stats.today)", "flame", .pink)
                    }
                }
                if practicing, !queue.isEmpty {
                    SpellPractice(queue: queue) {
                        practicing = false
                        reload()
                    }
                } else {
                    GlassCard(cornerRadius: 26, padding: 24) {
                        VStack(alignment: .leading, spacing: 14) {
                            Text("怎么练").font(.headline)
                            Text("从做过的听力题里收集答案词（单词和短语，不含字母选项、数字和日期）。每次播放出题的那一句，原文里的答案挖空，听写出来。拼对的按 1、2、5、12… 天的间隔再出现，拼错的 10 分钟后再来一次。")
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Toggle(isOn: $includeAll) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("也收集还没做过的听力题")
                                    Text("会提前看到这些题的答案，影响以后做题的真实水平").font(.caption).foregroundStyle(.orange)
                                }
                            }
                            .toggleStyle(.switch)
                            .onChange(of: includeAll) { _, _ in seed(); reload() }
                            Button {
                                queue = due
                                practicing = true
                            } label: {
                                Label(due.isEmpty ? "今天没有要复习的词" : "开始练习 \(due.count) 个", systemImage: "play.fill")
                                    .padding(.horizontal, 8).padding(.vertical, 4)
                            }
                            .buttonStyle(.glassProminent)
                            .tint(tint)
                            .controlSize(.large)
                            .disabled(due.isEmpty)
                        }
                    }
                }
            }
            .modifier(SpellPadding(embedded: embedded))
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .modifier(SpellChrome(embedded: embedded, tint: tint))
        .onChange(of: app.revision, initial: true) {
            seed()
            reload()
        }
    }

    private var header: some View {
        PageHeader(title: "答案词拼写", subtitle: "听力填空最常见的失分是拼写和单复数，把做过的答案词练到下意识拼对",
                   symbol: "character.cursor.ibeam", tint: tint)
    }

    private func kpi(_ title: String, _ value: String, _ symbol: String, _ color: Color) -> some View {
        StatTile(title: title, value: value, symbol: symbol, color: color)
    }

    private func reload() {
        stats = app.study.spellStats()
        due = app.study.spellCards(dueOnly: true)
    }

    /// 从听力答案里挑出值得练拼写的词：有字母、没有数字、不是选项字母或判断题答案
    private func seed() {
        let attempted = app.study.attemptedUnits()
        let ids = app.bank.units(channel: "listening")
            .filter { $0.hasAnswers && (includeAll || attempted.contains($0.id)) }
            .map(\.id)
        var items: [(unitId: String, qNumber: String, word: String)] = []
        for id in ids {
            for (q, key) in app.bank.answerKeys(id) where Self.isSpellable(key) {
                items.append((id, q, key))
            }
        }
        app.study.seedSpellCards(items)
    }

    static func isSpellable(_ key: String) -> Bool {
        let first = key.split(separator: "|").first.map(String.init) ?? key
        let t = first.trimmingCharacters(in: .whitespaces)
        guard t.count >= 3, t.rangeOfCharacter(from: .letters) != nil, t.rangeOfCharacter(from: .decimalDigits) == nil else { return false }
        if ["TRUE", "FALSE", "NOT GIVEN", "YES", "NO"].contains(t.uppercased()) { return false }
        if t.range(of: #"^[A-Z](\s*[,/]\s*[A-Z])*$"#, options: .regularExpression) != nil { return false }
        return t.split(separator: " ").count <= 3
    }
}

/// 一轮拼写练习
private struct SpellPractice: View {
    let queue: [SpellCard]
    var onFinish: () -> Void
    @Environment(AppModel.self) private var app
    @State private var audio = AudioController()
    @State private var index = 0
    @State private var typed = ""
    @State private var checked: Bool?
    @State private var context: String?
    @State private var title = ""
    @State private var range: (Double, Double?)?
    @State private var right = 0
    @FocusState private var focused: Bool

    private let tint = Color.mint
    private var card: SpellCard? { queue.indices.contains(index) ? queue[index] : nil }

    var body: some View {
        GlassCard(cornerRadius: 28, padding: 26) {
            if let card {
                VStack(alignment: .leading, spacing: 18) {
                    HStack {
                        Text("\(index + 1) / \(queue.count)").font(.headline).monospacedDigit()
                        ProgressView(value: Double(index), total: Double(queue.count)).tint(tint).frame(maxWidth: 240)
                        Spacer()
                        Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        Button("结束") { finish() }.buttonStyle(.borderless)
                    }
                    HStack(spacing: 12) {
                        Button { play() } label: {
                            Image(systemName: audio.isPlaying ? "speaker.wave.2.fill" : "play.fill")
                                .font(.title2).frame(width: 34, height: 34)
                                .contentTransition(.symbolEffect(.replace))
                        }
                        .buttonStyle(.glassProminent)
                        .buttonBorderShape(.circle)
                        .tint(tint)
                        .keyboardShortcut("r", modifiers: .command)
                        .disabled(range == nil)
                        .help("再听一遍（⌘R）")
                        Text(context ?? "这题没有定位到原句，凭记忆写出 Q\(card.qNumber) 的答案")
                            .font(.system(size: 18))
                            .foregroundStyle(context == nil ? .secondary : .primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    TextField("写出空缺的词，按 Return 检查", text: $typed)
                        .textFieldStyle(.plain)
                        .font(.system(size: 22, weight: .medium))
                        .autocorrectionDisabled()
                        .focused($focused)
                        .padding(14)
                        .background(.background.opacity(0.8), in: .rect(cornerRadius: 14))
                        .onSubmit { checked == nil ? check() : next() }
                        .disabled(checked != nil)
                    if let ok = checked {
                        HStack(spacing: 10) {
                            Image(systemName: ok ? "checkmark.seal.fill" : "xmark.seal.fill")
                                .foregroundStyle(ok ? Color.correct : Color.wrong)
                                .symbolEffect(.bounce, value: ok)
                            Text(ok ? "拼对了" : "正确拼写：").font(.headline)
                            if !ok {
                                Text(Grader.displayKey(card.word)).font(.title3.weight(.bold)).foregroundStyle(Color.correct)
                            }
                            Spacer()
                            Button { next() } label: { Label("下一个", systemImage: "arrow.right") }
                                .buttonStyle(.glassProminent).tint(tint)
                                .keyboardShortcut(.return, modifiers: [])
                        }
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
                .animation(.smooth, value: checked)
                .task(id: card.key) { await load(card) }
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "party.popper.fill").font(.system(size: 40)).foregroundStyle(tint)
                    Text("这一轮完成：拼对 \(right) / \(queue.count)").font(.title2.weight(.bold))
                    Button("返回") { onFinish() }.buttonStyle(.glassProminent).tint(tint).controlSize(.large)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .onDisappear { audio.stop() }
    }

    private func load(_ c: SpellCard) async {
        context = nil
        range = nil
        guard let unit = app.bank.loadExam(c.unitId), let part = unit.parts.first else { focused = true; return }
        title = app.bank.unit(c.unitId)?.title ?? unit.title
        let q = unit.groups.lazy.flatMap(\.questions).first { $0.qNumber == c.qNumber }
        if let r = q?.evidence, let doc = part.document {
            let ss = doc.sentences.filter { r.contains($0.index) }
            if let s = ss.first?.start { range = (s, ss.last?.end) }
            context = Self.blanked(ss.map(\.text).joined(separator: " "), answer: c.word)
        }
        if let url = part.audioURL {
            audio.load(remote: url, cacheKey: part.id)
            if await audio.waitUntilReady() { play() }
        }
        focused = true
    }

    /// 把原句里的答案挖空；找不到原词时不显示原句（避免直接看到答案）
    static func blanked(_ text: String, answer: String) -> String? {
        for alt in Grader.variants(answer).sorted(by: { $0.count > $1.count }) {
            let pattern = "\\b" + NSRegularExpression.escapedPattern(for: alt.trimmingCharacters(in: .whitespaces)) + "\\b"
            if let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let ns = text as NSString
                if re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) != nil {
                    return re.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length), withTemplate: "______")
                }
            }
        }
        return nil
    }

    private func play() {
        guard let (a, b) = range else { return }
        audio.play(from: a, to: b)
    }

    private func check() {
        guard let c = card else { return }
        let ok = Grader.textMatches(user: typed, key: c.word)
        withAnimation(.smooth) { checked = ok }
        if ok { right += 1 }
        app.study.reviewSpell(c, correct: ok, answer: typed)
    }

    private func next() {
        withAnimation(.smooth) {
            index += 1
            typed = ""
            checked = nil
        }
        if index >= queue.count { audio.stop() }
    }

    private func finish() {
        audio.stop()
        onFinish()
    }
}

private struct SpellPadding: ViewModifier {
    let embedded: Bool
    func body(content: Content) -> some View {
        if embedded { content.padding(.vertical, 4) } else { content.pageContent() }
    }
}

private struct SpellChrome: ViewModifier {
    let embedded: Bool
    let tint: Color
    func body(content: Content) -> some View {
        if embedded { content } else { content.pageChrome("答案词拼写", tint: tint) }
    }
}
