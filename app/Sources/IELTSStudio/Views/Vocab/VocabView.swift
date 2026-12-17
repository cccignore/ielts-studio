import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 单词本：做题时收的生词，带离线词典释义、出处原句和原句音频；按间隔复习，可练拼写。
struct VocabView: View {
    @Environment(AppModel.self) private var app
    @AppStorage("vocabTab") private var tab = "daily"
    @State private var items: [VocabItem] = []
    @State private var selection: String?
    @State private var query = ""
    @State private var status: Status = .all
    @State private var channel = "all"
    @State private var sort: Sort = .recent
    @State private var stats = (total: 0, due: 0, mastered: 0, today: 0)
    @State private var reviewing: VocabReviewMode?
    @State private var newWord = ""

    private let tint = Color.orange

    enum Status: String, CaseIterable {
        case all, due, new, mastered
        var title: String {
            switch self {
            case .all: return "全部"
            case .due: return "待复习"
            case .new: return "新词"
            case .mastered: return "已掌握"
            }
        }
    }

    enum Sort: String, CaseIterable, Identifiable {
        case recent = "最近收的", due = "到期时间", alpha = "字母顺序", sources = "出现次数"
        var id: String { rawValue }
    }

    private func matches(_ v: VocabItem, _ s: Status) -> Bool {
        switch s {
        case .all: return true
        case .due: return v.isDue
        case .new: return v.isNew && !v.mastered
        case .mastered: return v.mastered
        }
    }

    private var visible: [VocabItem] {
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        var list = items.filter { v in
            matches(v, status) && (channel == "all" || v.channels.contains(channel)) &&
                (q.isEmpty || v.key.contains(q) || (v.brief ?? "").contains(q) || v.note.lowercased().contains(q))
        }
        switch sort {
        case .recent: break
        case .due: list.sort { $0.due < $1.due }
        case .alpha: list.sort { $0.key < $1.key }
        case .sources: list.sort { $0.sourceCount > $1.sourceCount }
        }
        return list
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.gap) {
            header
            if tab == "daily" {
                let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
                if term.isEmpty {
                    DailyWordsView()
                } else {
                    WordBankSearch(term: term)
                }
            } else if tab == "spelling" {
                SpellingView(embedded: true)
            } else if let mode = reviewing {
                VocabReview(mode: mode, queue: VocabItem.reviewQueue(items, limit: 40)) {
                    withAnimation(.smooth) { reviewing = nil }
                    reload()
                }
                .transition(.opacity.combined(with: .scale(scale: 0.98)))
            } else {
                filters
                HStack(alignment: .top, spacing: Metrics.gap) {
                    list.frame(width: 340)
                    detail
                }
                .frame(maxHeight: .infinity)
            }
        }
        .padding(.horizontal, Metrics.margin)
        .padding(.top, 18)
        .padding(.bottom, Metrics.margin)
        .frame(maxWidth: Metrics.maxWidth, maxHeight: .infinity, alignment: .topLeading)
        .frame(maxWidth: .infinity)
        .pageChrome("单词本", tint: tint)
        .searchable(text: $query, placement: .toolbar,
                    prompt: tab == "daily" ? "搜索内置词汇、释义、搭配" : "搜索单词、释义、笔记")
        .onChange(of: tab) { query = "" }
        .vocabToast(scope: "vocab")
        .onChange(of: app.revision, initial: true) { reload() }
        .task {
            // 调试用：启动参数 -vocabReview recall / spell，直接进入复习
            if let m = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["vocabReview"] as? String,
               let mode = VocabReviewMode(rawValue: m) {
                reload()
                tab = "words"
                reviewing = mode
            }
        }
    }

    // MARK: 头部

    private var header: some View {
        PageHeader(title: "单词本", subtitle: subtitle, symbol: "character.book.closed", tint: tint) {
            HStack(spacing: 10) {
                Picker("", selection: $tab) {
                    Text("每日背词").tag("daily")
                    Text("生词").tag("words")
                    Text("拼写").tag("spelling")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                if tab == "words" && reviewing == nil {
                    Menu {
                        Button { start(.recall) } label: { Label("认词：看词回想意思", systemImage: "eye") }
                        Button { start(.spell) } label: { Label("拼写：看释义和例句写出单词", systemImage: "character.cursor.ibeam") }
                    } label: {
                        Label(stats.due > 0 ? "复习 \(stats.due) 个" : "复习", systemImage: "play.fill")
                    } primaryAction: {
                        start(.recall)
                    }
                    .menuStyle(.button)
                    .buttonStyle(.glassProminent)
                    .tint(tint)
                    .fixedSize()
                    .disabled(stats.due == 0)
                    .help(stats.due == 0 ? "今天没有到期的词" : "点击开始认词复习；右侧箭头可选拼写模式")
                    Button { export() } label: { Image(systemName: "square.and.arrow.up") }
                        .buttonStyle(.glass)
                        .disabled(items.isEmpty)
                        .help("导出为 Anki 可导入的文本（制表符分隔）")
                }
            }
        }
    }

    private var subtitle: String {
        if tab == "daily" { return "雅思词汇 · 自动安排新词和复习" }
        if tab == "spelling" { return "听力填空最常见的失分是拼写和单复数，把答案词练到下意识拼对" }
        guard stats.total > 0 else { return "做题时选中生词右键或 ⌘D 收进来，带释义和出处" }
        return "共 \(stats.total) 个 · 待复习 \(stats.due) · 已掌握 \(stats.mastered) · 今天复习了 \(stats.today)"
    }

    private var filters: some View {
        HStack(spacing: 10) {
            ChipPicker(options: Status.allCases.map { s in .init(value: s, title: s.title, count: items.filter { matches($0, s) }.count) },
                       selection: $status, tint: tint)
            Divider().frame(height: 22)
            ChipPicker(options: [.init(value: "all", title: "全部来源"), .init(value: "listening", title: "听力"),
                                 .init(value: "reading", title: "阅读")], selection: $channel, tint: tint)
            Spacer(minLength: 8)
            Menu {
                Picker("排序", selection: $sort) { ForEach(Sort.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.inline)
            } label: {
                Label(sort.rawValue, systemImage: "arrow.up.arrow.down").font(.callout)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
    }

    // MARK: 列表

    private var list: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "plus.circle.fill").foregroundStyle(tint)
                TextField("手动添加单词或短语，按 Return", text: $newWord)
                    .textFieldStyle(.plain)
                    .onSubmit(addManual)
            }
            .padding(.horizontal, 14).padding(.vertical, 11)
            Divider().opacity(0.6)
            if visible.isEmpty {
                EmptyState(symbol: items.isEmpty ? "character.book.closed" : "line.3.horizontal.decrease.circle",
                           title: items.isEmpty ? "单词本还是空的" : "没有符合条件的词",
                           message: items.isEmpty
                               ? "做完题在复盘页的原文、逐句原文里选中生词，右键“加入单词本”或按 ⌘D；答案词可一键收集；作答中也能右键记下。"
                               : "换个筛选条件试试。")
                    .padding(20)
                    .frame(maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(visible) { v in
                                row(v).id(v.key)
                            }
                        }
                        .padding(6)
                    }
                    .onChange(of: selection) { _, k in
                        if let k { withAnimation(.smooth) { proxy.scrollTo(k) } }
                    }
                }
            }
        }
        .glassEffect(.regular, in: .rect(cornerRadius: Metrics.corner))
    }

    private func row(_ v: VocabItem) -> some View {
        let on = selection == v.key
        return Button {
            selection = v.key
        } label: {
            HStack(alignment: .center, spacing: 10) {
                Circle()
                    .fill(v.mastered ? Color.correct : (v.isDue ? tint : Color.primary.opacity(0.15)))
                    .frame(width: 7, height: 7)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(v.word).font(.system(size: 15, weight: .semibold))
                        if let p = v.phonetic { Text(p).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    Text(v.brief?.isEmpty == false ? v.brief! : (v.note.isEmpty ? "（词典里没有这个词条，可以写笔记）" : v.note))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                HStack(spacing: 3) {
                    ForEach(VocabSource.Kind.allCases.filter { v.kinds.contains($0.rawValue) }, id: \.self) { k in
                        Image(systemName: k.symbol).font(.caption2).foregroundStyle(.secondary)
                    }
                    if v.sourceCount > 1 {
                        Text("×\(v.sourceCount)").font(.caption2.weight(.semibold)).foregroundStyle(tint).monospacedDigit()
                    }
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(on ? tint.opacity(0.16) : .clear, in: .rect(cornerRadius: 10))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(v.mastered ? "移回复习" : "标为已掌握") { app.study.setVocabMastered(v.key, !v.mastered); app.refresh() }
            Button("朗读") { Speaker.shared.say(v.word) }
            Divider()
            Button("删除", role: .destructive) { delete(v) }
        }
    }

    // MARK: 详情

    @ViewBuilder private var detail: some View {
        if let key = selection, let v = items.first(where: { $0.key == key }) {
            VocabDetail(item: v, tint: tint, onDelete: { delete(v) })
                .id(v.key)
        } else {
            VStack(spacing: 14) {
                EmptyState(symbol: "text.magnifyingglass", title: items.isEmpty ? "怎么收词" : "选一个词查看",
                           message: items.isEmpty
                               ? "复盘页：选中原文或逐句原文里的词，右键或 ⌘D。\n题目旁的书本按钮收答案词，顶部“收集答案词”一次收全篇。\n机考作答中：选中后右键“加入单词本”，交卷后再看释义。\n逐句听写：检查后点没听出来的词。"
                               : "右边会显示词典释义、你的笔记、每个出处的原句，听力出处还能直接播放原句。")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .glassEffect(.regular, in: .rect(cornerRadius: Metrics.corner))
        }
    }

    // MARK: 动作

    private func reload() {
        items = app.study.vocabItems()
        stats = app.study.vocabStats()
        app.vocabDue = stats.due
        if selection == nil || !items.contains(where: { $0.key == selection }) {
            selection = visible.first?.key
        }
    }

    private func start(_ mode: VocabReviewMode) {
        guard stats.due > 0 else { return }
        withAnimation(.smooth) { reviewing = mode }
    }

    private func addManual() {
        let t = newWord.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        var c = VocabCapture(text: t, sentence: nil)
        c.kind = .manual
        if let a = app.captureVocab(c, scope: "vocab") {
            newWord = ""
            reload()
            selection = a.key
        } else {
            NSSound.beep()
        }
    }

    private func delete(_ v: VocabItem) {
        app.study.deleteVocab(v.key)
        if selection == v.key { selection = nil }
        app.refresh()
    }

    /// 导出成制表符分隔的文本：单词、音标、释义、笔记、例句、出处（Anki “导入文件”可直接识别）
    private func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "IELTS 单词本.txt"
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let sources = app.study.allVocabSources()
        let clean: (String) -> String = { $0.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ") }
        var lines = ["#separator:tab", "#html:false", "#columns:单词\t音标\t释义\t笔记\t例句\t出处"]
        for v in items {
            let s = sources[v.key]?.first
            let origin = s.map { [$0.title, $0.part, $0.qNumber.isEmpty ? "" : "Q\($0.qNumber)"].filter { !$0.isEmpty }.joined(separator: " ") } ?? ""
            lines.append([v.word, v.phonetic ?? "", v.brief ?? "", v.note, s?.sentence ?? "", origin].map(clean).joined(separator: "\t"))
        }
        try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }
}

// MARK: - 词条详情

struct VocabDetail: View {
    let item: VocabItem
    let tint: Color
    var onDelete: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @State private var sources: [VocabSource] = []
    @State private var note = ""
    @State private var audio = AudioController()
    @State private var loadedUnit: String?
    @State private var playing: Int64?

    private var entry: Lexicon.Entry? { item.entry }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                head
                noteBox
                if let e = entry, !e.blocks.isEmpty { definition(e) }
                sourcesSection
            }
            .padding(26)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollEdgeEffectStyle(.soft, for: .all)
        .glassEffect(.regular, in: .rect(cornerRadius: Metrics.corner))
        .task {
            note = item.note
            sources = app.study.vocabSources(item.key)
        }
        .onDisappear {
            saveNote()
            audio.stop()
        }
    }

    private var head: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(item.word).font(.system(size: 34, weight: .bold, design: .serif)).textSelection(.enabled)
                    if let p = item.phonetic { Text(p).font(.title3).foregroundStyle(.secondary) }
                    Button { Speaker.shared.say(item.word) } label: { Image(systemName: "speaker.wave.2.fill") }
                        .buttonStyle(.borderless)
                        .foregroundStyle(tint)
                        .help("朗读（英式发音）")
                }
                if let b = item.brief, !b.isEmpty {
                    Text(b).font(.title3).textSelection(.enabled)
                }
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 8) {
                Button {
                    app.study.setVocabMastered(item.key, !item.mastered)
                    app.refresh()
                } label: {
                    Label(item.mastered ? "已掌握" : "标为已掌握", systemImage: item.mastered ? "checkmark.seal.fill" : "checkmark.seal")
                }
                .buttonStyle(.glass)
                .tint(item.mastered ? Color.correct : nil)
                Menu {
                    Button("删除这个词", role: .destructive) { onDelete() }
                } label: { Image(systemName: "ellipsis").frame(width: 16, height: 16) }
                    .menuStyle(.button)
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .menuIndicator(.hidden)
                    .fixedSize()
            }
        }
    }

    private var status: String {
        if item.mastered { return "已掌握，不再出现在复习里" }
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "zh_CN")
        let when = item.isDue ? "现在可以复习" : "下次复习 " + f.localizedString(for: item.due, relativeTo: Date())
        let made = item.reps > 0 ? " · 连续记住 \(item.reps) 次" : ""
        let lost = item.lapses > 0 ? " · 忘过 \(item.lapses) 次" : ""
        return when + made + lost
    }

    private var noteBox: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("我的笔记", systemImage: "square.and.pencil").font(.headline)
            TextField("记下同义替换、搭配、易混词……", text: $note, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...6)
                .padding(10)
                .background(.background.opacity(0.6), in: .rect(cornerRadius: 10))
                .onSubmit(saveNote)
                .onChange(of: note) { _, _ in saveNoteSoon() }
        }
    }

    @State private var saveTask: Task<Void, Never>?
    private func saveNoteSoon() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(600))
            if !Task.isCancelled { saveNote() }
        }
    }

    private func saveNote() {
        guard note != item.note else { return }
        app.study.setVocabNote(item.key, note)
    }

    private func definition(_ e: Lexicon.Entry) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("词典释义", systemImage: "book").font(.headline)
            ForEach(Array(e.blocks.enumerated()), id: \.offset) { _, b in
                VStack(alignment: .leading, spacing: 8) {
                    if !b.pos.isEmpty { Pill(text: b.pos, color: tint) }
                    ForEach(Array(b.senses.enumerated()), id: \.offset) { i, s in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            if b.senses.count > 1 {
                                Text("\(i + 1)").font(.caption.weight(.bold)).foregroundStyle(tint).frame(width: 14)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    if let l = s.label { Text(l).font(.callout).foregroundStyle(.secondary).italic() }
                                    Text(s.gloss).font(.body)
                                }
                                ForEach(Array(s.examples.prefix(3).enumerated()), id: \.offset) { _, x in
                                    (Text(x.en).foregroundStyle(.secondary).italic() + Text(x.zh.isEmpty ? "" : "  " + x.zh))
                                        .font(.callout)
                                }
                            }
                            .textSelection(.enabled)
                        }
                    }
                }
            }
        }
    }

    private var sourcesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("出处 \(sources.count)", systemImage: "quote.opening").font(.headline)
            if sources.isEmpty {
                Text("手动添加的词没有出处。").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(sources) { s in sourceCard(s) }
        }
    }

    private func sourceCard(_ s: VocabSource) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Pill(text: s.kind.label, symbol: s.kind.symbol, color: .channel(s.channel))
                Text([s.title, s.part, s.qNumber.isEmpty ? "" : "Q\(s.qNumber)"].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                Spacer()
                if s.audioStart != nil {
                    Button { playSource(s) } label: {
                        Label("听原句", systemImage: playing == s.id && audio.isPlaying ? "speaker.wave.2.fill" : "play.fill")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(Color.channel(s.channel))
                }
                if !s.unitId.isEmpty {
                    Button { openWindow(id: "exam", value: s.unitId) } label: { Label("打开这篇", systemImage: "arrow.up.forward.square") }
                        .buttonStyle(.borderless)
                }
                Menu {
                    Button("删除这条出处", role: .destructive) {
                        app.study.deleteVocabSource(s.id)
                        sources.removeAll { $0.id == s.id }
                        app.refresh()
                    }
                } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
            }
            if !s.sentence.isEmpty {
                Text(highlighted(s.sentence, form: s.form))
                    .font(.system(size: 15, design: .serif))
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .background(Color.channel(s.channel).opacity(0.06), in: .rect(cornerRadius: 12))
    }

    private func highlighted(_ sentence: String, form: String) -> AttributedString {
        var a = AttributedString(sentence)
        let candidates = [form, item.word].filter { !$0.isEmpty }
        for c in candidates {
            if let r = a.range(of: c, options: [.caseInsensitive]) {
                a[r].font = .system(size: 15, weight: .bold, design: .serif)
                a[r].foregroundColor = tint
                break
            }
        }
        return a
    }

    private func playSource(_ s: VocabSource) {
        guard let start = s.audioStart else { return }
        if loadedUnit != s.unitId {
            guard let part = app.bank.loadExam(s.unitId)?.parts.first, let url = part.audioURL else { return }
            audio.load(remote: url, cacheKey: part.id)
            loadedUnit = s.unitId
        }
        playing = s.id
        Task {
            if await audio.waitUntilReady() { audio.play(from: start, to: s.audioEnd) }
        }
    }
}
