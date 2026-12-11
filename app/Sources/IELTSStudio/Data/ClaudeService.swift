import Foundation

// MARK: - 本机 Claude CLI

/// 复盘侧边栏用本机的 Claude CLI（无头模式）回答问题：不开工具、不加载 MCP 和技能，
/// 工作目录是 app 自己的空文件夹，只加载 local 设置，因此不会读到全局 CLAUDE.md。
enum ClaudeCLI {
    /// 默认在登录 shell 的 PATH 里找 claude；可在设置里改成别的命令或完整路径
    static let defaultCommand = "claude"
    static var command: String {
        let s = UserDefaults.standard.string(forKey: "claudeCommand")?.trimmingCharacters(in: .whitespaces) ?? ""
        return s.isEmpty ? defaultCommand : s
    }
    static var model: String { UserDefaults.standard.string(forKey: "claudeModel") ?? "sonnet" }
    static var effort: String { UserDefaults.standard.string(forKey: "claudeEffort") ?? "low" }
    static var workDir: URL { Paths.dataDir.appendingPathComponent("claude", isDirectory: true) }

    /// 登录 shell 里的 PATH。GUI 进程的 PATH 只有系统目录，找不到 node 和用户装的命令。
    static let shellPath: String = {
        let fallback = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin",
                        NSHomeDirectory() + "/.local/bin"].joined(separator: ":")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-ilc", "print -r -- \"__P__${PATH}__E__\""]
        p.standardInput = FileHandle.nullDevice
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return fallback }
        let deadline = Date().addingTimeInterval(6)
        while p.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if p.isRunning { p.terminate(); return fallback }
        let s = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        guard let a = s.range(of: "__P__"), let b = s.range(of: "__E__", range: a.upperBound..<s.endIndex) else { return fallback }
        let path = String(s[a.upperBound..<b.lowerBound])
        return path.isEmpty ? fallback : path + ":" + fallback
    }()

    static func executable() -> String? {
        let c = (command as NSString).expandingTildeInPath
        let fm = FileManager.default
        if c.contains("/") { return fm.isExecutableFile(atPath: c) ? c : nil }
        for dir in shellPath.split(separator: ":") {
            let full = "\(dir)/\(c)"
            if fm.isExecutableFile(atPath: full) { return full }
        }
        return nil
    }

    static var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = shellPath
        return env
    }

    /// 无头模式的公共参数：流式输出、不开工具、不加载 MCP 和斜杠命令
    static func baseArgs(system: String) -> [String] {
        ["-p", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
         "--setting-sources", "local", "--tools", "", "--strict-mcp-config", "--disable-slash-commands",
         "--model", model, "--effort", effort, "--system-prompt", system]
    }

    struct Status: Equatable {
        var found: Bool
        var loggedIn: Bool
        var detail: String
    }

    /// `<命令> auth status`：只看是否登录，不发请求、不耗额度
    static func status() async -> Status {
        await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                guard let exe = executable() else {
                    cont.resume(returning: Status(found: false, loggedIn: false, detail: "找不到命令 \(command)"))
                    return
                }
                let p = Process()
                p.executableURL = URL(fileURLWithPath: exe)
                p.arguments = ["auth", "status"]
                p.environment = environment
                try? FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
                p.currentDirectoryURL = workDir
                let out = Pipe()
                p.standardOutput = out
                p.standardError = out
                p.standardInput = FileHandle.nullDevice
                guard (try? p.run()) != nil else {
                    cont.resume(returning: Status(found: false, loggedIn: false, detail: "无法运行 \(exe)"))
                    return
                }
                let data = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                let logged = obj?["loggedIn"] as? Bool ?? false
                let method = obj?["authMethod"] as? String ?? ""
                cont.resume(returning: Status(found: true, loggedIn: logged,
                                              detail: logged ? "已登录（\(method)）" : "未登录：在终端运行 \(command)，输入 /login"))
            }
        }
    }
}

// MARK: - 运行一次 CLI

/// 启动一次 Claude CLI，逐行解析 stream-json 输出，把累计的回答文字回调到主线程。
final class ClaudeProcess {
    struct Outcome {
        var text: String
        var result: String?
        var isError: Bool
        var stderr: String
        var stopped: Bool
        var exitCode: Int32
        /// 失败时给用户看的原始信息
        var failureText: String { result ?? stderr.trimmingCharacters(in: .whitespacesAndNewlines) }
        var failed: Bool { isError || (text.isEmpty && !stopped && exitCode != 0) }
    }

    private var process: Process?
    var isRunning: Bool { process?.isRunning ?? false }

    func stop() { process?.terminate() }

    /// - Parameters:
    ///   - args: 完整参数（含 baseArgs）
    ///   - input: 写入 stdin 的内容（纯文本问题，或 stream-json 的一行消息）
    func start(args: [String], input: Data, onText: @escaping (String) -> Void,
               onFinish: @escaping (Outcome) -> Void) {
        guard let exe = ClaudeCLI.executable() else {
            onFinish(Outcome(text: "", result: "找不到 Claude CLI（\(ClaudeCLI.command)）。在设置 → Claude 里填写命令路径。",
                             isError: true, stderr: "", stopped: false, exitCode: -1))
            return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.environment = ClaudeCLI.environment
        try? FileManager.default.createDirectory(at: ClaudeCLI.workDir, withIntermediateDirectories: true)
        p.currentDirectoryURL = ClaudeCLI.workDir
        let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = errPipe

        // 只在后台串行队列里改这些状态，回调时拷贝到主线程
        let q = DispatchQueue(label: "claude.stream")
        var buffer = Data()
        var text = ""
        var gotDelta = false
        var result: String?
        var isError = false
        var stderrText = ""

        func handle(_ line: Data) {
            guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return }
            switch obj["type"] as? String {
            case "stream_event":
                guard let e = obj["event"] as? [String: Any], e["type"] as? String == "content_block_delta",
                      let delta = e["delta"] as? [String: Any], delta["type"] as? String == "text_delta",
                      let t = delta["text"] as? String else { return }
                gotDelta = true
                text += t
                let snapshot = text
                DispatchQueue.main.async { onText(snapshot) }
            case "assistant":
                // 没收到增量时（旧版 CLI）用整段消息
                guard !gotDelta, let m = obj["message"] as? [String: Any], let content = m["content"] as? [[String: Any]] else { return }
                let t = content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined()
                guard !t.isEmpty else { return }
                text = t
                DispatchQueue.main.async { onText(t) }
            case "result":
                isError = obj["is_error"] as? Bool ?? false
                result = obj["result"] as? String
            default:
                break
            }
        }

        func drain() {
            while let nl = buffer.firstIndex(of: 0x0A) {
                let line = buffer.subdata(in: buffer.startIndex..<nl)
                buffer.removeSubrange(buffer.startIndex...nl)
                handle(line)
            }
        }

        outPipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            guard !d.isEmpty else { return }
            q.async { buffer.append(d); drain() }
        }
        errPipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            q.async { if let s = String(data: d, encoding: .utf8) { stderrText += s } }
        }
        p.terminationHandler = { [weak self] proc in
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            let rest = outPipe.fileHandleForReading.readDataToEndOfFile()
            q.async {
                // 进程退出后把管道里剩下的行读完，再收尾
                buffer.append(rest)
                drain()
                if !buffer.isEmpty { handle(buffer); buffer.removeAll() }
                let out = Outcome(text: text, result: result, isError: isError, stderr: stderrText,
                                  stopped: proc.terminationReason == .uncaughtSignal, exitCode: proc.terminationStatus)
                DispatchQueue.main.async {
                    self?.process = nil
                    onFinish(out)
                }
            }
        }
        do {
            try p.run()
            process = p
            inPipe.fileHandleForWriting.write(input)
            try? inPipe.fileHandleForWriting.close()
        } catch {
            onFinish(Outcome(text: "", result: "无法启动 Claude CLI：\(error.localizedDescription)",
                             isError: true, stderr: "", stopped: false, exitCode: -1))
        }
    }
}

// MARK: - 一篇题的对话

@Observable
final class ClaudeChat {
    enum Role: String { case user, assistant }

    struct Message: Identifiable, Hashable {
        var id = UUID()
        var role: Role
        var text: String
        var error = false
    }

    let unitId: String
    private let store: StudyStore
    var messages: [Message] = []
    var busy = false
    private(set) var sessionId: String?
    private let runner = ClaudeProcess()

    init(unitId: String, store: StudyStore) {
        self.unitId = unitId
        self.store = store
        let saved = store.claudeMessages(unitId: unitId)
        messages = saved.map { Message(role: Role(rawValue: $0.role) ?? .assistant, text: $0.text) }
        sessionId = saved.last?.session
    }

    /// 发一个问题。第一问把本篇的原文、题目、作答和解析一起发过去，之后接着同一个会话问。
    func send(_ question: String, context: () -> String) {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !busy else { return }
        messages.append(Message(role: .user, text: q))
        run(question: q, prompt: sessionId == nil ? context() + "\n\n---\n学生的问题：" + q : q,
            fresh: sessionId == nil, contextForRetry: context())
    }

    func stop() {
        runner.stop()
    }

    func clear() {
        stop()
        store.clearClaude(unitId: unitId)
        messages = []
        sessionId = nil
    }

    private func run(question: String, prompt: String, fresh: Bool, contextForRetry: String) {
        let sid = fresh ? UUID().uuidString.lowercased() : (sessionId ?? UUID().uuidString.lowercased())
        var args = ClaudeCLI.baseArgs(system: Self.systemPrompt)
        args += fresh ? ["--session-id", sid] : ["--resume", sid]

        messages.append(Message(role: .assistant, text: ""))
        busy = true
        runner.start(args: args, input: Data(prompt.utf8), onText: { [weak self] t in
            self?.setLast(t)
        }, onFinish: { [weak self] out in
            guard let self else { return }
            self.busy = false
            if out.failed {
                // 会话找不到（被清理或换了账号）时，带上下文重开一次
                if !fresh, out.failureText.localizedCaseInsensitiveContains("no conversation found") {
                    self.messages.removeLast()
                    self.sessionId = nil
                    self.run(question: question, prompt: contextForRetry + "\n\n---\n学生的问题：" + question,
                             fresh: true, contextForRetry: contextForRetry)
                    return
                }
                self.setLast(Self.friendly(out.failureText), error: true)
                return
            }
            if out.stopped {
                if out.text.isEmpty { self.messages.removeLast() } else { self.setLast(out.text + "\n\n（已停止）") }
                return
            }
            self.setLast(out.text)
            self.sessionId = sid
            self.store.addClaudeMessage(unitId: self.unitId, session: sid, role: "user", text: question)
            self.store.addClaudeMessage(unitId: self.unitId, session: sid, role: "assistant", text: out.text)
        })
    }

    private func setLast(_ t: String, error: Bool = false) {
        guard !messages.isEmpty else { return }
        messages[messages.count - 1].text = t
        messages[messages.count - 1].error = error
    }

    static func friendly(_ raw: String) -> String {
        if raw.localizedCaseInsensitiveContains("not logged in") || raw.contains("/login") {
            return "Claude CLI 还没登录。打开终端运行 \(ClaudeCLI.command)，输入 /login 登录后再问。"
        }
        if raw.localizedCaseInsensitiveContains("limit") {
            return "Claude 额度暂时用完了：\(raw)"
        }
        return raw.isEmpty ? "Claude CLI 没有返回内容。" : "出错了：\(raw)"
    }

    static let systemPrompt = """
    你是一位经验丰富的雅思辅导老师，正在陪学生复盘一篇刚做完的雅思真题。
    第一条消息里有这篇题的原文（每句前有编号）、题目、学生答案、标准答案和官方解析。

    回答要求：
    - 用中文回答，先给结论，再解释；简洁具体，不讲空话。
    - 讲题时引用原文的英文原句（带句子编号），指出题干和原文之间的同义替换，说明干扰项为什么不对。
    - 只依据给出的原文和题目，不编造原文里没有的内容；标准答案存疑时可以指出，但要给理由。
    - 学生问词汇或句子时，给出在本文语境下的意思、常见搭配和一个简短例句。
    - 可以用 Markdown 的粗体和列表，不要用表格。
    """
}
