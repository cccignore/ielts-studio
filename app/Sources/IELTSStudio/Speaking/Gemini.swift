import Foundation

/// Gemini API（Google AI Studio 的 API key）：列出模型、批改用的 generateContent、实时对话的 WebSocket 地址。
/// key 只放在请求头 x-goog-api-key 里，不拼进网址。
enum Gemini {
    /// 启动参数 -geminiRestURL / -geminiLiveURL 可以指向本地模拟服务器，测试时用
    static var restBase: String {
        UserDefaults.standard.string(forKey: "geminiRestURL") ?? "https://generativelanguage.googleapis.com/v1beta"
    }
    static var liveURL: String {
        UserDefaults.standard.string(forKey: "geminiLiveURL")
            ?? "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"
    }

    /// 文档里推荐的实时语音模型；模型列表取不到时用它
    static let defaultLiveModel = "gemini-4-live"

    struct Failure: LocalizedError {
        var message: String
        /// 模型返回了内容但格式不对时，原文留着方便排查
        var raw: String?
        var errorDescription: String? { message }
    }

    struct Model: Hashable {
        var name: String          // 不带 models/ 前缀
        var displayName: String
        var methods: [String]
    }

    static func key() -> String? {
        // 测试：指向本机模拟服务器时用启动参数给的假 key，不碰钥匙串
        if restBase.hasPrefix("http://127.0.0.1"), let k = UserDefaults.standard.string(forKey: "speakingTestKey") { return k }
        return Keychain.gemini.read()
    }

    // MARK: 模型

    static func listModels(key: String) async throws -> [Model] {
        var all: [Model] = []
        var pageToken: String?
        repeat {
            var comps = URLComponents(string: restBase + "/models")!
            comps.queryItems = [URLQueryItem(name: "pageSize", value: "1000")]
                + (pageToken.map { [URLQueryItem(name: "pageToken", value: $0)] } ?? [])
            let obj = try await request(comps.url!, key: key, body: nil)
            for m in obj["models"] as? [[String: Any]] ?? [] {
                let name = (m["name"] as? String ?? "").replacingOccurrences(of: "models/", with: "")
                all.append(Model(name: name, displayName: m["displayName"] as? String ?? name,
                                 methods: m["supportedGenerationMethods"] as? [String] ?? []))
            }
            pageToken = obj["nextPageToken"] as? String
        } while pageToken?.isEmpty == false
        return all
    }

    /// 实时对话模型：优先 gemini-4-live，其次名字里带 live 的通用对话模型（排除翻译、转写）
    static func pickLive(_ models: [Model]) -> String? {
        let live = models.filter {
            ($0.methods.contains("bidiGenerateContent") || $0.name.contains("live"))
                && !$0.name.contains("translate") && !$0.name.contains("transcribe")
        }
        if live.contains(where: { $0.name == defaultLiveModel }) { return defaultLiveModel }
        return live.map(\.name).sorted(by: versionOrder).last
    }

    /// 批改模型：能 generateContent 的通用模型，优先 latest 别名，其次版本号最高的 flash
    static func pickGrader(_ models: [Model]) -> String? {
        let skip = ["live", "tts", "image", "embedding", "transcribe", "translate", "veo", "imagen", "aqa", "lite", "gemma", "robotics", "computer"]
        let usable = models.filter { m in
            m.methods.contains("generateContent") && m.name.hasPrefix("gemini") && !skip.contains { m.name.contains($0) }
        }
        for alias in ["gemini-flash-latest", "gemini-pro-latest"] where usable.contains(where: { $0.name == alias }) {
            return alias
        }
        let stable = usable.filter { !$0.name.contains("preview") && !$0.name.contains("exp") }
        let pool = stable.isEmpty ? usable : stable
        let flash = pool.filter { $0.name.contains("flash") }
        return (flash.isEmpty ? pool : flash).map(\.name).sorted(by: versionOrder).last
    }

    /// 按名字里的版本号比较（gemini-2.5-flash < gemini-4-neon）
    private static func versionOrder(_ a: String, _ b: String) -> Bool {
        func v(_ s: String) -> Double {
            guard let r = s.range(of: "\\d+(\\.\\d+)?", options: .regularExpression) else { return 0 }
            return Double(s[r]) ?? 0
        }
        return v(a) == v(b) ? a < b : v(a) < v(b)
    }

    // MARK: 生成

    /// 调用 generateContent，返回第一段文字。parts 按接口格式给（text / inlineData）
    static func generate(model: String, key: String, system: String, parts: [[String: Any]],
                         json: Bool = true, timeout: TimeInterval = 180, extra: [String: Any] = [:]) async throws -> String {
        guard let url = URL(string: restBase + "/models/\(model):generateContent") else {
            throw Failure(message: "模型名无效：\(model)")
        }
        var config: [String: Any] = ["temperature": 0.4]
        if json { config["responseMimeType"] = "application/json" }
        config.merge(extra) { _, new in new }
        let body: [String: Any] = [
            "systemInstruction": ["parts": [["text": system]]],
            "contents": [["role": "user", "parts": parts]],
            "generationConfig": config,
        ]
        let obj = try await request(url, key: key, body: body, timeout: timeout)
        let cands = obj["candidates"] as? [[String: Any]] ?? []
        let text = cands.first.flatMap { ($0["content"] as? [String: Any])?["parts"] as? [[String: Any]] }?
            .compactMap { $0["text"] as? String }.joined() ?? ""
        let finish = cands.first?["finishReason"] as? String
        if text.isEmpty {
            let reason = finish ?? ((obj["promptFeedback"] as? [String: Any])?["blockReason"] as? String) ?? "空回复"
            throw Failure(message: "模型没有返回内容（\(reason)）")
        }
        if finish == "MAX_TOKENS" {
            throw Failure(message: "模型的回答太长，被截断了。", raw: text)
        }
        return text
    }

    private static func request(_ url: URL, key: String, body: [String: Any]?, timeout: TimeInterval = 30) async throws -> [String: Any] {
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        if let body {
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        // 服务器忙（503 等）时等一会儿再试，最多再试三次
        let waits: [UInt64] = [3, 8, 15]
        var attempt = 0
        while true {
            let data: Data, resp: URLResponse
            do { (data, resp) = try await URLSession.shared.data(for: req) } catch {
                throw Failure(message: "连不上 Gemini 服务：\(error.localizedDescription)")
            }
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            if (200..<300).contains(status) { return obj }
            if [500, 502, 503, 504].contains(status), attempt < waits.count {
                try await Task.sleep(nanoseconds: waits[attempt] * 1_000_000_000)
                attempt += 1
                continue
            }
            throw failure(status: status, obj: obj)
        }
    }

    static func failure(status: Int, obj: [String: Any]) -> Failure {
        let err = obj["error"] as? [String: Any] ?? [:]
        let msg = err["message"] as? String ?? ""
        let st = err["status"] as? String ?? ""
        switch (status, st) {
        case (400, _) where msg.lowercased().contains("api key"), (401, _), (403, "PERMISSION_DENIED"):
            return Failure(message: "API key 无效或没有权限（\(msg.isEmpty ? "HTTP \(status)" : msg)）")
        case (429, _), (_, "RESOURCE_EXHAUSTED"):
            return Failure(message: "额度或频率超限，请稍后再试，或在 Google AI Studio 里查看用量（\(msg)）")
        case (400, "FAILED_PRECONDITION"):
            return Failure(message: "当前地区或账号还不能用这个接口（\(msg)）")
        default:
            return Failure(message: "Gemini 返回错误 HTTP \(status)\(msg.isEmpty ? "" : "：\(msg)")")
        }
    }
}

/// 口语设置：key 存钥匙串，其余存偏好设置
enum SpeakingSettings {
    static var liveModel: String {
        let s = UserDefaults.standard.string(forKey: "speakingLiveModel") ?? ""
        return s.isEmpty ? (UserDefaults.standard.string(forKey: "speakingLiveModelAuto") ?? Gemini.defaultLiveModel) : s
    }
    static var graderModel: String? {
        let s = UserDefaults.standard.string(forKey: "speakingGraderModel") ?? ""
        return s.isEmpty ? UserDefaults.standard.string(forKey: "speakingGraderModelAuto") : s
    }
    static var voice: String { UserDefaults.standard.string(forKey: "speakingVoice") ?? "" }

    /// 取模型列表，记下自动选出的实时模型和批改模型。返回一行说明
    static func detect(key: String) async throws -> String {
        let models = try await Gemini.listModels(key: key)
        let live = Gemini.pickLive(models)
        let grader = Gemini.pickGrader(models)
        let d = UserDefaults.standard
        if let live { d.set(live, forKey: "speakingLiveModelAuto") }
        if let grader { d.set(grader, forKey: "speakingGraderModelAuto") }
        d.set(Date().timeIntervalSince1970, forKey: "speakingModelsCheckedAt")
        return "实时对话：\(live ?? "\(Gemini.defaultLiveModel)（列表里没找到，按默认）")；批改：\(grader ?? "没找到可用模型")"
    }
}
