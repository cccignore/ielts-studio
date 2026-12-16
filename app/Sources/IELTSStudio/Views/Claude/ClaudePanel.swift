import SwiftUI

/// 复盘侧边栏：针对这篇题问 AI。第一问会带上原文、题目、作答和解析。
struct ClaudePanel: View {
    let session: ExamSession
    let title: String
    @Binding var draft: String
    @Environment(AppModel.self) private var app
    @AppStorage("explanationProvider") private var provider = TutorProvider.claude
    @State private var chat: ClaudeChat?
    @State private var status: ClaudeCLI.Status?
    @State private var checking = false
    @FocusState private var focused: Bool

    private var tint: Color { .channel(session.unit.channel) }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.5)
            if let status, !status.loggedIn { loginBanner(status) }
            messages
            if let chat, !chat.busy { quickActions }
            input
        }
        .task(id: provider.rawValue + ":" + session.unit.id) {
            chat?.stop()
            status = nil
            chat = ClaudeChat(unitId: session.unit.id, store: app.study, provider: provider)
            await checkStatus()
            guard !Task.isCancelled else { return }
            // 调试用：启动参数 -claudeAsk <问题>，打开后自动发一问
            if let q = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["claudeAsk"] as? String {
                send(q)
            }
        }
        .onDisappear { chat?.stop() }
        .onChange(of: draft) { _, v in if !v.isEmpty { focused = true } }
    }

    // MARK: 头部

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles").foregroundStyle(tint)
            Text("AI 讲题").font(.headline)
            TutorPicker(selection: $provider)
                .disabled(chat?.busy == true)
            Spacer()
            Menu {
                Button("清空当前 AI 的对话", role: .destructive) { chat?.clear() }
                    .disabled(chat?.busy == true || (chat?.messages.isEmpty ?? true))
                Button("重新检查登录") { Task { await checkStatus() } }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private func loginBanner(_ s: ClaudeCLI.Status) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text(s.detail).font(.callout)
                Text("登录后点“重新检查”。对话走你本机 CLI 的账号额度。").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button(checking ? "检查中…" : "重新检查") { Task { await checkStatus() } }
                .buttonStyle(.glass).controlSize(.small).disabled(checking)
        }
        .padding(10)
        .background(Color.orange.opacity(0.1), in: .rect(cornerRadius: 10))
        .padding(.horizontal, 12).padding(.top, 10)
    }

    // MARK: 消息

    private var messages: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if chat?.messages.isEmpty ?? true { intro }
                    ForEach(chat?.messages ?? []) { m in bubble(m).id(m.id) }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(14)
            }
            .onChange(of: chat?.messages.last?.text) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
            .onChange(of: chat?.messages.count) { _, _ in withAnimation(.smooth) { proxy.scrollTo("end", anchor: .bottom) } }
        }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("读完原文和解析，还有哪里没懂就问。").font(.callout)
            Text("提问时，原文、题目、作答和解析会发给所选 AI。切换后各自保留对话。也可以在原文里选中句子，右键“问 AI”。回答下面可以存为题目笔记，或把加粗的词组收进单词本。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(12)
        .background(tint.opacity(0.07), in: .rect(cornerRadius: 12))
    }

    @ViewBuilder private func bubble(_ m: ClaudeChat.Message) -> some View {
        if m.role == .user {
            HStack {
                Spacer(minLength: 40)
                Text(m.text)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(tint.opacity(0.16), in: .rect(cornerRadius: 14))
            }
        } else if m.text.isEmpty && (chat?.busy ?? false) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("思考中…").font(.callout).foregroundStyle(.secondary)
            }
        } else {
            let last = m.id == chat?.messages.last?.id
            VStack(alignment: .leading, spacing: 8) {
                MarkdownBlocks(text: m.text)
                    .textSelection(.enabled)
                    .foregroundStyle(m.error ? Color.orange : .primary)
                    .lineSpacing(3)
                if !m.error && !m.text.isEmpty && !(last && (chat?.busy ?? false)) {
                    ClaudeMessageActions(text: m.text, session: session, title: title, tint: tint, isLast: last)
                }
            }
        }
    }

    // MARK: 快捷提问

    private var wrongNumbers: [String] {
        session.outcomes.values.filter { $0.hasKey && !$0.isCorrect }.map(\.qNumber)
            .sorted { (Int($0) ?? 0) < (Int($1) ?? 0) }
    }

    private var actions: [(String, String)] {
        var a: [(String, String)] = []
        if let q = session.focusedQuestion {
            a.append(("讲讲 Q\(q)", "详细讲讲第 \(q) 题：定位句在哪、题干和原文怎么同义替换、正确答案为什么对、我的答案错在哪。"))
        }
        let wrong = wrongNumbers
        if !wrong.isEmpty {
            let list = wrong.prefix(8).map { "Q\($0)" }.joined(separator: "、")
            a.append(("讲我做错的题", "逐题讲讲我做错的 \(list)：每题给出定位句、同义替换，以及我错在哪、下次怎么避免。"))
        }
        a.append(("同义替换", "把本篇题干和原文之间的同义替换整理成列表（题干表达 → 原文表达，标注题号）。"))
        a.append(session.isListening
                 ? ("听力要点", "梳理这段录音的结构和要点，标出出题前的信号词和容易被干扰的地方。")
                 : ("文章结构", "梳理这篇文章的结构：每段大意、作者观点，以及题目分别考在哪几段。"))
        a.append(("值得积累", "挑出本篇最值得积累的 8 个词组或表达。每条一行，格式：- **英文表达**：中文意思 ｜ 原文：带句子编号的原句。"))
        return a
    }

    private var quickActions: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(actions, id: \.0) { a in
                    Button(a.0) { send(a.1) }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                        .help(a.1)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
        }
        .scrollClipDisabled()
    }

    // MARK: 输入

    private var input: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("问这篇题的任何问题，Return 发送，⇧Return 换行", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...6)
                .focused($focused)
                .onSubmit { send(draft) }
                .padding(10)
                .background(.background.opacity(0.7), in: .rect(cornerRadius: 12))
            if chat?.busy ?? false {
                Button { chat?.stop() } label: { Image(systemName: "stop.fill") }
                    .buttonStyle(.glass)
                    .help("停止")
            } else {
                Button { send(draft) } label: { Image(systemName: "arrow.up") }
                    .buttonStyle(.glassProminent)
                    .tint(tint)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(12)
    }

    private func send(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, let chat, chat.provider == provider, !chat.busy else { return }
        draft = ""
        chat.send(t) { ClaudeContext.build(session, title: title) }
    }

    private func checkStatus() async {
        checking = true
        let selected = provider
        let result = await selected.status()
        guard !Task.isCancelled, selected == provider else { return }
        status = result
        checking = false
    }
}

struct TutorPicker: View {
    @Binding var selection: TutorProvider
    var body: some View {
        Picker("AI 服务", selection: $selection) {
            ForEach(TutorProvider.allCases) { Text($0.title).tag($0) }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .fixedSize()
        .help("选择本机 CLI，各自保留对话记录")
    }
}
