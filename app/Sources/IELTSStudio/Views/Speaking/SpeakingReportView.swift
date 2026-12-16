import AVFoundation
import SwiftUI

/// 练习记录里点开的一次口语：批改报告、录音、对话；没批改或批改失败的可以重新批改
struct SpeakingRecordSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State var record: SpeakingRecord
    /// 用同样的题再练：关掉这个窗口后由口语页打开新的练习
    var onRetry: ((SpeakingLaunch) -> Void)?
    @State private var grading = false
    @State private var error: String?

    var body: some View {
        SpeakingRecordContent(record: record, grading: grading, error: error ?? record.error, onRegrade: regrade,
                              onRetry: onRetry.map { cb in {
                                  cb(SpeakingLaunch(mode: record.mode, topics: app.study.speakingTopics(ids: record.topicIds)))
                                  dismiss()
                              } })
            .frame(width: 940, height: 680)
    }

    private func regrade() {
        grading = true
        error = nil
        Task {
            do {
                let res = try await SpeakingGrader.grade(record)
                app.study.saveSpeakingGrade(id: record.id, graderModel: res.model, report: res.report, raw: res.raw, error: nil)
            } catch {
                self.error = error.localizedDescription
                app.study.saveSpeakingGrade(id: record.id, graderModel: SpeakingSettings.graderModel ?? "", report: nil,
                                            raw: (error as? Gemini.Failure)?.raw ?? "", error: error.localizedDescription)
            }
            grading = false
            if let r = app.study.speakingSession(id: record.id) {
                withAnimation(.smooth(duration: 0.35)) { record = r }
            }
        }
    }
}

struct SpeakingRecordContent: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    var record: SpeakingRecord
    var grading = false
    var error: String?
    var onRegrade: (() -> Void)?
    var onRetry: (() -> Void)?
    @State private var player: AVAudioPlayer?
    @State private var playing = false
    @State private var collected: Set<String> = []
    @State private var showTranscript = false
    @State private var topics: [SpeakingTopic] = []
    @State private var previous: SpeakingRecord?
    @State private var openAnswers: Set<String> = []

    var body: some View {
        VStack(spacing: 0) {
            header.padding(.horizontal, 24).padding(.vertical, 16)
            Divider().opacity(0.4)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if !topics.isEmpty { topicsCard }
                    if let r = record.report {
                        scores(r)
                        if let previous, let before = previous.report?.overall { comparison(before: before, now: r.overall, at: previous.startedAt) }
                        if !r.summary.isEmpty { GlassCard { Text(r.summary).font(.body).lineSpacing(4).textSelection(.enabled) } }
                        criteria(r)
                        if !r.pronunciation.isEmpty { pronunciation(r) }
                        if !r.fixes.isEmpty { fixes(r) }
                        if !r.answers.isEmpty { answers(r) }
                        if !r.expressions.isEmpty { expressions(r) }
                        if !r.next.isEmpty {
                            GlassCard(tint: .speaking) {
                                Label { Text(r.next).textSelection(.enabled) } icon: { Image(systemName: "flag.checkered") }
                            }
                        }
                    } else {
                        ungraded
                    }
                    transcript
                }
                .padding(24)
            }
        }
        .background(AmbientBackground(tint: .speaking))
        .onDisappear { player?.stop() }
        .task(id: record.id) {
            topics = app.study.speakingTopics(ids: record.topicIds)
            previous = app.study.previousSpeakingSession(sameAs: record)
        }
    }

    // MARK: 本次题目、同题对比、参考回答

    private var topicsCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 8) {
                Label("本次题目", systemImage: "list.bullet.rectangle").font(.headline)
                ForEach(topics) { t in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(t.part == 1 ? "Part 1" : (record.mode == .part3 ? "Part 3" : "Part 2"))
                            .font(.caption.weight(.semibold)).foregroundStyle(Color.speaking)
                            .frame(width: 46, alignment: .leading)
                        Text(t.title).font(.callout).textSelection(.enabled)
                    }
                }
            }
        }
    }

    private func comparison(before: Double, now: Double, at: Date) -> some View {
        let delta = now - before
        return GlassCard(tint: delta > 0 ? .green : delta < 0 ? .orange : nil) {
            HStack(spacing: 12) {
                Image(systemName: delta > 0 ? "arrow.up.right.circle.fill" : delta < 0 ? "arrow.down.right.circle.fill" : "equal.circle.fill")
                    .font(.title2).foregroundStyle(delta > 0 ? .green : delta < 0 ? .orange : .secondary)
                Text("上次练同样的题（\(at.formatted(.dateTime.month().day()))）是 \(String(format: "%.1f", before)) 分，这次 \(String(format: "%.1f", now)) 分"
                     + (delta == 0 ? "，持平" : (delta > 0 ? "，提高了 \(String(format: "%.1f", delta)) 分" : "，低了 \(String(format: "%.1f", -delta)) 分")))
                    .font(.callout)
                Spacer()
            }
        }
    }

    private func answers(_ r: SpeakingReport) -> some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("参考回答", systemImage: "text.quote").font(.headline)
                    Text("按你的内容改成 7.5 分左右，可以照着再说一遍").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                }
                ForEach(r.answers, id: \.self) { a in
                    VStack(alignment: .leading, spacing: 6) {
                        Button {
                            withAnimation(.snappy(duration: 0.25)) {
                                if openAnswers.contains(a.question) { openAnswers.remove(a.question) } else { openAnswers.insert(a.question) }
                            }
                        } label: {
                            HStack(alignment: .firstTextBaseline) {
                                Text(a.question).font(.callout.weight(.semibold)).multilineTextAlignment(.leading)
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.down").font(.caption)
                                    .rotationEffect(.degrees(openAnswers.contains(a.question) ? 180 : 0))
                                    .foregroundStyle(.secondary)
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        if openAnswers.contains(a.question) {
                            Text(a.answer).font(.callout).lineSpacing(4).textSelection(.enabled)
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.speaking.opacity(0.06), in: .rect(cornerRadius: 10))
                        }
                    }
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(systemName: record.mode.symbol)
                .font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(Color.speaking.gradient, in: .rect(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 1) {
                Text("\(record.mode.title) · 批改").font(.title3.bold())
                Text("\(record.startedAt.formatted(.dateTime.month().day().hour().minute())) · \(Int(record.duration / 60)) 分 \(Int(record.duration) % 60) 秒\(record.graderModel.isEmpty ? "" : " · \(record.graderModel)")")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if record.audioURL != nil {
                Button { togglePlay() } label: {
                    Label(playing ? "暂停" : "听录音", systemImage: playing ? "pause.fill" : "play.fill")
                }
                .buttonStyle(.glass)
            }
            if let onRetry, record.report != nil {
                Button(action: onRetry) { Label("同样的题再练一次", systemImage: "arrow.counterclockwise") }
                    .buttonStyle(.glass)
            }
            Button("完成") { dismiss() }.buttonStyle(.glassProminent).keyboardShortcut(.defaultAction)
        }
        .controlSize(.large)
    }

    private func scores(_ r: SpeakingReport) -> some View {
        HStack(spacing: 14) {
            GlassCard(tint: .speaking) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("口语总分").font(.callout).foregroundStyle(Color.speaking)
                    Text(String(format: "%.1f", r.overall))
                        .font(.system(size: 44, weight: .bold, design: .rounded))
                }
            }
            .frame(width: 170)
            ForEach([("流利与连贯", r.fc), ("词汇", r.lr), ("语法", r.gra), ("发音", r.p)], id: \.0) { name, v in
                GlassCard {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(name).font(.callout).foregroundStyle(.secondary)
                        Text(String(format: "%.1f", v)).font(.system(size: 28, weight: .bold, design: .rounded))
                        ProgressView(value: v, total: 9).tint(Color.speaking)
                    }
                }
            }
        }
    }

    private func criteria(_ r: SpeakingReport) -> some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("四项说明").font(.headline)
                ForEach([("fc", "流利与连贯"), ("lr", "词汇"), ("gra", "语法"), ("p", "发音")], id: \.0) { k, name in
                    if let t = r.criteria[k], !t.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(name).font(.callout.weight(.semibold)).foregroundStyle(Color.speaking)
                            Text(t).font(.callout).lineSpacing(3).textSelection(.enabled)
                        }
                    }
                }
            }
        }
    }

    private func pronunciation(_ r: SpeakingReport) -> some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                Label("发音", systemImage: "waveform").font(.headline)
                ForEach(r.pronunciation, id: \.self) { i in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(i.word).font(.callout.weight(.semibold)).frame(minWidth: 110, alignment: .leading)
                        Text(i.issue).font(.callout).foregroundStyle(.secondary)
                    }
                    .textSelection(.enabled)
                }
            }
        }
    }

    private func fixes(_ r: SpeakingReport) -> some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 14) {
                Label("可以说得更好", systemImage: "pencil.line").font(.headline)
                ForEach(r.fixes, id: \.self) { f in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(f.original).font(.callout).foregroundStyle(.secondary).strikethrough(color: .secondary.opacity(0.5))
                        Text(f.better).font(.callout.weight(.medium))
                        if !f.why.isEmpty { Text(f.why).font(.caption).foregroundStyle(.secondary) }
                    }
                    .textSelection(.enabled)
                }
            }
        }
    }

    private func expressions(_ r: SpeakingReport) -> some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 12) {
                Label("值得积累的表达", systemImage: "text.badge.plus").font(.headline)
                ForEach(r.expressions, id: \.self) { e in
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Text(e.phrase).font(.callout.weight(.semibold))
                                Text(e.meaning).font(.callout).foregroundStyle(.secondary)
                            }
                            if !e.example.isEmpty { Text(e.example).font(.caption).foregroundStyle(.secondary) }
                        }
                        .textSelection(.enabled)
                        Spacer()
                        Button {
                            app.captureVocab(VocabCapture(text: e.phrase, sentence: e.example.isEmpty ? nil : e.example,
                                                          channel: "speaking", title: "口语批改"))
                            collected.insert(e.phrase)
                        } label: {
                            Label(collected.contains(e.phrase) ? "已收" : "收进单词本",
                                  systemImage: collected.contains(e.phrase) ? "checkmark" : "plus")
                        }
                        .buttonStyle(.glass).controlSize(.small)
                        .disabled(collected.contains(e.phrase))
                    }
                }
            }
        }
    }

    private var ungraded: some View {
        GlassCard(tint: .orange) {
            HStack(spacing: 14) {
                if grading { ProgressView().controlSize(.small) } else {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(grading ? "正在批改…" : "这次还没有批改").font(.headline)
                    if let error, !grading { Text(error).font(.callout).foregroundStyle(.secondary) }
                }
                Spacer()
                if let onRegrade, !grading {
                    Button("重新批改", action: onRegrade).buttonStyle(.glassProminent)
                }
            }
        }
    }

    private var transcript: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 12) {
                Button {
                    withAnimation(.snappy(duration: 0.25)) { showTranscript.toggle() }
                } label: {
                    HStack {
                        Label("对话记录", systemImage: "text.bubble").font(.headline)
                        Text("\(record.turns.filter { $0.role == "candidate" }.count) 段回答").font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        Image(systemName: "chevron.down").rotationEffect(.degrees(showTranscript ? 180 : 0))
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                if showTranscript {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(record.turns) { TurnBubble(turn: $0) }
                    }
                }
            }
        }
    }

    private func togglePlay() {
        if playing { player?.pause(); playing = false; return }
        if player == nil, let u = record.audioURL { player = try? AVAudioPlayer(contentsOf: u) }
        player?.play()
        playing = player?.isPlaying ?? false
        if let d = player?.duration, let t = player?.currentTime {
            DispatchQueue.main.asyncAfter(deadline: .now() + (d - t) + 0.2) { if player?.isPlaying == false { playing = false } }
        }
    }
}
