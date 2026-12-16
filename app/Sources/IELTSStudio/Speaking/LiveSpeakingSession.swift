import AVFoundation
import Foundation

struct SpeakingTurn: Identifiable, Codable, Hashable {
    var id = UUID()
    /// examiner / candidate / note（Part 切换、题卡等提示）
    var role: String
    var text: String
    var part: Int
    /// 距开始的秒数
    var at: Double
}

struct CueCard: Codable, Hashable {
    var topic: String
    var points: [String]
    var ending: String?
}

/// 一次实时口语对话：WebSocket 连 Gemini Live，麦克风上行、考官语音下行，记下双方的转写。
@Observable
final class LiveSpeakingSession {
    enum Phase: Equatable { case idle, connecting, live, ended, failed(String) }

    let mode: SpeakingMode
    let topics: [SpeakingTopic]
    let startedAt = Date()
    let audioURL: URL
    let liveModel: String

    var phase: Phase = .idle
    var turns: [SpeakingTurn] = []
    var part: Int
    var cueCard: CueCard?
    var prepRemaining: Int?
    var talkRemaining: Int?
    var elapsed: TimeInterval = 0
    var inputLevel: Float = 0
    var outputLevel: Float = 0
    var examinerSpeaking = false
    var notice: String?
    /// 考官已经说完告别（界面显示「考试结束」）
    var examinerEnded = false
    /// 模型调了 end_test；真正结束要等它把告别那一轮说完
    @ObservationIgnored private var endRequested = false
    var echoCancel = false
    var totalTokens = 0

    @ObservationIgnored private let audio = SpeakingAudio()
    @ObservationIgnored private var ws: URLSessionWebSocketTask?
    @ObservationIgnored private var connection = 0
    @ObservationIgnored private var setupDone = false
    @ObservationIgnored private var audioStarted = false
    @ObservationIgnored private var resumeHandle: String?
    @ObservationIgnored private var reconnects = 0
    @ObservationIgnored private var useQueryKey = false
    @ObservationIgnored private var key = ""
    @ObservationIgnored private var tick: Timer?
    @ObservationIgnored private var prepCallId: String?
    @ObservationIgnored private var lastRole = ""
    @ObservationIgnored private let sendQueue = DispatchQueue(label: "speaking.send")
    @ObservationIgnored private var quietSince: Date?
    /// 考官调了 end_test：等这一轮说完（turnComplete）再收尾，免得把告别语截断；20 秒还没等到就不等了
    @ObservationIgnored private var endedAt: Date?
    @ObservationIgnored private var endTurnDone = false
    @ObservationIgnored private var spokeSinceEnd = false
    @ObservationIgnored var onFinished: (() -> Void)?
    /// 测试用：启动参数 -speakingFastTimers YES 把准备和陈述时间缩成几秒
    @ObservationIgnored private let prepSeconds = UserDefaults.standard.bool(forKey: "speakingFastTimers") ? 5 : 60
    @ObservationIgnored private let talkSeconds = UserDefaults.standard.bool(forKey: "speakingFastTimers") ? 8 : 120
    /// 测试用：启动参数 -speakingFakeAnswers <文件夹> 配合 -speakingFakeMic YES，
    /// 考官每说完一轮，就把文件夹里下一段录音（按文件名排序）当作你的回答送出去
    @ObservationIgnored private var fakeAnswers: [URL] = {
        guard let dir = UserDefaults.standard.string(forKey: "speakingFakeAnswers") else { return [] }
        let files = (try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: nil)) ?? []
        return files.filter { ["aiff", "wav", "m4a", "caf"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }()
    @ObservationIgnored private var examinerTurnDone = false

    init(mode: SpeakingMode, topics: [SpeakingTopic]) {
        self.mode = mode
        self.topics = topics
        self.part = mode.startPart
        self.liveModel = SpeakingSettings.liveModel
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        audioURL = Paths.speakingDir.appendingPathComponent("\(f.string(from: Date()))-\(mode.rawValue).m4a")
        audio.fakeInput = UserDefaults.standard.bool(forKey: "speakingFakeMic")
    }

    // MARK: 开始与结束

    func start() {
        guard phase == .idle else { return }
        phase = .connecting
        Task { @MainActor in
            guard let key = await Task.detached(operation: { Gemini.key() }).value else {
                phase = .failed("还没有填 Gemini API key：在设置 › AI 口语 里粘贴 key。")
                return
            }
            self.key = key
            if !audio.fakeInput {
                let granted = await AVCaptureDevice.requestAccess(for: .audio)
                guard granted else {
                    phase = .failed("没有麦克风权限：在 系统设置 › 隐私与安全性 › 麦克风 里打开 IELTS Studio，然后重试。")
                    return
                }
            }
            connect()
        }
    }

    /// 你按「结束」或考官说完再见后调用
    func finish() {
        guard phase == .live || phase == .connecting else { return }
        phase = .ended
        tick?.invalidate()
        tick = nil
        audio.stop()
        ws?.cancel(with: .normalClosure, reason: nil)
        ws = nil
        closeTalkTimer()
        onFinished?()
    }

    /// 放弃：不保存
    func abandon() {
        let wasRunning = phase == .live || phase == .connecting
        phase = .ended
        tick?.invalidate()
        audio.stop()
        ws?.cancel(with: .normalClosure, reason: nil)
        ws = nil
        if wasRunning { try? FileManager.default.removeItem(at: audioURL) }
    }

    /// 准备时间没用完也可以提前开始
    func skipPreparation() {
        guard prepRemaining != nil else { return }
        endPreparation()
    }

    var duration: TimeInterval { elapsed }

    // MARK: 连接

    private func connect() {
        connection += 1
        let current = connection
        setupDone = false
        var urlString = Gemini.liveURL
        if useQueryKey, var comps = URLComponents(string: urlString) {
            comps.queryItems = [URLQueryItem(name: "key", value: key)]
            urlString = comps.string ?? urlString
        }
        guard let url = URL(string: urlString) else { fail("实时对话地址无效"); return }
        var req = URLRequest(url: url)
        req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        let task = URLSession.shared.webSocketTask(with: req)
        task.maximumMessageSize = 16 * 1024 * 1024
        ws = task
        task.resume()
        send(["setup": setupMessage()], on: task)
        receive(task, connection: current)
    }

    private func setupMessage() -> [String: Any] {
        var gen: [String: Any] = ["responseModalities": ["AUDIO"]]
        let voice = SpeakingSettings.voice
        if !voice.isEmpty {
            gen["speechConfig"] = ["voiceConfig": ["prebuiltVoiceConfig": ["voiceName": voice]]]
        }
        var setup: [String: Any] = [
            "model": "models/\(liveModel)",
            "generationConfig": gen,
            "systemInstruction": ["parts": [["text": SpeakingPrompts.system(mode: mode, topics: topics)]]],
            "inputAudioTranscription": [String: Any](),
            "outputAudioTranscription": [String: Any](),
            "contextWindowCompression": ["slidingWindow": [String: Any]()],
            "sessionResumption": resumeHandle.map { ["handle": $0] } ?? [String: Any](),
            "realtimeInputConfig": ["automaticActivityDetection": ["silenceDurationMs": 800]],
        ]
        if mode.isExam { setup["tools"] = SpeakingPrompts.tools }
        return setup
    }

    private func send(_ obj: [String: Any], on task: URLSessionWebSocketTask? = nil) {
        guard let t = task ?? ws, let data = try? JSONSerialization.data(withJSONObject: obj),
              let s = String(data: data, encoding: .utf8) else { return }
        if obj["realtimeInput"] == nil { debugLog("send", obj) }
        sendQueue.async { t.send(.string(s)) { _ in } }
    }

    private func receive(_ task: URLSessionWebSocketTask, connection current: Int) {
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let msg):
                let data: Data?
                switch msg {
                case .string(let s): data = s.data(using: .utf8)
                case .data(let d): data = d
                @unknown default: data = nil
                }
                if let data, let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                    DispatchQueue.main.async { if current == self.connection { self.handle(obj) } }
                }
                self.receive(task, connection: current)
            case .failure(let error):
                let status = (task.response as? HTTPURLResponse)?.statusCode
                let reason = task.closeReason.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                DispatchQueue.main.async {
                    guard current == self.connection else { return }
                    self.connectionLost(error: error, status: status, reason: reason, code: task.closeCode)
                }
            }
        }
    }

    private func connectionLost(error: Error, status: Int?, reason: String, code: URLSessionWebSocketTask.CloseCode) {
        guard phase == .live || phase == .connecting else { return }
        // 握手被拒且还没试过网址里带 key：文档写的是网址参数，再试一次
        if !setupDone && !useQueryKey && (status == 401 || status == 403 || status == 400) {
            useQueryKey = true
            connect()
            return
        }
        if !setupDone && resumeHandle == nil {
            let detail = reason.isEmpty ? (status.map { "HTTP \($0)" } ?? error.localizedDescription) : reason
            fail(Self.explain(detail, code: code))
            return
        }
        if endRequested { finish(); return }
        guard reconnects < 4 else {
            fail("和 Gemini 的连接断开了（\(reason.isEmpty ? error.localizedDescription : reason)）。已录下的部分仍会保存和批改。")
            return
        }
        reconnects += 1
        notice = "连接中断，正在重新连接…"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.phase == .live else { return }
            self.connect()
        }
    }

    private static func explain(_ detail: String, code: URLSessionWebSocketTask.CloseCode) -> String {
        let d = detail.lowercased()
        if d.contains("api key") || d.contains("permission") || d.contains("401") || d.contains("403") {
            return "Gemini 拒绝了连接：API key 无效或没有权限（\(detail)）。"
        }
        if d.contains("quota") || d.contains("exhausted") || d.contains("429") {
            return "Gemini 额度或频率超限（\(detail)）。可以在 Google AI Studio 里查看用量。"
        }
        if d.contains("not found") || d.contains("not supported") || d.contains("model") {
            return "实时对话模型不可用（\(detail)）。在设置 › AI 口语 里点「检查」重新选模型。"
        }
        if d.contains("location") || d.contains("region") {
            return "当前地区不能用 Gemini 实时对话（\(detail)）。"
        }
        return "连不上 Gemini 实时对话（\(detail)）。请检查网络是否能访问 Google 的服务。"
    }

    private func fail(_ message: String) {
        let hadAudio = audioStarted
        phase = .failed(message)
        tick?.invalidate()
        audio.stop()
        ws?.cancel(with: .normalClosure, reason: nil)
        ws = nil
        // 已经开始对话的，录音和转写照常保存
        if hadAudio && turns.contains(where: { $0.role == "candidate" }) { onFinished?() }
    }

    // MARK: 服务器消息

    /// 测试用：启动参数 -speakingDebugLog <文件> 把收发的消息（不含音频数据）逐行记下来
    @ObservationIgnored private let debugLogURL = UserDefaults.standard.string(forKey: "speakingDebugLog").map { URL(fileURLWithPath: $0) }

    private func debugLog(_ dir: String, _ obj: [String: Any]) {
        guard let url = debugLogURL else { return }
        func strip(_ v: Any) -> Any {
            if let d = v as? [String: Any] {
                return d.reduce(into: [String: Any]()) { r, kv in r[kv.key] = kv.key == "data" ? "<\((kv.value as? String)?.count ?? 0)>" : strip(kv.value) }
            }
            if let a = v as? [Any] { return a.map(strip) }
            return v
        }
        var o = strip(obj) as? [String: Any] ?? [:]
        if dir == "recv", let sc = o["serverContent"] as? [String: Any], sc.keys.sorted() == ["modelTurn"] { return } // 纯音频块不记
        if o["setup"] != nil { o = ["setup": "…"] }
        o["_t"] = String(format: "%.1f", Date().timeIntervalSince(startedAt))
        o["_dir"] = dir
        guard let line = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]) else { return }
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(line + Data([10])); try? h.close() }
        else { try? (line + Data([10])).write(to: url) }
    }

    private func handle(_ obj: [String: Any]) {
        debugLog("recv", obj)
        if obj["setupComplete"] != nil { setupComplete() }
        if let sc = obj["serverContent"] as? [String: Any] { serverContent(sc) }
        if let tc = obj["toolCall"] as? [String: Any] {
            for call in tc["functionCalls"] as? [[String: Any]] ?? [] {
                toolCall(id: call["id"] as? String ?? "", name: call["name"] as? String ?? "",
                         args: call["args"] as? [String: Any] ?? [:])
            }
        }
        if let cancel = obj["toolCallCancellation"] as? [String: Any],
           let ids = cancel["ids"] as? [String], let pid = prepCallId, ids.contains(pid) {
            prepCallId = nil
            prepRemaining = nil
        }
        if let upd = obj["sessionResumptionUpdate"] as? [String: Any],
           upd["resumable"] as? Bool == true, let h = upd["newHandle"] as? String, !h.isEmpty {
            resumeHandle = h
        }
        if obj["goAway"] != nil, resumeHandle != nil {
            // 服务器要求换连接：用续接凭证开一条新连接，旧连接作废
            notice = "正在切换连接…"
            ws?.cancel(with: .normalClosure, reason: nil)
            connect()
        }
        if let usage = obj["usageMetadata"] as? [String: Any], let n = usage["totalTokenCount"] as? Int {
            totalTokens += n
        }
    }

    private func setupComplete() {
        setupDone = true
        notice = nil
        reconnects = 0
        guard !audioStarted else { return }
        audio.onChunk = { [weak self] data in self?.sendAudio(data) }
        do {
            try audio.start(recordTo: audioURL)
        } catch {
            fail("麦克风启动失败：\(error.localizedDescription)")
            return
        }
        audioStarted = true
        echoCancel = audio.echoCancel
        phase = .live
        if mode.isExam { note("Part \(part)") }
        send(["clientContent": ["turns": [["role": "user", "parts": [["text": SpeakingPrompts.kickoff(mode: mode)]]]],
                                "turnComplete": true]])
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.onTick() }
        RunLoop.main.add(t, forMode: .common)
        tick = t
    }

    private func sendAudio(_ data: Data) {
        guard setupDone, phase == .live else { return }
        send(["realtimeInput": ["audio": ["data": data.base64EncodedString(), "mimeType": "audio/pcm;rate=16000"]]])
    }

    private func serverContent(_ sc: [String: Any]) {
        // 考官已经说完告别：模型有时会再自己补一句「再见」，不播也不记
        if endTurnDone { return }
        if let turn = sc["modelTurn"] as? [String: Any] {
            for p in turn["parts"] as? [[String: Any]] ?? [] {
                if let inline = p["inlineData"] as? [String: Any], let b64 = inline["data"] as? String,
                   let data = Data(base64Encoded: b64) {
                    audio.play(pcm16: data)
                    turnSpoke = true
                    examinerTurnDone = true
                    if endRequested { spokeSinceEnd = true }
                }
            }
        }
        if let t = (sc["inputTranscription"] as? [String: Any])?["text"] as? String { append("candidate", t) }
        if let t = (sc["outputTranscription"] as? [String: Any])?["text"] as? String { append("examiner", t) }
        if sc["interrupted"] as? Bool == true { audio.flush(); turnInterrupted = true }
        if sc["turnComplete"] as? Bool == true { modelTurnComplete() }
    }

    /// 模型这一轮说没说话、有没有调 begin_part、有没有被你打断
    @ObservationIgnored private var turnSpoke = false
    @ObservationIgnored private var turnBeganPart = false
    @ObservationIgnored private var turnInterrupted = false

    private func modelTurnComplete() {
        // 告别那一轮说过话才算说完；只调了 end_test 没说话的话，等下一轮把告别说完。
        // 模型偶尔提前调 end_test、随后又问了一个问题：这时让考生答完，等考官下一轮不再提问时再收尾
        if endRequested, turnSpoke {
            let last = turns.last(where: { $0.role == "examiner" })?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !last.hasSuffix("?") { endTurnDone = true; examinerEnded = true }
        }
        if !turnSpoke, turnBeganPart, !turnInterrupted, !endRequested, prepCallId == nil {
            // 模型有时一轮里只调了 begin_part 就结束，一句话没说（开场最常见），考生会对着沉默的考官干等。
            // 这时提醒它开口
            send(["clientContent": ["turns": [["role": "user", "parts": [["text": SpeakingPrompts.speakNow]]]],
                                    "turnComplete": true]])
        }
        turnSpoke = false
        turnBeganPart = false
        turnInterrupted = false
    }

    private func append(_ role: String, _ text: String) {
        guard !text.isEmpty else { return }
        if lastRole == role, let i = turns.indices.last, turns[i].role == role {
            turns[i].text += text
        } else {
            // 只去掉开头的空白；结尾的空格是和下一段转写之间的词间隔，要保留
            let trimmed = String(text.drop(while: { $0.isWhitespace }))
            guard !trimmed.isEmpty else { return }
            turns.append(SpeakingTurn(role: role, text: trimmed, part: part, at: elapsed))
        }
        lastRole = role
    }

    private func note(_ text: String) {
        turns.append(SpeakingTurn(role: "note", text: text, part: part, at: elapsed))
        lastRole = "note"
    }

    // MARK: 工具调用

    private func toolCall(id: String, name: String, args: [String: Any]) {
        switch name {
        case "begin_part":
            turnBeganPart = true
            let p = (args["part"] as? Int) ?? Int(args["part"] as? Double ?? 0)
            if (1...3).contains(p), p != part {
                part = p
                note("Part \(p)")
            }
            if p != 2 { cueCard = nil; closeTalkTimer() }
            respond(id: id, name: name, result: ["result": "ok", "scheduling": "SILENT"])
        case "show_cue_card":
            if part != 2 { part = 2; note("Part 2") }
            let points = (args["points"] as? [Any])?.compactMap { $0 as? String } ?? []
            cueCard = CueCard(topic: args["topic"] as? String ?? "", points: points, ending: args["ending"] as? String)
            note("题卡：\(cueCard?.topic ?? "")")
            prepCallId = id
            prepRemaining = prepSeconds
        case "end_test":
            endRequested = true
            endedAt = Date()
            closeTalkTimer()
            respond(id: id, name: name, result: ["result": "ok", "scheduling": "SILENT"])
        default:
            respond(id: id, name: name, result: ["result": "unknown function"])
        }
    }

    private func respond(id: String, name: String, result: [String: Any]) {
        send(["toolResponse": ["functionResponses": [["id": id, "name": name, "response": result]]]])
    }

    private func endPreparation() {
        prepRemaining = nil
        guard let id = prepCallId else { return }
        prepCallId = nil
        examinerTurnDone = false   // 测试用的假回答要等考官说「开始」之后再送
        respond(id: id, name: "show_cue_card", result: ["result": SpeakingPrompts.prepDone])
        talkRemaining = talkSeconds
    }

    private func closeTalkTimer() {
        talkRemaining = nil
        prepRemaining = nil
    }

    // MARK: 计时

    @ObservationIgnored private var lastSecond = 0

    private func onTick() {
        guard phase == .live else { return }
        elapsed = Date().timeIntervalSince(startedAt)
        let lv = audio.levels
        inputLevel = inputLevel * 0.6 + lv.input * 0.4
        outputLevel = outputLevel * 0.6 + lv.output * 0.4
        let speaking = audio.examinerSpeaking
        if speaking != examinerSpeaking { examinerSpeaking = speaking }
        if speaking { quietSince = nil } else if quietSince == nil { quietSince = Date() }
        let quiet = quietSince.map { Date().timeIntervalSince($0) } ?? 0
        if examinerTurnDone, quiet > 1.5, !endTurnDone, prepRemaining == nil, !fakeAnswers.isEmpty, !audio.fakeSpeaking {
            examinerTurnDone = false
            audio.speakFake(contentsOf: fakeAnswers.removeFirst())
        }

        let sec = Int(elapsed)
        if sec != lastSecond {
            lastSecond = sec
            if speaking {
                // 考官还在说话（比如念完题卡说明才说「开始准备」）：准备和陈述计时都先不走
            } else if let r = prepRemaining {
                if r <= 1 { endPreparation() } else { prepRemaining = r - 1 }
            } else if let r = talkRemaining {
                if r <= 1 {
                    talkRemaining = nil
                    send(["clientContent": ["turns": [["role": "user", "parts": [["text": SpeakingPrompts.timeUp]]]],
                                            "turnComplete": true]])
                } else {
                    talkRemaining = r - 1
                }
            }
        }
        // 考官说完再见：等语音播完再收尾
        if endRequested, quiet > 1.2,
           endTurnDone || (!spokeSinceEnd && Date().timeIntervalSince(endedAt ?? .distantPast) > 20) {
            finish()
        }
    }
}
