import AppKit
import SwiftUI

/// 做题窗口：解析窗口参数，加载单篇或整套模考，作答用机考仿真界面，交卷后进入复盘。
struct TestContainer: View {
    let value: String
    @Environment(AppModel.self) private var app
    @AppStorage("examStyle") private var style = "cd"
    @State private var test: TestSession?
    @State private var classic: ExamSession?
    @State private var failure: Failure?

    enum Failure { case memoryLink(UnitSummary), missing }

    var body: some View {
        Group {
            if let classic {
                ExamView(session: classic)
            } else if let test {
                if test.phase == .review {
                    TestReviewView(test: test, onRetry: load)
                        .transition(.opacity)
                } else {
                    CDTestView(test: test)
                        .id(test.id)
                }
            } else if let failure {
                failureView(failure)
            } else {
                ProgressView().controlSize(.large)
            }
        }
        .animation(.smooth(duration: 0.3), value: test?.phase == .review)
        // 同步加载：窗口第一帧就是题目，不先闪一下转圈
        .onAppear { if classic == nil && test == nil && failure == nil { load() } }
    }

    private func load() {
        guard let spec = TestSpec(value) else { failure = .missing; return }
        var sessions: [ExamSession] = []
        for id in spec.unitIds {
            guard let unit = app.bank.loadExam(id) else {
                if let s = app.bank.unit(id), s.isMemoryLink { failure = .memoryLink(s) } else { failure = .missing }
                return
            }
            let session = ExamSession(unit: unit, summary: app.bank.unit(id), keys: app.bank.answerKeys(id))
            session.causes = app.study.causes(unitId: id)
            session.notes = app.study.questionNotes(unitId: id)
            sessions.append(session)
        }
        if !spec.isMock && style == "classic" {
            classic = sessions.first
        } else {
            test = TestSession(parts: sessions, isMock: spec.isMock)
        }
    }

    @ViewBuilder private func failureView(_ f: Failure) -> some View {
        switch f {
        case .memoryLink(let s):
            VStack(spacing: 16) {
                EmptyState(symbol: "link", title: "这篇是回忆梗概",
                           message: (s.entryLabel ?? "只有答案句 / 答案词") + "，官方没有提供完整题目，只能在浏览器里查看。")
                if let url = s.safeEntryURL {
                    Button("在浏览器中打开") { NSWorkspace.shared.open(url) }
                        .buttonStyle(.glassProminent)
                        .controlSize(.large)
                }
            }
        case .missing:
            EmptyState(symbol: "exclamationmark.triangle", title: "这篇题目还没同步下来",
                       message: "后台同步完成后再打开就能做了。")
        }
    }
}

/// 交卷后的复盘。单篇直接用原来的复盘界面；模考顶部多一条成绩栏，可在各 Part 之间切换。
struct TestReviewView: View {
    let test: TestSession
    let onRetry: () -> Void
    @Environment(AppModel.self) private var app
    @State private var selected = 0
    @State private var fetching = false
    @State private var fetchFailed = false

    private var tint: Color { .channel(test.channel) }

    var body: some View {
        if test.isMock {
            ExamView(session: test.parts[selected], onRetry: onRetry)
                .id(selected)
                .safeAreaBar(edge: .top) { summary }
                .onAppear(perform: fetchMissingKeys)
                .onChange(of: test.allKeysReady) { _, ready in
                    if ready { test.saveMockIfComplete(store: app.study); app.refresh() }
                }
        } else {
            ExamView(session: test.parts[0], onRetry: onRetry)
        }
    }

    private var summary: some View {
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Band").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text(test.band.map(Band.text) ?? "–")
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .contentTransition(.numericText())
                    .foregroundStyle(tint)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(test.allKeysReady ? "答对 \(test.correctCount) / \(test.total)" : "答案核对中")
                    .font(.headline)
                    .monospacedDigit()
                Text("用时 \(test.elapsed().mmss)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            Divider().frame(height: 34)
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(test.parts.indices, id: \.self) { i in partChip(i) }
                }
            }
            Spacer()
            if fetching {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("正在获取答案…").font(.caption).foregroundStyle(.secondary)
                }
            } else if !test.allKeysReady {
                Button { fetchMissingKeys() } label: { Label(fetchFailed ? "重试获取答案" : "获取答案", systemImage: "key.fill") }
                    .buttonStyle(.glassProminent)
                    .tint(tint)
                    .disabled(app.sync.isRunning)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 10)
        .glassEffect(.regular.tint(tint.opacity(0.1)), in: .rect(cornerRadius: 22))
        .padding(.horizontal, 20).padding(.top, 8)
    }

    private func partChip(_ i: Int) -> some View {
        let s = test.parts[i]
        let isSel = i == selected
        return Button {
            withAnimation(.smooth) { selected = i }
        } label: {
            VStack(spacing: 1) {
                Text("Part \(i + 1)").font(.caption.weight(.semibold))
                Text(s.hasKeys ? "\(s.correctCount)/\(s.total)" : "–/\(s.total)")
                    .font(.caption2).monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10).padding(.vertical, 4)
        }
        .buttonStyle(isSel ? AnyButtonStyle(.glassProminent) : AnyButtonStyle(.glass))
        .tint(isSel ? tint : nil)
    }

    /// 模考里没有答案的单元，交卷后一次性核对
    private func fetchMissingKeys() {
        let missing = test.parts.filter { !$0.hasKeys }.map(\.unit.id)
        guard !missing.isEmpty, !fetching else { return }
        fetching = true
        fetchFailed = false
        app.sync.run(["recheck"] + missing) { ok in
            fetching = false
            app.bank.reopen()
            for p in test.parts where !p.hasKeys {
                let keys = app.bank.answerKeys(p.unit.id)
                if !keys.isEmpty { withAnimation(.smooth) { p.regrade(keys: keys, store: app.study) } }
            }
            fetchFailed = !test.allKeysReady
            // 仍缺答案的部分按有答案的题记录，模考总分等答案齐了再算
            for p in test.parts where !p.hasKeys { p.savePartial(store: app.study) }
            test.saveMockIfComplete(store: app.study)
            app.refresh()
        }
    }
}

/// 让 .glass 和 .glassProminent 可以按条件切换
struct AnyButtonStyle: PrimitiveButtonStyle {
    private let make: (Configuration) -> AnyView
    init<S: PrimitiveButtonStyle>(_ s: S) { make = { AnyView(s.makeBody(configuration: $0)) } }
    func makeBody(configuration: Configuration) -> some View { make(configuration) }
}
