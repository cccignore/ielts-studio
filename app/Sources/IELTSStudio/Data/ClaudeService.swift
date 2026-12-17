import Foundation
import CFNetwork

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

    static func executable(_ command: String = command) -> String? {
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
        // Finder launches do not pass shell proxy variables to the CLI. Honour an
        // enabled local macOS proxy, without overriding explicit CLI settings.
        if let proxy = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any] {
            for scheme in ["HTTPS", "HTTP"] {
                let key = scheme + "_PROXY"
                guard env[key] == nil, env[key.lowercased()] == nil,
                      proxy[scheme + "Enable"] as? Int == 1,
                      let host = proxy[scheme + "Proxy"] as? String,
                      ["localhost", "127.0.0.1"].contains(host),
                      let port = proxy[scheme + "Port"] as? Int, (1...65535).contains(port) else { continue }
                env[key] = "http://\(host):\(port)"
            }
        }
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

/// 启动一次 CLI，逐行解析 stream-json 输出，把累计的回答文字回调到主线程。
final class TutorProcess {
    struct Outcome {
        var text: String
        var result: String?
        var isError: Bool
        var stderr: String
        var stopped: Bool
        var exitCode: Int32
        /// 收到了 CLI 的最终结果事件（之后退出码不为 0 也不丢弃回答）
        var completed = false
        /// 失败时给用户看的原始信息
        var failureText: String { result ?? stderr.trimmingCharacters(in: .whitespacesAndNewlines) }
        var failed: Bool { !stopped && (isError || text.isEmpty || (exitCode != 0 && !completed)) }
    }

    private final class ErrorBuffer { var data = Data() }
    private var process: Process?
    private var cancelled = false
    var isRunning: Bool { process?.isRunning ?? false }

    func stop() {
        cancelled = true
        if let p = process, p.isRunning { p.terminate() }
    }

    /// - Parameters:
    ///   - args: 完整参数（含 baseArgs）
    ///   - input: 写入 stdin 的内容（纯文本问题，或 stream-json 的一行消息）
    func start(provider: TutorProvider = .claude, args: [String], input: Data, onText: @escaping (String) -> Void,
               onFinish: @escaping (Outcome) -> Void) {
        cancelled = false
        guard let exe = ClaudeCLI.executable(provider.command) else {
            onFinish(Outcome(text: "", result: "找不到 \(provider.title)（\(provider.command)）。请检查设置里的命令路径。",
                             isError: true, stderr: "", stopped: false, exitCode: -1))
            return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.environment = ClaudeCLI.environment
        try? FileManager.default.createDirectory(at: provider.workDir, withIntermediateDirectories: true)
        p.currentDirectoryURL = provider.workDir
        let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = errPipe

        // Each pipe has a single reader through EOF, including the last line without a newline.
        var text = ""
        var gotDelta = false
        var result: String?
        var isError = false
        var completed = false

        func handle(_ line: Data) {
            guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return }
            if provider == .agy {
                guard obj["event"] as? String == "result", let payload = obj["result"] as? [String: Any] else { return }
                completed = true
                isError = payload["status"] as? String != "SUCCESS"
                if isError { result = payload["error"] as? String }
                else { text = payload["response"] as? String ?? "" }
                return
            }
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
                completed = true
                isError = obj["is_error"] as? Bool ?? false
                result = obj["result"] as? String
            default:
                break
            }
        }

        do {
            try p.run()
            process = p
            DispatchQueue.global(qos: .utility).async {
                try? inPipe.fileHandleForWriting.write(contentsOf: input)
                try? inPipe.fileHandleForWriting.close()
            }
            let group = DispatchGroup()
            let errors = ErrorBuffer()
            DispatchQueue.global().async(group: group) {
                errors.data = errPipe.fileHandleForReading.readDataToEndOfFile()
            }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                var buffer = Data()
                let reader = outPipe.fileHandleForReading
                while true {
                    let chunk = reader.availableData
                    if chunk.isEmpty { break }
                    buffer.append(chunk)
                    while let nl = buffer.firstIndex(of: 10) {
                        handle(buffer.subdata(in: buffer.startIndex..<nl))
                        buffer.removeSubrange(buffer.startIndex...nl)
                    }
                }
                if !buffer.isEmpty { handle(buffer) }
                p.waitUntilExit()
                group.wait()
                let out = Outcome(text: text.isEmpty && !isError ? (result ?? "") : text, result: result,
                                  isError: isError, stderr: String(decoding: errors.data, as: UTF8.self),
                                  stopped: p.terminationReason == .uncaughtSignal, exitCode: p.terminationStatus,
                                  completed: completed)
                DispatchQueue.main.async {
                    // 停止后马上又开了新的一轮时，旧进程结束不能把新进程的引用清掉
                    if self?.process === p { self?.process = nil }
                    var final = out
                    if self?.cancelled == true { final.stopped = true }
                    onFinish(final)
                }
            }
        } catch {
            onFinish(Outcome(text: "", result: "无法启动 \(provider.title)：\(error.localizedDescription)",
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

    let provider: TutorProvider
    let unitId: String
    private let store: StudyStore
    var messages: [Message] = []
    var busy = false
    private(set) var sessionId: String?
    private let runner = TutorProcess()

    init(unitId: String, store: StudyStore, provider: TutorProvider) {
        self.provider = provider
        self.unitId = unitId
        self.store = store
        let saved = store.claudeMessages(unitId: unitId, provider: provider)
        messages = saved.map { Message(role: Role(rawValue: $0.role) ?? .assistant, text: $0.text) }
        sessionId = saved.last?.session
    }

    /// 发一个问题。第一问把本篇的原文、题目、作答和解析一起发过去，之后接着同一个会话问。
    func send(_ question: String, context: () -> String) {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !busy else { return }
        let ctx = context()
        var prompt = sessionId == nil ? ctx + "\n\n学生的问题：" + q : q
        if provider == .agy {
            let history = store.claudeMessages(unitId: unitId, provider: provider).suffix(6)
                .map { "\($0.role)：\($0.text.prefix(2500))" }.joined(separator: "\n")
            prompt = ctx + "\n\n最近对话：\n" + history + "\n学生的问题：" + q
        }
        messages.append(Message(role: .user, text: q))
        run(question: q, prompt: prompt, fresh: sessionId == nil, contextForRetry: ctx)
    }

    func stop() {
        runner.stop()
    }

    func clear() {
        stop()
        store.clearClaude(unitId: unitId, provider: provider)
        messages = []
        sessionId = nil
    }

    private func run(question: String, prompt: String, fresh: Bool, contextForRetry: String) {
        let sid = fresh ? UUID().uuidString.lowercased() : (sessionId ?? UUID().uuidString.lowercased())
        let args = fresh ? ["--session-id", sid] : ["--resume", sid]

        messages.append(Message(role: .assistant, text: ""))
        busy = true
        runner.ask(provider, system: Self.systemPrompt, prompt: prompt, claudeArgs: args, onText: { [weak self] t in
            self?.setLast(t)
        }, onFinish: { [weak self] out in
            guard let self else { return }
            self.busy = false
            if out.failed {
                // 会话找不到（被清理或换了账号）时，带上下文重开一次
                if self.provider == .claude, !fresh, out.failureText.localizedCaseInsensitiveContains("no conversation found") {
                    self.messages.removeLast()
                    self.sessionId = nil
                    self.run(question: question, prompt: contextForRetry + "\n\n---\n学生的问题：" + question,
                             fresh: true, contextForRetry: contextForRetry)
                    return
                }
                self.setLast(self.provider.failure(out.failureText), error: true)
                return
            }
            if out.stopped {
                if out.text.isEmpty { self.messages.removeLast() } else { self.setLast(out.text + "\n\n（已停止）") }
                return
            }
            self.setLast(out.text)
            let savedID = self.provider == .agy ? "agy" : sid
            self.sessionId = savedID
            self.store.addClaudeMessage(unitId: self.unitId, session: savedID, role: "user", text: question)
            self.store.addClaudeMessage(unitId: self.unitId, session: savedID, role: "assistant", text: out.text)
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
