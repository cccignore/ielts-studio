import SwiftUI
import UniformTypeIdentifiers

extension Color {
    static let speaking = Color(red: 0.86, green: 0.34, blue: 0.55)
}

/// 口语页：选练习方式、口语题库、历史记录
struct SpeakingView: View {
    @Environment(AppModel.self) private var app
    @State private var hasKey: Bool?
    @State private var active: SpeakingLaunch?
    @State private var records: [SpeakingRecord] = []
    @State private var opened: SpeakingRecord?
    @State private var bank: SpeakingBankInfo?
    @State private var banks: [SpeakingBankInfo] = []
    @State private var stats: [Int64: SpeakingTopicStat] = [:]
    @State private var bankTopics: [SpeakingTopic] = []
    @State private var topicTitles: [Int64: SpeakingTopic] = [:]
    @State private var browsing: SpeakingBankInfo?
    @State private var pasting = false
    @State private var importing: String?
    @State private var importError: String?
    /// 题库窗口或记录窗口里点了「练」：等那个窗口关掉再打开练习
    @State private var pending: SpeakingLaunch?
    @State private var dropTargeted = false
    private static var testImportDone = false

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

                bankCard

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
                active = SpeakingLaunch.make(mode, study: app.study)
            }
            // 测试用：启动参数 -speakingImportFile <文件> 打开口语页时导入一次
            if let path = UserDefaults.standard.string(forKey: "speakingImportFile"), !Self.testImportDone {
                Self.testImportDone = true
                importURLs([URL(fileURLWithPath: path)])
            }
        }
        .sheet(item: $active, onDismiss: reload) { launch in
            SpeakingSessionSheet(launch: launch).environment(app)
        }
        .sheet(item: $opened, onDismiss: afterSheet) { r in
            SpeakingRecordSheet(record: r, onRetry: { pending = $0 }).environment(app)
        }
        .sheet(item: $browsing, onDismiss: afterSheet) { b in
            SpeakingBankSheet(bank: b, onPractice: { pending = $0 }).environment(app)
        }
        .sheet(isPresented: $pasting) {
            SpeakingPasteSheet { text in importText(text) }
        }
    }

    private func afterSheet() {
        reload()
        if let p = pending {
            pending = nil
            DispatchQueue.main.async { active = p }
        }
    }

    private var subtitle: String {
        let graded = records.compactMap { $0.report?.overall }
        if let last = graded.first { return "最近一次 \(String(format: "%.1f", last)) 分 · 共练 \(records.count) 次" }
        return "实时语音对话，像真实考试一样练"
    }

    private func reload() {
        records = app.study.speakingSessions()
        banks = app.study.speakingBanks()
        bank = app.study.activeSpeakingBank()
        bankTopics = bank.map { app.study.speakingTopics(bank: $0.name) } ?? []
        stats = app.study.speakingTopicStats()
        let ids = Array(Set(records.flatMap(\.topicIds)))
        topicTitles = Dictionary(app.study.speakingTopics(ids: ids).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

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
            active = SpeakingLaunch.make(mode, study: app.study)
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

    // MARK: 题库

    private var bankCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Label("口语题库", systemImage: "books.vertical").font(.headline)
                    if let bank {
                        Text(bank.season.isEmpty ? bank.name : "\(bank.season) · \(bank.name)")
                            .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    if importing == nil { bankButtons }
                }
                if let importing {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(importing).font(.callout).foregroundStyle(.secondary)
                    }
                } else if let bank {
                    HStack(spacing: 12) {
                        bankStat("Part 1", total: bank.part1, done: practiced(part: 1), unit: "个话题")
                        bankStat("Part 2 和 3", total: bank.part2, done: practiced(part: 2), unit: "张题卡")
                    }
                    Text("考官按题库出题，没练过的话题优先；导入于 \(bank.importedAt.formatted(.dateTime.year().month().day()))。雅思口语每年 1、5、9 月换题，新一季题库出来后再导入一份就行。")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("还没有题库，考官会自己出常见话题。导入一份当季题库（PDF、Word、Markdown、截图，或从网页复制的文字），考官就按里面的题考你，并记下每个话题练过几次、最近得分。整理用 Gemini，题目只存在本机。")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let importError {
                    Label(importError, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        // 题库文件也可以直接拖到这张卡片上
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter { SpeakingBankImporter.allTypes.contains($0.pathExtension.lowercased()) }
            guard !files.isEmpty, importing == nil, hasKey != false else { return false }
            importURLs(files)
            return true
        } isTargeted: { dropTargeted = $0 }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 22).strokeBorder(Color.speaking, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
            }
        }
    }

    private var bankButtons: some View {
        HStack(spacing: 8) {
            if let bank {
                Button { browsing = bank } label: { Label("浏览题目", systemImage: "list.bullet") }
                    .buttonStyle(.glassProminent)
            }
            Menu {
                Button("选择文件…", systemImage: "doc") { importFiles() }
                Button("粘贴文字…", systemImage: "doc.on.clipboard") { pasting = true }
                if banks.count > 1 {
                    Divider()
                    Picker("使用的题库", selection: Binding(get: { bank?.name ?? "" }, set: { name in
                        UserDefaults.standard.set(name, forKey: "speakingBank")
                        reload()
                    })) {
                        ForEach(banks) { b in Text(b.season.isEmpty ? b.name : "\(b.season) · \(b.name)").tag(b.name) }
                    }
                }
                if let bank {
                    Divider()
                    Button("删除这份题库", systemImage: "trash", role: .destructive) {
                        app.study.deleteSpeakingBank(bank.name)
                        reload()
                    }
                }
            } label: {
                Label(bank == nil ? "导入题库" : "导入新题库", systemImage: "square.and.arrow.down")
            }
            .menuStyle(.button)
            .buttonStyle(.glass)
            .fixedSize()
            .disabled(hasKey == false)
        }
    }

    private func bankStat(_ title: String, total: Int, done: Int, unit: String) -> some View {
        HStack(spacing: 12) {
            ZStack {
                ProgressRing(value: Double(done) / Double(max(total, 1)), color: .speaking, lineWidth: 5)
                Text("\(done)").font(.system(size: 13, weight: .bold, design: .rounded)).monospacedDigit()
            }
            .frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.semibold))
                Text("\(total) \(unit)，练过 \(done) 个").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.speaking.opacity(0.06), in: .rect(cornerRadius: 14))
    }

    private func practiced(part: Int) -> Int {
        bankTopics.filter { $0.part == part && (stats[$0.id]?.count ?? 0) > 0 }.count
    }

    private func importFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = SpeakingBankImporter.allTypes.compactMap { UTType(filenameExtension: $0) }
        panel.message = "选择口语题库：PDF、Word、Markdown、文本或截图，可以多选"
        panel.prompt = "导入"
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        importURLs(panel.urls)
    }

    private func importURLs(_ urls: [URL]) {
        let stem = urls[0].deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: "\\s*[(（]\\d+[)）]$", with: "", options: .regularExpression)
            .replacingOccurrences(of: "_提取内容", with: "")
        runImport(name: stem, source: urls.map(\.lastPathComponent).joined(separator: "、")) { progress in
            try await SpeakingBankImporter.importFiles(urls, progress: progress)
        }
    }

    private func importText(_ text: String) {
        let name = "粘贴的题库 \(Date().formatted(.dateTime.month().day()))"
        runImport(name: name, source: "粘贴") { progress in
            try await SpeakingBankImporter.importText(text, progress: progress)
        }
    }

    private func runImport(name: String, source: String,
                           work: @escaping (@escaping @MainActor (String) -> Void) async throws -> SpeakingBankImporter.Result) {
        importing = "正在读取…"
        importError = nil
        Task {
            do {
                let res = try await work { importing = $0 }
                guard res.topics.contains(where: { $0.part == 1 }) || res.topics.contains(where: { $0.part == 2 }) else {
                    throw Gemini.Failure(message: "没有在里面找到口语题目。")
                }
                app.study.saveSpeakingBank(name: name, season: res.season, source: source, topics: res.topics)
            } catch {
                importError = error.localizedDescription
            }
            withAnimation(.smooth(duration: 0.3)) {
                importing = nil
                reload()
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
                HStack(spacing: 8) {
                    Text(r.mode.title).font(.callout.weight(.semibold))
                    let titles = r.topicIds.compactMap { topicTitles[$0]?.title }
                    if !titles.isEmpty {
                        Text(titles.joined(separator: " · ")).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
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
