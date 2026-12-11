import AVFoundation
import AppKit
import SwiftUI

/// 机考仿真作答界面：白底顶栏（剩余时间、音量、帮助、隐藏、显示设置）、作答页、底部题号导航。
struct CDTestView: View {
    let test: TestSession
    @Environment(AppModel.self) private var app
    @State private var audio = AudioController()
    @AppStorage("cdTextSize") private var textSize = "m"
    @AppStorage("cdTheme") private var theme = "bw"
    @AppStorage("listeningStrict") private var strict = true
    @AppStorage("cdFullScreen") private var fullScreen = false
    @AppStorage("candidateID") private var candidateID = "0000 0000 0000"
    @State private var showSubmit = false
    @State private var showTimeUp = false
    @State private var showHelp = false
    @State private var showVolume = false
    @State private var flash = false
    @State private var warned: Set<Int> = []
    @State private var preparing = false
    @State private var prepared = 0
    @State private var prepareFailed = false

    private var prefs: CDPrefs { CDPrefs(size: textSize, theme: theme) }
    /// 和页面一致的配色：白底黑字 / 黑底白字 / 黑底黄字
    private var bg: Color { theme == "bw" ? .white : .black }
    private var fg: Color { theme == "yb" ? Color(red: 1, green: 0.92, blue: 0.2) : (theme == "wb" ? .white : .black) }
    private var chip: Color { theme == "bw" ? Color(white: 0.95) : Color(white: 0.16) }
    private var rule: Color { theme == "bw" ? Color(white: 0.86) : Color(white: 0.3) }
    private var moduleName: String { test.isListening ? "Listening" : "Academic Reading" }
    private var windowTitle: String {
        if test.isMock { return test.isListening ? "听力模考" : "阅读模考" }
        return test.parts.first.map { $0.summary?.title ?? $0.unit.title } ?? "做题"
    }

    /// 作答中右键收词：原文里的词记下所在句子，题目里的词记下题号和题干
    private func captureVocab(_ p: CDVocabPick) {
        guard test.parts.indices.contains(p.part) else { return }
        let s = test.parts[p.part]
        var c = VocabCapture(text: p.text, sentence: nil)
        c.unitId = s.unit.id
        c.channel = s.unit.channel
        c.title = s.summary?.title ?? s.unit.title
        c.part = s.summary?.partNo ?? s.unit.parts.first?.partNum ?? ""
        if p.segment >= 0, let doc = s.document, doc.segments.indices.contains(p.segment) {
            var pos = 0
            let sentences = doc.segments[p.segment].sentences
            var hit = sentences.last
            for sen in sentences {
                let end = pos + (sen.text as NSString).length
                if p.offset < end { hit = sen; break }
                pos = end + 1
            }
            c.sentence = hit?.text
            c.sentenceIndex = hit?.index ?? -1
            c.kind = .text
        } else {
            c.sentence = p.context.isEmpty ? nil : p.context
            c.qNumber = p.qNumber
            c.kind = .question
        }
        app.captureVocab(c, announce: false)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if test.phase == .checking { checkingStrip }
            ZStack {
                if test.phase == .intro {
                    intro
                } else {
                    CDWebView(test: test, prefs: prefs, onVocab: captureVocab)
                    if test.hidden { hiddenCover }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if test.phase != .intro { footer }
        }
        .background(bg)
        .environment(\.colorScheme, theme == "bw" ? .light : .dark)
        .navigationTitle(windowTitle)
        .ignoresSafeArea(.container, edges: .top)
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .task(id: test.phase) { await tickLoop() }
        .task {
            await prepareAudio()
            // 截图和调试用：启动参数 -cdAutoStart YES 直接开考
            let args = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
            if args["cdAutoStart"] != nil, test.phase == .intro {
                begin()
                if let s = args["cdAutoSubmit"] as? String, let secs = Double(s) {
                    try? await Task.sleep(for: .seconds(secs))
                    submit()
                }
            }
        }
        .onDisappear { audio.stop() }
        .alert("提交答案？", isPresented: $showSubmit) {
            Button("提交") { submit() }
            Button("继续作答", role: .cancel) {}
        } message: {
            let left = test.total - test.answeredCount
            Text("已答 \(test.answeredCount)/\(test.total) 题" + (left > 0 ? "，还有 \(left) 题没答" : "")
                 + (test.flags.isEmpty ? "" : "，\(test.flags.count) 题标记待查") + "。提交后进入复盘。")
        }
        .alert("时间到", isPresented: $showTimeUp) {
            Button("交卷") { submit() }
            Button("继续作答（超时）", role: .cancel) {}
        } message: {
            Text("规定时间已经用完。真实考试会自动收卷，练习时可以选择继续把题做完。")
        }
    }

    // MARK: 顶栏

    private var header: some View {
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 1) {
                Text(moduleName).font(.custom("Arial", size: 14).bold())
                Text("Test taker  \(candidateID)").font(.custom("Arial", size: 11)).foregroundStyle(.secondary)
            }
            .padding(.leading, 84)
            Spacer()
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                timerLabel(now: ctx.date)
            }
            Spacer()
            HStack(spacing: 6) {
                if test.isListening && test.phase != .intro {
                    if !strict {
                        headerButton(audio.isPlaying ? "Pause" : "Play", symbol: audio.isPlaying ? "pause.fill" : "play.fill") { audio.toggle() }
                    }
                    Button { showVolume.toggle() } label: {
                        Image(systemName: audio.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill").frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)
                    .help("音量")
                    .popover(isPresented: $showVolume, arrowEdge: .bottom) {
                        HStack {
                            Image(systemName: "speaker.fill")
                            Slider(value: Binding(get: { Double(audio.volume) }, set: { audio.volume = Float($0) }), in: 0...1)
                                .frame(width: 160)
                            Image(systemName: "speaker.wave.3.fill")
                        }
                        .padding(14)
                    }
                }
                headerButton("Help", symbol: "questionmark.circle") { showHelp.toggle() }
                    .popover(isPresented: $showHelp, arrowEdge: .bottom) { helpPanel }
                if test.phase != .intro {
                    headerButton(test.hidden ? "Show" : "Hide", symbol: test.hidden ? "eye" : "eye.slash") {
                        test.hidden.toggle()
                    }
                }
                Menu {
                    Picker("Text size", selection: $textSize) {
                        Text("Standard").tag("m"); Text("Large").tag("l"); Text("Extra large").tag("xl")
                    }
                    Picker("Colours", selection: $theme) {
                        Text("Black on white").tag("bw"); Text("White on black").tag("wb"); Text("Yellow on black").tag("yb")
                    }
                    Divider()
                    Button("切换全屏") { NSApp.keyWindow?.toggleFullScreen(nil) }
                } label: {
                    Image(systemName: "line.3.horizontal").frame(width: 26, height: 26)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("字号和配色")
            }
            .padding(.trailing, 16)
        }
        .frame(height: 56)
        .background(bg)
        .overlay(alignment: .bottom) { Rectangle().fill(rule).frame(height: 1) }
        .foregroundStyle(fg)
    }

    private func headerButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.custom("Arial", size: 13))
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(chip, in: .rect(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(rule))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private func timerLabel(now: Date) -> some View {
        let r = remaining(now: now)
        let danger = r.isFinite && r <= 5 * 60
        HStack(spacing: 6) {
            Image(systemName: "clock")
            Text(timeText(r, now: now))
                .font(.custom("Arial", size: 14).bold())
                .monospacedDigit()
        }
        .foregroundStyle(danger ? Color(red: 0.8, green: 0.1, blue: 0.1) : fg)
        .opacity(flash ? 0.25 : 1)
        .animation(.easeInOut(duration: 0.4).repeatCount(5, autoreverses: true), value: flash)
    }

    private func remaining(now: Date) -> TimeInterval {
        switch test.phase {
        case .intro:
            return test.isListening ? test.audioDurations.reduce(0, +) + 120 : test.timeLimit
        case .checking:
            return test.remaining(now: now)
        case .answering where test.isListening:
            let i = test.playingPart
            guard test.audioDurations.count == test.parts.count else { return .infinity }
            let rest = test.audioDurations.dropFirst(i + 1).reduce(0, +)
            let cur = max(0, (audio.duration > 0 ? audio.duration : test.audioDurations[i]) - audio.currentTime)
            return rest + cur + 120
        default:
            return test.remaining(now: now)
        }
    }

    private func timeText(_ r: TimeInterval, now: Date) -> String {
        if test.phase == .review { return "Finished" }
        guard r.isFinite else { return test.isListening ? "Part \(test.playingPart + 1) playing" : "" }
        if r <= 0 { return "Time is up" }
        if r < 60 { return "\(Int(r.rounded(.up))) seconds left" }
        let m = Int((r / 60).rounded(.up))
        return m == 1 ? "1 minute left" : "\(m) minutes left"
    }

    private var checkingStrip: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle")
            Text("录音已经全部播完。你有 2 分钟检查答案，时间到会自动提交。")
        }
        .font(.custom("Arial", size: 13))
        .foregroundStyle(fg)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 7)
        .background(Color(red: 1, green: 0.96, blue: 0.8))
    }

    private var hiddenCover: some View {
        ZStack {
            bg
            VStack(spacing: 14) {
                Image(systemName: "eye.slash").font(.system(size: 34)).foregroundStyle(.secondary)
                Text("屏幕内容已隐藏，计时仍在继续").font(.custom("Arial", size: 15))
                Button("Show") { test.hidden = false }
                    .controlSize(.large)
            }
            .foregroundStyle(fg)
        }
    }

    private var helpPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("作答帮助").font(.headline)
            Group {
                Label("选中原文或题目里的文字后右键：Highlight 高亮、Notes 写笔记；右键高亮处可以 Clear", systemImage: "highlighter")
                Label("配对题把选项拖进空格，也可以先点选项再点空格；拖回选项区或点 ✕ 可以移除", systemImage: "hand.draw")
                Label("点题目旁的 ⚑ 或底部的 Review 标记待查，底部题号会显示标记", systemImage: "flag")
                Label("底部点题号跳题；⌥⌘← / ⌥⌘→ 上一题、下一题", systemImage: "arrow.left.arrow.right")
                Label("填空框按 Enter 或 Tab 跳到下一空", systemImage: "return")
                Label(test.isListening ? "录音只播放一遍，播完后有 2 分钟检查时间" : "中间的分隔条可以拖动，调整原文和题目的宽度", systemImage: test.isListening ? "ear" : "rectangle.split.2x1")
            }
            .font(.callout)
        }
        .padding(16)
        .frame(width: 420)
    }

    // MARK: 开考前说明

    private var intro: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(moduleName).font(.custom("Arial", size: 28).bold())
                Text("Time: " + introTime).font(.custom("Arial", size: 16))
                VStack(alignment: .leading, spacing: 6) {
                    Text("INSTRUCTIONS TO CANDIDATES").font(.custom("Arial", size: 14).bold())
                    bullet("Answer all the questions.")
                    bullet("You can change your answers at any time during the test.")
                    if test.isListening { bullet("You will hear each part once only.") }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("INFORMATION FOR CANDIDATES").font(.custom("Arial", size: 14).bold())
                    bullet("There are \(test.total) questions in this test.")
                    bullet("Each question carries one mark.")
                    bullet("There \(test.parts.count == 1 ? "is 1 part" : "are \(test.parts.count) parts") to the test.")
                    if test.isListening {
                        bullet("After the recording ends you have 2 minutes to check your answers.")
                    } else {
                        bullet("The clock will show you when there are 10 minutes and 5 minutes remaining.")
                    }
                }
                if test.isListening {
                    HStack(spacing: 8) {
                        if preparing { ProgressView().controlSize(.small) }
                        Text(prepareFailed ? "部分录音没能提前下载，开始后会边播边下载。"
                             : preparing ? "正在准备录音 \(prepared)/\(test.parts.count)…" : "录音已准备好。")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                Toggle("开考时进入全屏", isOn: $fullScreen).toggleStyle(.checkbox).font(.callout)
                if test.isListening {
                    Toggle("严格模式：录音只放一遍，不能暂停", isOn: $strict).toggleStyle(.checkbox).font(.callout)
                }
                Button {
                    begin()
                } label: {
                    Text("Start test").font(.custom("Arial", size: 15).bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 26).padding(.vertical, 10)
                        .background(Color(red: 0.17, green: 0.42, blue: 0.69).opacity(test.isListening && preparing ? 0.45 : 1),
                                    in: .rect(cornerRadius: 4))
                }
                .buttonStyle(.plain)
                .disabled(test.isListening && preparing)
                .keyboardShortcut(.defaultAction)
            }
            .foregroundStyle(fg)
            .frame(maxWidth: 640, alignment: .leading)
            .padding(.vertical, 50)
            .frame(maxWidth: .infinity)
        }
    }

    private var introTime: String {
        if test.isListening { return test.isMock ? "approximately 30 minutes" : "about \(Int(((test.audioDurations.reduce(0, +) + 120) / 60).rounded(.up))) minutes" }
        return test.isMock ? "1 hour" : "\(Int(test.timeLimit / 60)) minutes"
    }

    private func bullet(_ s: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("•")
            Text(s)
        }
        .font(.custom("Arial", size: 14))
    }

    // MARK: 底部题号导航

    private var footer: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(test.parts.indices, id: \.self) { i in partNav(i) }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            HStack(spacing: 8) {
                if let q = test.currentQ {
                    Button { test.toggleFlag(q) } label: {
                        Label("Review", systemImage: test.flags.contains(q) ? "flag.fill" : "flag")
                            .font(.custom("Arial", size: 13))
                            .foregroundStyle(test.flags.contains(q) ? Color(red: 0.78, green: 0.16, blue: 0.16) : fg)
                    }
                    .buttonStyle(.plain)
                    .help("标记当前题待查")
                }
                navButton("arrow.left") { test.move(-1) }
                    .keyboardShortcut(.leftArrow, modifiers: [.option, .command])
                navButton("arrow.right") { test.move(1) }
                    .keyboardShortcut(.rightArrow, modifiers: [.option, .command])
                Button { showSubmit = true } label: {
                    Image(systemName: "checkmark")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 36)
                        .background(Color(red: 0.17, green: 0.42, blue: 0.69), in: .rect(cornerRadius: 4))
                }
                .buttonStyle(.plain)
                .help("提交答案")
                .disabled(test.phase == .review)
            }
            .padding(.trailing, 16)
        }
        .frame(height: 62)
        .background(bg)
        .overlay(alignment: .top) { Rectangle().fill(rule).frame(height: 1) }
        .foregroundStyle(fg)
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

    private func partLabel(_ i: Int) -> String {
        if !test.isMock, let p = test.parts[i].summary?.partNo, !p.isEmpty { return p }
        return "Part \(i + 1)"
    }

    @ViewBuilder private func partNav(_ i: Int) -> some View {
        let nums = test.parts[i].unit.questionNumbers
        if i == test.currentPart {
            HStack(spacing: 6) {
                Text(partLabel(i)).font(.custom("Arial", size: 14).bold()).padding(.trailing, 4)
                ForEach(nums, id: \.self) { q in numberButton(q) }
            }
        } else {
            Button { test.showPart(i) } label: {
                HStack(spacing: 8) {
                    Text(partLabel(i)).font(.custom("Arial", size: 14).bold())
                    Text("\(test.answeredCount(part: i)) of \(nums.count)").font(.custom("Arial", size: 13)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(chip, in: .rect(cornerRadius: 4))
            }
            .buttonStyle(.plain)
        }
    }

    private func numberButton(_ q: String) -> some View {
        let answered = test.isAnswered(q)
        let isCurrent = test.currentQ == q
        let flagged = test.flags.contains(q)
        return Button { test.navigate(to: q) } label: {
            Text(q)
                .font(.custom("Arial", size: 13))
                .frame(minWidth: 28, minHeight: 28)
                .padding(.horizontal, 2)
                .background(isCurrent ? (theme == "bw" ? Color(red: 0.9, green: 0.94, blue: 0.99) : Color(white: 0.25)) : Color.clear, in: .rect(cornerRadius: 3))
                .overlay(RoundedRectangle(cornerRadius: 3).stroke(isCurrent ? Color(red: 0.17, green: 0.42, blue: 0.69) : rule,
                                                                  lineWidth: isCurrent ? 2 : 1))
                .overlay(alignment: .top) {
                    // 已作答：题号上方一条线
                    if answered { Rectangle().fill(fg).frame(height: 3).padding(.horizontal, 4).offset(y: -5) }
                }
                .overlay(alignment: .topTrailing) {
                    if flagged {
                        Image(systemName: "flag.fill").font(.system(size: 8)).foregroundStyle(Color(red: 0.78, green: 0.16, blue: 0.16))
                            .offset(x: 3, y: -3)
                    }
                }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(flagged ? "取消标记" : "标记待查") { test.toggleFlag(q) }
        }
    }

    // MARK: 流程

    private func begin() {
        if fullScreen, let w = NSApp.keyWindow, !w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil) }
        test.start()
        test.showPart(0)
        if test.isListening { Task { await playPart(0) } }
    }

    private func prepareAudio() async {
        guard test.isListening, test.audioDurations.isEmpty else { return }
        preparing = true
        var durations: [Double] = []
        for s in test.parts {
            guard let p = s.unit.parts.first, let url = p.audioURL else { durations.append(0); continue }
            let ok = await AudioController.prefetch(url, cacheKey: p.id)
            if !ok { prepareFailed = true }
            let asset = AVURLAsset(url: ok ? AudioController.localURL(p.id) : url)
            let d = (try? await asset.load(.duration))?.seconds ?? 0
            durations.append(d.isFinite ? d : 0)
            prepared += 1
        }
        test.audioDurations = durations
        preparing = false
    }

    private func playPart(_ i: Int) async {
        guard test.phase == .answering, test.parts.indices.contains(i) else { return }
        test.playingPart = i
        guard let p = test.parts[i].unit.parts.first, let url = p.audioURL else { await afterPart(i); return }
        audio.load(remote: url, cacheKey: p.id)
        audio.onEnded = { Task { await afterPart(i) } }
        _ = await audio.waitUntilReady()
        if i > 0 { test.showPart(i) }
        guard test.phase == .answering else { return }
        audio.play()
    }

    private func afterPart(_ i: Int) async {
        if i + 1 < test.parts.count {
            try? await Task.sleep(for: .seconds(3))
            await playPart(i + 1)
        } else {
            test.beginChecking()
        }
    }

    private func tickLoop() async {
        while !Task.isCancelled {
            tick()
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    private func tick() {
        let now = Date()
        switch test.phase {
        case .answering where !test.isListening:
            let r = test.remaining(now: now)
            for m in [10, 5] where r <= Double(m * 60) && r > Double(m * 60 - 5) && !warned.contains(m) {
                warned.insert(m)
                flash.toggle()
            }
            if r <= 0 && !test.timeUpHandled {
                test.timeUpHandled = true
                if test.isMock { submit() } else { showTimeUp = true }
            }
        case .checking:
            if test.remaining(now: now) <= 0 { submit() }
        default:
            break
        }
    }

    private func submit() {
        guard test.phase != .review else { return }
        audio.stop()
        test.hidden = false
        withAnimation(.smooth) { test.submit(store: app.study) }
        app.refresh()
    }
}
