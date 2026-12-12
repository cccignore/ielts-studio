import AVFoundation
import SwiftUI

/// 练习记录里点开的一次口语：批改报告、录音、对话；没批改或批改失败的可以重新批改
struct SpeakingRecordSheet: View {
    @Environment(AppModel.self) private var app
    @State var record: SpeakingRecord
    @State private var grading = false
    @State private var error: String?

    var body: some View {
        SpeakingRecordContent(record: record, grading: grading, error: error ?? record.error, onRegrade: regrade)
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
    @State private var player: AVAudioPlayer?
    @State private var playing = false
    @State private var collected: Set<String> = []
    @State private var showTranscript = false

    var body: some View {
        VStack(spacing: 0) {
            header.padding(.horizontal, 24).padding(.vertical, 16)
            Divider().opacity(0.4)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let r = record.report {
                        scores(r)
                        if !r.summary.isEmpty { GlassCard { Text(r.summary).font(.body).lineSpacing(4).textSelection(.enabled) } }
                        criteria(r)
                        if !r.pronunciation.isEmpty { pronunciation(r) }
                        if !r.fixes.isEmpty { fixes(r) }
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
