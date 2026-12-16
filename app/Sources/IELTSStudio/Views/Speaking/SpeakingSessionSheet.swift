import SwiftUI

/// 实时对话窗口：考官、题卡和计时、字幕；结束后在同一个窗口里批改
struct SpeakingSessionSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("speakingCaptions") private var captions = true
    @State private var session: LiveSpeakingSession
    @State private var recordId: Int64?
    @State private var record: SpeakingRecord?
    @State private var grading = false
    @State private var gradeError: String?
    @State private var confirmQuit = false

    init(launch: SpeakingLaunch) {
        _session = State(initialValue: LiveSpeakingSession(mode: launch.mode, topics: launch.topics))
    }

    var body: some View {
        Group {
            if let record, record.report != nil {
                SpeakingRecordContent(record: record, onRegrade: nil, onRetry: retry)
            } else if session.phase == .ended || recordId != nil {
                gradingView
            } else {
                liveView
            }
        }
        .frame(width: 940, height: 680)
        .onAppear {
            session.onFinished = { save() }
            session.start()
        }
        .onDisappear { if session.phase == .live || session.phase == .connecting { session.abandon() } }
        .confirmationDialog("放弃这次练习？", isPresented: $confirmQuit) {
            Button("放弃，不保存", role: .destructive) { session.abandon(); dismiss() }
            Button("结束并批改") { session.finish() }
        } message: {
            Text("放弃会删掉这次的录音和对话。")
        }
    }

    // MARK: 对话中

    private var liveView: some View {
        VStack(spacing: 0) {
            topBar
                .padding(.horizontal, 22).padding(.vertical, 14)
            Divider().opacity(0.4)
            HStack(spacing: 0) {
                stage.frame(maxWidth: .infinity, maxHeight: .infinity)
                if captions {
                    Divider().opacity(0.4)
                    transcript.frame(width: 360)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            Divider().opacity(0.4)
            bottomBar
                .padding(.horizontal, 22).padding(.vertical, 12)
        }
        .background(AmbientBackground(tint: .speaking))
        .animation(.snappy(duration: 0.28), value: captions)
    }

    private var topBar: some View {
        HStack(spacing: 14) {
            Image(systemName: session.mode.symbol)
                .font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(Color.speaking.gradient, in: .rect(cornerRadius: 9))
            Text(session.mode.title).font(.title3.bold())
            if session.mode.isExam {
                HStack(spacing: 6) {
                    ForEach(1...3, id: \.self) { p in
                        Text("Part \(p)")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .foregroundStyle(p == session.part ? Color.white : .secondary)
                            .background(p == session.part ? AnyShapeStyle(Color.speaking.gradient) : AnyShapeStyle(.clear), in: .capsule)
                    }
                }
                .padding(3)
                .glassEffect(.regular, in: .capsule)
                .animation(.snappy(duration: 0.3), value: session.part)
            }
            Spacer()
            Text(clock(session.elapsed))
                .font(.system(.title3, design: .rounded).monospacedDigit())
                .foregroundStyle(.secondary)
                .contentTransition(.numericText())
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Button { confirmQuit = true } label: { Label("放弃", systemImage: "xmark") }
                        .buttonStyle(.glass)
                    Button { session.finish() } label: { Label("结束并批改", systemImage: "checkmark") }
                        .buttonStyle(.glassProminent)
                        .disabled(session.phase != .live)
                }
            }
            .controlSize(.large)
        }
    }

    private var stage: some View {
        VStack(spacing: 22) {
            Spacer(minLength: 0)
            ExaminerOrb(level: session.outputLevel, speaking: session.examinerSpeaking, reduceMotion: reduceMotion)
                .frame(width: 170, height: 170)
            Text(status).font(.title3.weight(.medium))
                .foregroundStyle(statusColor)
                .contentTransition(.opacity)
                .animation(.snappy(duration: 0.2), value: status)
            if case .failed(let msg) = session.phase {
                VStack(spacing: 12) {
                    Text(msg).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .frame(maxWidth: 440)
                    HStack {
                        SettingsLink { Text("打开设置") }.buttonStyle(.glass)
                        Button("关闭") { dismiss() }.buttonStyle(.glassProminent)
                    }
                }
            }
            if let card = session.cueCard, session.part == 2 {
                CueCardView(card: card, prep: session.prepRemaining, talk: session.talkRemaining) {
                    session.skipPreparation()
                }
                .frame(maxWidth: 460)
                .transition(.scale(scale: 0.96).combined(with: .opacity))
            }
            Spacer(minLength: 0)
        }
        .padding(28)
        .animation(.smooth(duration: 0.35), value: session.cueCard)
    }

    private var status: String {
        switch session.phase {
        case .idle, .connecting: return "正在连接考官…"
        case .failed: return "没能开始"
        case .ended: return "已结束"
        case .live:
            if let n = session.notice { return n }
            if session.examinerEnded { return "考试结束" }
            if session.prepRemaining != nil { return "准备时间，可以记笔记" }
            if session.examinerSpeaking { return session.mode.isExam ? "考官在说" : "外教在说" }
            if session.talkRemaining != nil { return "请开始陈述" }
            return "请回答"
        }
    }

    private var statusColor: Color {
        if case .failed = session.phase { return .orange }
        return session.examinerSpeaking ? .primary : Color.speaking
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(session.turns) { t in TurnBubble(turn: t).id(t.id) }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(18)
            }
            .defaultScrollAnchor(.bottom)
            .onChange(of: session.turns.last?.text) { _, _ in
                proxy.scrollTo("bottom", anchor: .bottom)
            }
            .overlay {
                if session.turns.isEmpty {
                    Text("双方说的话会显示在这里").font(.callout).foregroundStyle(.tertiary)
                }
            }
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 14) {
            Image(systemName: "mic.fill").foregroundStyle(Color.speaking)
            MicMeter(level: session.inputLevel).frame(width: 160, height: 8)
            Text(session.echoCancel ? "已开启回声消除，外放也可以，随时可以打断考官" : "建议戴耳机；考官说话时暂停收音")
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
            Toggle("字幕", isOn: $captions).toggleStyle(.switch).controlSize(.small)
        }
    }

    // MARK: 保存与批改

    private func save() {
        guard recordId == nil else { return }
        let file = session.audioURL.lastPathComponent
        recordId = app.study.saveSpeakingSession(mode: session.mode, startedAt: session.startedAt,
                                                 duration: session.duration, turns: session.turns,
                                                 audioFile: file, liveModel: session.liveModel,
                                                 topicIds: session.topics.map(\.id))
        grade()
    }

    /// 批改完在同一个窗口里用同样的题再考一次
    private func retry() {
        let next = LiveSpeakingSession(mode: session.mode, topics: session.topics)
        next.onFinished = { save() }
        withAnimation(.smooth(duration: 0.3)) {
            record = nil
            recordId = nil
            gradeError = nil
            session = next
        }
        next.start()
    }

    private func grade() {
        guard let id = recordId, let r = app.study.speakingSession(id: id) else { return }
        grading = true
        gradeError = nil
        Task {
            do {
                let res = try await SpeakingGrader.grade(r)
                app.study.saveSpeakingGrade(id: id, graderModel: res.model, report: res.report, raw: res.raw, error: nil)
            } catch {
                gradeError = error.localizedDescription
                app.study.saveSpeakingGrade(id: id, graderModel: SpeakingSettings.graderModel ?? "", report: nil,
                                            raw: (error as? Gemini.Failure)?.raw ?? "", error: error.localizedDescription)
            }
            grading = false
            withAnimation(.smooth(duration: 0.35)) { record = app.study.speakingSession(id: id) }
        }
    }

    private var gradingView: some View {
        VStack(spacing: 18) {
            Spacer()
            if let gradeError {
                Image(systemName: "exclamationmark.triangle.fill").font(.largeTitle).foregroundStyle(.orange)
                Text("批改没有完成").font(.title3.bold())
                Text(gradeError).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 480)
                Text("录音和对话已经保存，可以稍后在练习记录里重新批改。").font(.callout).foregroundStyle(.secondary)
                HStack {
                    Button("关闭") { dismiss() }.buttonStyle(.glass)
                    Button("重试") { grade() }.buttonStyle(.glassProminent)
                }
            } else {
                ProgressView().controlSize(.large)
                Text("考官正在听你的录音、写批改…").font(.title3.weight(.medium))
                Text("通常需要半分钟到一分钟。").font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AmbientBackground(tint: .speaking))
    }

    private func clock(_ t: TimeInterval) -> String {
        String(format: "%d:%02d", Int(t) / 60, Int(t) % 60)
    }
}

// MARK: - 部件

/// 考官的“声音球”：说话时随音量起伏
struct ExaminerOrb: View {
    var level: Float
    var speaking: Bool
    var reduceMotion: Bool

    var body: some View {
        let amp = CGFloat(min(1, level * 6))
        ZStack {
            Circle()
                .fill(Color.speaking.opacity(0.16))
                .scaleEffect(reduceMotion ? 1 : 1 + amp * 0.28)
            Circle()
                .fill(Color.speaking.opacity(0.22))
                .padding(18)
                .scaleEffect(reduceMotion ? 1 : 1 + amp * 0.16)
            Circle()
                .fill(Color.speaking.gradient)
                .padding(40)
                .shadow(color: Color.speaking.opacity(0.4), radius: speaking ? 18 : 6)
            Image(systemName: "person.wave.2.fill")
                .font(.system(size: 34, weight: .medium))
                .foregroundStyle(.white)
                .symbolEffect(.variableColor.iterative, options: .repeating, isActive: speaking && !reduceMotion)
        }
        .animation(.easeOut(duration: 0.12), value: level)
        .animation(.smooth(duration: 0.3), value: speaking)
    }
}

struct MicMeter: View {
    var level: Float
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(Color.speaking.gradient)
                    .frame(width: max(4, g.size.width * CGFloat(min(1, level * 8))))
            }
        }
        .animation(.easeOut(duration: 0.1), value: level)
    }
}

struct CueCardView: View {
    var card: CueCard
    var prep: Int?
    var talk: Int?
    var onSkip: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Part 2 题卡").font(.caption.weight(.semibold)).foregroundStyle(Color.speaking)
                Spacer()
                if let prep {
                    Label("准备 \(prep) 秒", systemImage: "hourglass").font(.callout.monospacedDigit())
                        .contentTransition(.numericText(countsDown: true))
                    Button("开始陈述", action: onSkip).buttonStyle(.glass).controlSize(.small)
                } else if let talk {
                    Label("陈述 \(talk / 60):\(String(format: "%02d", talk % 60))", systemImage: "timer")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(talk <= 20 ? .orange : .secondary)
                        .contentTransition(.numericText(countsDown: true))
                }
            }
            Text(card.topic).font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            if !card.points.isEmpty {
                Text("You should say:").font(.callout).foregroundStyle(.secondary)
                ForEach(card.points, id: \.self) { p in
                    Label(p, systemImage: "circle.fill").labelStyle(BulletLabel()).font(.callout)
                }
            }
            if let e = card.ending, !e.isEmpty { Text(e).font(.callout) }
        }
        .padding(18)
        .glassEffect(.regular.tint(Color.speaking.opacity(0.12)), in: .rect(cornerRadius: 18))
    }
}

private struct BulletLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            configuration.icon.font(.system(size: 5)).foregroundStyle(.secondary)
            configuration.title
        }
    }
}

struct TurnBubble: View {
    var turn: SpeakingTurn
    var body: some View {
        switch turn.role {
        case "note":
            Text(turn.text).font(.caption.weight(.semibold)).foregroundStyle(Color.speaking)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 2)
        case "candidate":
            VStack(alignment: .trailing, spacing: 3) {
                Text("你").font(.caption2).foregroundStyle(.secondary)
                Text(turn.text).font(.callout).textSelection(.enabled)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Color.speaking.opacity(0.14), in: .rect(cornerRadius: 12))
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        default:
            VStack(alignment: .leading, spacing: 3) {
                Text("考官").font(.caption2).foregroundStyle(.secondary)
                Text(turn.text).font(.callout).textSelection(.enabled)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 12))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
