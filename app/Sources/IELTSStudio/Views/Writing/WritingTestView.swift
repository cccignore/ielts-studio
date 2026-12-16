import AppKit
import SwiftUI

/// 写作机考：单篇（Task 1 或 Task 2）或整套模考（Task 1 + Task 2，60 分钟）。
@Observable
final class WritingTest {
    struct Essay: Identifiable {
        let id: String
        let doc: WritingDoc?
        let summary: UnitSummary?
        var text: String
        var seconds: Int
        var isTask1: Bool { doc?.parts.first?.isTask1 ?? (summary?.taskType?.hasPrefix("task1") ?? false) }
        var minWords: Int { isTask1 ? 150 : 250 }
        var words: Int { WritingTest.count(text) }
        var title: String { summary?.title ?? doc?.title ?? "Writing" }
    }
    enum Phase { case intro, answering, review }

    let id = UUID().uuidString
    let isMock: Bool
    var tasks: [Essay]
    var phase: Phase = .intro
    var current = 0
    var startedAt: Date?
    var finishedAt: Date?
    var hidden = false
    var timeUpHandled = false

    init(tasks: [Essay], isMock: Bool) {
        self.tasks = tasks
        self.isMock = isMock
    }

    var timeLimit: TimeInterval {
        if isMock || tasks.count > 1 { return 60 * 60 }
        return (tasks.first?.isTask1 ?? true) ? 20 * 60 : 40 * 60
    }

    func remaining(now: Date = Date()) -> TimeInterval {
        guard let s = startedAt else { return timeLimit }
        return timeLimit - (finishedAt ?? now).timeIntervalSince(s)
    }

    /// 机考按空格分词计数
    static func count(_ s: String) -> Int { s.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count }
}

struct WritingTestView: View {
    let value: String
    @Environment(AppModel.self) private var app
    @State private var test: WritingTest?
    @State private var resume: (text: String, seconds: Int)?
    /// 上次已经交卷：开考页可以直接看作文和批改
    @State private var pastDone = false

    var body: some View {
        Group {
            if let test {
                if test.phase == .review {
                    WritingReviewView(test: test)
                        .transition(.opacity)
                } else {
                    WritingExamView(test: test, resume: resume, pastDone: pastDone)
                }
            } else {
                ProgressView().controlSize(.large)
            }
        }
        .animation(.smooth(duration: 0.3), value: test?.phase == .review)
        .onAppear { if test == nil { load() } }
    }

    private func load() {
        guard let spec = TestSpec(value) else { return }
        let tasks = spec.unitIds.map { id in
            WritingTest.Essay(id: id, doc: app.bank.loadWriting(id), summary: app.bank.unit(id), text: "", seconds: 0)
        }
        // 单篇：有没写完的草稿时，开考页提供“接着写”
        if !spec.isMock, let id = spec.unitIds.first, let d = app.study.draft(id), !d.text.isEmpty {
            resume = (d.text, d.seconds)
            pastDone = d.done
        }
        let t = WritingTest(tasks: tasks, isMock: spec.isMock)
        // 调试用：启动参数 -writingDemo <文本文件>，直接带着作文进入交卷后的页面（多篇用一行 ===== 分隔）
        if let path = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["writingDemo"] as? String,
           let text = try? String(contentsOfFile: path, encoding: .utf8) {
            let parts = text.components(separatedBy: "\n=====\n")
            for i in t.tasks.indices where i < parts.count {
                t.tasks[i].text = parts[i].trimmingCharacters(in: .whitespacesAndNewlines)
                t.tasks[i].seconds = t.tasks[i].isTask1 ? 19 * 60 : 38 * 60
            }
            t.phase = .review
        }
        test = t
    }
}

// MARK: - 作答

struct WritingExamView: View {
    let test: WritingTest
    let resume: (text: String, seconds: Int)?
    var pastDone = false
    @Environment(AppModel.self) private var app
    @AppStorage("cdTextSize") private var textSize = "m"
    @AppStorage("candidateID") private var candidateID = "0000 0000 0000"
    @AppStorage("cdFullScreen") private var fullScreen = false
    @State private var showSubmit = false
    @State private var showTimeUp = false
    @State private var showHelp = false
    @State private var lastSave = Date()

    private var fontSize: CGFloat { textSize == "xl" ? 21 : textSize == "l" ? 18 : 15 }
    private var blue: Color { Color(red: 0.17, green: 0.42, blue: 0.69) }

    var body: some View {
        VStack(spacing: 0) {
            header
            if test.phase == .intro {
                intro
            } else {
                ZStack {
                    answering
                    if test.hidden { hiddenCover }
                }
                footer
            }
        }
        .background(Color.white)
        .environment(\.colorScheme, .light)
        .navigationTitle(test.isMock ? "写作模考" : (test.tasks.first?.title ?? "写作"))
        .ignoresSafeArea(.container, edges: .top)
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .task(id: test.phase) { await tickLoop() }
        .task {
            // 截图和调试用：启动参数 -cdAutoStart YES 直接开考
            if UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["cdAutoStart"] != nil, test.phase == .intro {
                begin(resume: false)
            }
        }
        .onDisappear {
            if test.phase == .answering {
                saveAll(done: false)
                app.refresh()
            }
        }
        .alert("提交作文？", isPresented: $showSubmit) {
            Button("提交") { submit() }
            Button("继续写", role: .cancel) {}
        } message: {
            Text(test.tasks.map { "\($0.isTask1 ? "Part 1" : "Part 2")：\($0.words) 词（要求至少 \($0.minWords)）" }.joined(separator: "\n"))
        }
        .alert("时间到", isPresented: $showTimeUp) {
            Button("交卷") { submit() }
            Button("继续写（超时）", role: .cancel) {}
        } message: {
            Text("规定时间已经用完。真实考试会自动收卷，练习时可以选择继续写完。")
        }
    }

    // MARK: 顶栏

    private var header: some View {
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Academic Writing").font(.custom("Arial", size: 14).bold())
                Text("Test taker  \(candidateID)").font(.custom("Arial", size: 11)).foregroundStyle(.secondary)
            }
            .padding(.leading, 84)
            Spacer()
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                let r = test.remaining(now: ctx.date)
                HStack(spacing: 6) {
                    Image(systemName: "clock")
                    Text(timeText(r)).font(.custom("Arial", size: 14).bold()).monospacedDigit()
                }
                .foregroundStyle(r <= 5 * 60 && test.phase == .answering ? Color(red: 0.8, green: 0.1, blue: 0.1) : .black)
            }
            Spacer()
            HStack(spacing: 6) {
                chromeButton("Help", "questionmark.circle") { showHelp.toggle() }
                    .popover(isPresented: $showHelp, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("作答帮助").font(.headline)
                            Label("和考场一样，没有拼写检查、自动更正和联想输入", systemImage: "textformat.abc")
                            Label("右下角实时显示词数（按空格分词，与机考一致）", systemImage: "number")
                            Label("底部 Part 1 / Part 2 切换题目，作文会自动保存", systemImage: "rectangle.split.2x1")
                        }
                        .font(.callout)
                        .padding(16)
                        .frame(width: 380)
                    }
                if test.phase == .answering {
                    chromeButton(test.hidden ? "Show" : "Hide", test.hidden ? "eye" : "eye.slash") { test.hidden.toggle() }
                }
                Menu {
                    Picker("Text size", selection: $textSize) {
                        Text("Standard").tag("m"); Text("Large").tag("l"); Text("Extra large").tag("xl")
                    }
                    Divider()
                    Button("切换全屏") { NSApp.keyWindow?.toggleFullScreen(nil) }
                } label: {
                    Image(systemName: "line.3.horizontal").frame(width: 26, height: 26)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            .padding(.trailing, 16)
        }
        .frame(height: 56)
        .background(Color.white)
        .overlay(alignment: .bottom) { Rectangle().fill(Color(white: 0.86)).frame(height: 1) }
        .foregroundStyle(.black)
    }

    private func chromeButton(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.custom("Arial", size: 13))
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Color(white: 0.95), in: .rect(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color(white: 0.8)))
        }
        .buttonStyle(.plain)
    }

    private func timeText(_ r: TimeInterval) -> String {
        if r <= 0 { return "Time is up" }
        if r < 60 { return "\(Int(r.rounded(.up))) seconds left" }
        let m = Int((r / 60).rounded(.up))
        return m == 1 ? "1 minute left" : "\(m) minutes left"
    }

    // MARK: 开考前

    private var intro: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Academic Writing").font(.custom("Arial", size: 28).bold())
                Text("Time: \(Int(test.timeLimit / 60)) minutes").font(.custom("Arial", size: 16))
                VStack(alignment: .leading, spacing: 6) {
                    Text("INSTRUCTIONS TO CANDIDATES").font(.custom("Arial", size: 14).bold())
                    bullet(test.tasks.count > 1 ? "Answer both parts." : "Answer the question.")
                    bullet("You can change your answers at any time during the test.")
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("INFORMATION FOR CANDIDATES").font(.custom("Arial", size: 14).bold())
                    bullet(test.tasks.count > 1 ? "There are 2 parts in this test." : "There is 1 part in this test.")
                    if test.tasks.count > 1 { bullet("Part 2 contributes twice as much as Part 1 to the writing score.") }
                    bullet("The test clock will show you when there are 10 minutes and 5 minutes remaining.")
                }
                if let r = resume {
                    Text("上次写到 \(WritingTest.count(r.text)) 词。")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Toggle("开考时进入全屏", isOn: $fullScreen).toggleStyle(.checkbox).font(.callout)
                HStack(spacing: 12) {
                    startButton(resume == nil ? "Start test" : "重新开始", primary: true) { begin(resume: false) }
                    if resume != nil {
                        startButton(pastDone ? "接着改上次的作文" : "接着上次写", primary: false) { begin(resume: true) }
                    }
                    if pastDone, let r = resume {
                        startButton("看上次的作文和批改", primary: false) {
                            test.tasks[0].text = r.text
                            test.tasks[0].seconds = r.seconds
                            withAnimation(.smooth) { test.phase = .review }
                        }
                    }
                }
            }
            .foregroundStyle(.black)
            .frame(maxWidth: 640, alignment: .leading)
            .padding(.vertical, 50)
            .frame(maxWidth: .infinity)
        }
    }

    private func bullet(_ s: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) { Text("•"); Text(s) }.font(.custom("Arial", size: 14))
    }

    private func startButton(_ title: String, primary: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.custom("Arial", size: 15).bold())
                .foregroundStyle(primary ? .white : blue)
                .padding(.horizontal, 26).padding(.vertical, 10)
                .background(primary ? blue : Color.white, in: .rect(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(blue))
        }
        .buttonStyle(.plain)
    }

    // MARK: 作答区

    private var answering: some View {
        let i = test.current
        let task = test.tasks[i]
        return VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Part \(i + 1)").font(.custom("Arial", size: fontSize + 1).bold())
                Text("You should spend about \(task.isTask1 ? 20 : 40) minutes on this task. Write at least \(task.minWords) words.")
                    .font(.custom("Arial", size: fontSize))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(Color(red: 0.945, green: 0.949, blue: 0.957), in: .rect(cornerRadius: 3))
            .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color(red: 0.87, green: 0.89, blue: 0.9)))
            .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 8)
            .foregroundStyle(.black)
            HSplitView {
                promptPane(task)
                    .frame(minWidth: 360, idealWidth: 620)
                editorPane(i)
                    .frame(minWidth: 380, idealWidth: 620)
            }
            .overlay(alignment: .top) { Rectangle().fill(Color(white: 0.89)).frame(height: 1) }
        }
        .id(i)
    }

    private func promptPane(_ task: WritingTest.Essay) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let p = task.doc?.parts.first {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(p.promptSentences, id: \.self) { s in
                            Text(s).font(.custom("Arial", size: fontSize)).textSelection(.enabled)
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(Rectangle().stroke(Color(white: 0.55)))
                    ForEach(p.imageURLs, id: \.self) { url in
                        AsyncImage(url: url) { img in img.resizable().scaledToFit() } placeholder: {
                            Rectangle().fill(Color(white: 0.95)).frame(height: 240).overlay(ProgressView())
                        }
                    }
                    ForEach(p.supplements, id: \.self) { s in
                        Text(HTMLText.attributed(s)).font(.custom("Arial", size: fontSize))
                    }
                } else {
                    Text("这道题还没有同步下来。").font(.custom("Arial", size: fontSize)).foregroundStyle(.secondary)
                }
            }
            .foregroundStyle(.black)
            .padding(24)
        }
        .background(Color.white)
    }

    private func editorPane(_ i: Int) -> some View {
        VStack(alignment: .trailing, spacing: 8) {
            ExamTextEditor(text: Binding(get: { test.tasks[i].text }, set: { test.tasks[i].text = $0; autosave() }),
                           fontSize: fontSize, editable: test.phase == .answering && !test.hidden)
                .overlay(Rectangle().stroke(Color(white: 0.55)))
            Text("Word count: \(test.tasks[i].words)")
                .font(.custom("Arial", size: fontSize))
                .monospacedDigit()
                .foregroundStyle(.black)
        }
        .padding(20)
        .background(Color.white)
    }

    private var hiddenCover: some View {
        ZStack {
            Color.white
            VStack(spacing: 14) {
                Image(systemName: "eye.slash").font(.system(size: 34)).foregroundStyle(.secondary)
                Text("屏幕内容已隐藏，计时仍在继续").font(.custom("Arial", size: 15))
                Button("Show") { test.hidden = false }.controlSize(.large)
            }
            .foregroundStyle(.black)
        }
    }

    // MARK: 底部导航

    private var footer: some View {
        HStack(spacing: 12) {
            ForEach(test.tasks.indices, id: \.self) { i in
                let on = i == test.current
                Button { test.current = i } label: {
                    HStack(spacing: 8) {
                        Text("Part \(i + 1)").font(.custom("Arial", size: 14).bold())
                        Text("\(test.tasks[i].words) words").font(.custom("Arial", size: 13)).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(on ? Color(red: 0.9, green: 0.94, blue: 0.99) : Color(white: 0.95), in: .rect(cornerRadius: 4))
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(on ? blue : Color(white: 0.8), lineWidth: on ? 2 : 1))
                }
                .buttonStyle(.plain)
            }
            Spacer()
            if test.tasks.count > 1 {
                navButton("arrow.left") { test.current = max(0, test.current - 1) }
                navButton("arrow.right") { test.current = min(test.tasks.count - 1, test.current + 1) }
            }
            Button { showSubmit = true } label: {
                Image(systemName: "checkmark")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 36)
                    .background(blue, in: .rect(cornerRadius: 4))
            }
            .buttonStyle(.plain)
            .help("提交作文")
        }
        .padding(.horizontal, 16)
        .frame(height: 62)
        .background(Color.white)
        .overlay(alignment: .top) { Rectangle().fill(Color(white: 0.86)).frame(height: 1) }
        .foregroundStyle(.black)
    }

    private func navButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 40, height: 36)
                .background(Color(white: 0.2), in: .rect(cornerRadius: 4))
                .foregroundStyle(.white)
        }
        .buttonStyle(.plain)
    }

    // MARK: 流程

    private func begin(resume useResume: Bool) {
        if useResume, let r = resume, !test.tasks.isEmpty {
            test.tasks[0].text = r.text
            test.tasks[0].seconds = r.seconds
        }
        if fullScreen, let w = NSApp.keyWindow, !w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil) }
        test.startedAt = Date()
        test.phase = .answering
    }

    private func tickLoop() async {
        while !Task.isCancelled && test.phase == .answering {
            try? await Task.sleep(for: .seconds(1))
            guard test.phase == .answering else { break }
            test.tasks[test.current].seconds += 1
            if Date().timeIntervalSince(lastSave) > 10 { saveAll(done: false) }
            if test.remaining() <= 0 && !test.timeUpHandled {
                test.timeUpHandled = true
                if test.isMock { submit() } else { showTimeUp = true }
            }
        }
    }

    private func autosave() {
        if Date().timeIntervalSince(lastSave) > 3 { saveAll(done: false) }
    }

    private func saveAll(done: Bool) {
        lastSave = Date()
        for t in test.tasks where !t.text.isEmpty || done {
            app.study.saveDraft(t.id, text: t.text, seconds: t.seconds, done: done)
        }
    }

    private func submit() {
        guard test.phase != .review else { return }
        test.finishedAt = Date()
        test.hidden = false
        saveAll(done: true)
        if test.isMock, let s = test.startedAt, let f = test.finishedAt {
            app.study.saveMock(MockRecord(id: test.id, kind: "writing", unitIds: test.tasks.map(\.id), startedAt: s, finishedAt: f,
                                          correct: test.tasks.map(\.words).reduce(0, +), total: test.tasks.count, band: -1))
        }
        withAnimation(.smooth) { test.phase = .review }
        app.refresh()
    }
}

// MARK: - 交卷后

struct WritingReviewView: View {
    let test: WritingTest
    @Environment(AppModel.self) private var app
    @State private var graders: [String: WritingGrader] = [:]
    private let tint = Color.channel("writing")

    /// 每篇当前版本的估分；整套模考按 Task 2 占两份合成写作分
    private var estimatedBand: Double? {
        var t1: Double?, t2: Double?
        for t in test.tasks {
            guard let g = graders[t.id], g.isCurrent(for: t.text), let o = g.review?.scores?.overall else { return nil }
            if t.isTask1 { t1 = o } else { t2 = o }
        }
        return WritingScores.band(task1: t1, task2: t2)
    }

    private var ungraded: [WritingTest.Essay] {
        test.tasks.filter { t in
            !t.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !(graders[t.id]?.isCurrent(for: t.text) ?? false) && !(graders[t.id]?.busy ?? false)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 16) {
                    Image(systemName: "checkmark.seal.fill").font(.system(size: 34)).foregroundStyle(tint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(test.isMock ? "写作模考完成" : "作文已提交").font(.system(size: 28, weight: .bold, design: .rounded))
                        if let s = test.startedAt, let f = test.finishedAt {
                            Text("用时 \(f.timeIntervalSince(s).mmss) · 限时 \(Int(test.timeLimit / 60)) 分钟")
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if let b = estimatedBand {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(test.tasks.count > 1 ? "写作估分" : "估分").font(.caption).foregroundStyle(.secondary)
                            Text(Band.text(b)).font(.system(size: 26, weight: .bold, design: .rounded)).foregroundStyle(tint)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .glassEffect(.regular, in: .capsule)
                        .help(test.tasks.count > 1 ? "Task 1 和 Task 2 的估分按 1:2 合成" : "Claude 按四项评分标准给的估分")
                    }
                    if test.tasks.count > 1 && ungraded.count > 1 {
                        Button { ungraded.forEach(grade) } label: { Label("两篇一起批改", systemImage: "sparkles") }
                            .buttonStyle(.glassProminent)
                            .tint(tint)
                            .controlSize(.large)
                    }
                    Button {
                        withAnimation(.smooth) {
                            if test.startedAt == nil { test.startedAt = Date() }
                            test.finishedAt = nil
                            test.phase = .answering
                        }
                    } label: { Label("继续修改", systemImage: "pencil") }
                        .buttonStyle(.glass)
                        .controlSize(.large)
                }
                ForEach(test.tasks) { t in
                    essayCard(t)
                    if let g = graders[t.id] {
                        WritingFeedbackCard(grader: g, essay: t, tint: tint) { grade(t) }
                    }
                }
            }
            .padding(28)
            .frame(maxWidth: 980)
            .frame(maxWidth: .infinity)
        }
        .background(AmbientBackground(tint: tint))
        .navigationTitle(test.isMock ? "写作模考" : (test.tasks.first?.title ?? "写作"))
        .task {
            for t in test.tasks where graders[t.id] == nil {
                graders[t.id] = WritingGrader(unitId: t.id, isTask1: t.isTask1, store: app.study)
            }
            // 调试用：启动参数 -writingGrade YES，打开后把没批改的作文都交给 Claude
            if UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["writingGrade"] != nil {
                ungraded.forEach(grade)
            }
        }
        .onChange(of: estimatedBand) { _, b in
            if test.isMock, let b { app.study.setMockBand(test.id, band: b); app.refresh() }
        }
        .onDisappear { graders.values.forEach { $0.stop() } }
    }

    private func grade(_ t: WritingTest.Essay) {
        graders[t.id]?.grade(essay: t.text, doc: t.doc, seconds: t.seconds) { app.refresh() }
    }

    private func essayCard(_ t: WritingTest.Essay) -> some View {
        let enough = t.words >= t.minWords
        return GlassCard(tint: tint) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Pill(text: t.isTask1 ? "Task 1" : "Task 2", color: tint)
                    Text(t.title).font(.headline).lineLimit(1)
                    Spacer()
                    Label("\(t.words) 词", systemImage: enough ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(enough ? Color.correct : Color.wrong)
                        .monospacedDigit()
                        .help(enough ? "达到最低词数" : "少于 \(t.minWords) 词，真实考试会扣 Task Achievement / Response 分")
                    Label(Double(t.seconds).mmss, systemImage: "timer").foregroundStyle(.secondary).monospacedDigit()
                }
                Text(t.text.isEmpty ? "（没有写）" : t.text)
                    .font(.system(size: 15, design: .serif))
                    .lineSpacing(5)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .background(.background.opacity(0.7), in: .rect(cornerRadius: 14))
            }
        }
    }
}

// MARK: - 纯文本编辑器：关闭拼写检查、自动更正、联想和替换，和考场一致

struct ExamTextEditor: NSViewRepresentable {
    @Binding var text: String
    var fontSize: CGFloat
    var editable: Bool

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let sv = NSTextView.scrollableTextView()
        sv.drawsBackground = true
        sv.backgroundColor = .white
        guard let tv = sv.documentView as? NSTextView else { return sv }
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.isContinuousSpellCheckingEnabled = false
        tv.isGrammarCheckingEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextCompletionEnabled = false
        tv.isAutomaticDataDetectionEnabled = false
        tv.isAutomaticLinkDetectionEnabled = false
        tv.smartInsertDeleteEnabled = false
        tv.inlinePredictionType = .no
        tv.writingToolsBehavior = .none
        tv.backgroundColor = .white
        tv.textColor = .black
        tv.insertionPointColor = .black
        tv.textContainerInset = NSSize(width: 10, height: 12)
        tv.font = NSFont(name: "Arial", size: fontSize) ?? .systemFont(ofSize: fontSize)
        tv.string = text
        tv.delegate = context.coordinator
        DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) }
        return sv
    }

    func updateNSView(_ sv: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = sv.documentView as? NSTextView else { return }
        if tv.string != text { tv.string = text }
        let f = NSFont(name: "Arial", size: fontSize) ?? .systemFont(ofSize: fontSize)
        if tv.font != f { tv.font = f }
        tv.isEditable = editable
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ExamTextEditor
        init(_ p: ExamTextEditor) { parent = p }
        func textDidChange(_ n: Notification) {
            guard let tv = n.object as? NSTextView else { return }
            parent.text = tv.string
        }
    }
}
