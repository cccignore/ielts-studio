import Foundation

/// 登录凭证和 API key 存在登录钥匙串里。
/// 读写都经过 /usr/bin/security：同步脚本也用它读取，条目的访问控制只信任这一个系统程序，
/// App 重新编译、签名变化后也不会弹出钥匙串授权框。凭证只经标准输入传给 security，不出现在进程参数里。
struct KeychainItem {
    let service: String
    let label: String

    @discardableResult
    private func security(_ args: [String], input: String? = nil) -> (status: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        let inPipe = input == nil ? nil : Pipe()
        if let inPipe { p.standardInput = inPipe }
        do { try p.run() } catch { return (-1, "") }
        if let inPipe, let input {
            inPipe.fileHandleForWriting.write(Data(input.utf8))
            try? inPipe.fileHandleForWriting.close()
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    /// 钥匙串里有没有这一条（只读属性，不读凭证本身）
    func exists() -> Bool {
        security(["find-generic-password", "-s", service]).status == 0
    }

    func read() -> String? {
        let r = security(["find-generic-password", "-s", service, "-w"])
        let t = r.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return r.status == 0 && !t.isEmpty ? t : nil
    }

    func save(account: String, secret: String) -> Bool {
        let unsafe = CharacterSet(charactersIn: "\"\\\n\r")
        guard !secret.isEmpty, account.rangeOfCharacter(from: unsafe) == nil,
              secret.rangeOfCharacter(from: unsafe) == nil else { return false }
        delete()
        security(["-i"], input: "add-generic-password -s \(service) -a \"\(account)\" -l \"\(label)\" -w \"\(secret)\"\n")
        return read() == secret
    }

    func delete() {
        // 同一个服务名下可能有多条（换过账号），逐条删掉
        for _ in 0..<5 {
            if security(["delete-generic-password", "-s", service]).status != 0 { break }
        }
    }
}

enum Keychain {
    /// 题库账号的登录凭证；同步脚本按这个服务名读取
    static let bank = KeychainItem(service: "local.ieltsstudio.9fnnn", label: "IELTS Studio 题库登录")
    /// Gemini API key，口语对话用
    static let gemini = KeychainItem(service: "local.ieltsstudio.gemini", label: "IELTS Studio Gemini API key")
}

/// 题库账号接口：邮箱验证码登录（没有账号时自动注册）、密码登录
enum JiufenAPI {
    static let base = "https://www.9fnnn.com/api"

    struct Failure: LocalizedError {
        var code: String
        var message: String
        var errorDescription: String? { message }
    }

    private static let messages: [String: String] = [
        "EMAIL_CODE_INVALID": "验证码不对，请检查后重试。",
        "EMAIL_CODE_EXPIRED": "验证码已过期，请重新发送。",
        "EMAIL_CODE_RATE_LIMITED": "请求太频繁，请过一小时左右再试。",
        "EMAIL_CODE_COOLDOWN": "请求太频繁，请 60 秒后再试。",
        "EMAIL_CODE_ATTEMPTS_EXHAUSTED": "验证码尝试次数过多，请重新发送。",
        "EMAIL_CODE_SERVICE_UNAVAILABLE": "验证码服务暂时不可用，请稍后重试。",
        "USER_AUTH_SERVICE_UNAVAILABLE": "账号服务暂时不可用，请稍后重试。",
    ]
    private static let aliases: [String: String] = [
        "429": "EMAIL_CODE_RATE_LIMITED", "RATE_LIMIT": "EMAIL_CODE_RATE_LIMITED",
        "RATE_LIMITED": "EMAIL_CODE_RATE_LIMITED", "TOO_MANY_REQUESTS": "EMAIL_CODE_RATE_LIMITED",
        "COOLDOWN": "EMAIL_CODE_COOLDOWN",
    ]

    /// 发验证码时带的客户端标识，每台电脑生成一次
    static var clientID: String {
        let key = "jiufenClientID"
        if let id = UserDefaults.standard.string(forKey: key) { return id }
        let id = "ieltsstudio-" + UUID().uuidString.lowercased()
        UserDefaults.standard.set(id, forKey: key)
        return id
    }

    static func sendCode(email: String) async throws {
        _ = try await request("POST", "/user-auth/v1/email-code/send", body: ["email": email, "purpose": "login"],
                              headers: ["X-XXGG-Client-Id": clientID])
    }

    static func login(email: String, code: String) async throws -> Any? {
        try await request("POST", "/user-auth/v1/email-code/login", body: ["email": email, "code": code])
    }

    static func login(email: String, password: String) async throws -> Any? {
        try await request("POST", "/listen/user/v1/login", body: ["email": email, "password": password])
    }

    static func token(from data: Any?) -> String? {
        if let s = data as? String, !s.isEmpty { return s }
        guard let d = data as? [String: Any] else { return nil }
        return ["token", "accessToken", "studentToken"].lazy.compactMap { d[$0] as? String }.first { !$0.isEmpty }
    }

    static func displayName(from data: Any?) -> String? {
        guard let d = data as? [String: Any],
              let u = ["user", "wxUser", "student", "userInfo"].lazy.compactMap({ d[$0] as? [String: Any] }).first
        else { return nil }
        return ["nickname", "nickName", "displayName", "name"].lazy.compactMap { u[$0] as? String }.first { !$0.isEmpty }
    }

    private static func string(_ v: Any?) -> String {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return ""
    }

    private static func request(_ method: String, _ path: String, body: [String: Any],
                                headers: [String: String] = [:]) async throws -> Any? {
        guard let url = URL(string: base + path) else { throw Failure(code: "URL", message: "地址无效") }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data: Data, resp: URLResponse
        do { (data, resp) = try await URLSession.shared.data(for: req) } catch {
            throw Failure(code: "NETWORK", message: "网络连接失败，请检查网络后重试。")
        }
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        if let obj, string(obj["code"]) == "200" { return obj["data"] }
        throw failure(status: status, payload: obj)
    }

    private static func failure(status: Int, payload: [String: Any]?) -> Failure {
        let p = payload ?? [:]
        let d = p["data"] as? [String: Any] ?? [:]
        let msg = string(p["msg"] ?? p["message"])
        let candidates = [string(d["error"]), string(d["businessCode"]), msg, string(p["code"]), String(status)]
        for c in candidates where !c.isEmpty {
            let key = aliases[c] ?? c
            if let text = messages[key] { return Failure(code: key, message: text) }
        }
        let code = candidates.first { !$0.isEmpty } ?? ""
        // 后端的说明文字（比如密码错误）直接显示；只给了错误码时附上错误码
        if !msg.isEmpty && msg.range(of: "^[A-Z0-9_]+$", options: .regularExpression) == nil {
            return Failure(code: code, message: msg)
        }
        return Failure(code: code, message: "登录失败（\(code.isEmpty ? "HTTP \(status)" : code)），请稍后重试。")
    }
}

/// App 内的题库账号状态
@Observable
final class AccountService {
    /// 钥匙串里有本 App 保存的登录
    var signedIn = false
    var email: String? = UserDefaults.standard.string(forKey: "jiufenEmail")
    var displayName: String? = UserDefaults.standard.string(forKey: "jiufenName")
    /// 最近一次在 App 里登录的时间，格式与同步脚本记录的时间一致，用来判断登录失效提示是否已经过时
    var lastLoginAt: String? = UserDefaults.standard.string(forKey: "jiufenLoginAt")

    /// 本机装过题库的桌面客户端并登录过；同步脚本在 App 没有登录时会用它的登录状态
    var officialClientFound: Bool {
        FileManager.default.fileExists(atPath: FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/xxgg-electron/Local Storage/leveldb").path)
    }

    func refresh() {
        DispatchQueue.global(qos: .utility).async {
            let has = Keychain.bank.exists()
            DispatchQueue.main.async { self.signedIn = has }
        }
    }

    func sendCode(email: String) async throws {
        try await JiufenAPI.sendCode(email: email)
    }

    func login(email: String, code: String) async throws {
        try await finish(email: email, data: JiufenAPI.login(email: email, code: code))
    }

    func login(email: String, password: String) async throws {
        try await finish(email: email, data: JiufenAPI.login(email: email, password: password))
    }

    private func finish(email: String, data: Any?) async throws {
        guard let token = JiufenAPI.token(from: data) else {
            throw JiufenAPI.Failure(code: "NO_TOKEN", message: "登录成功，但服务器没有返回登录凭证，请稍后重试。")
        }
        let saved = await Task.detached(priority: .userInitiated) { Keychain.bank.save(account: email, secret: token) }.value
        guard saved else {
            throw JiufenAPI.Failure(code: "KEYCHAIN", message: "登录成功，但没能写入钥匙串。请确认登录钥匙串已解锁后重试。")
        }
        let name = JiufenAPI.displayName(from: data)
        let at = Self.stamp.string(from: Date())
        await MainActor.run {
            self.signedIn = true
            self.email = email
            self.displayName = name
            self.lastLoginAt = at
            let d = UserDefaults.standard
            d.set(email, forKey: "jiufenEmail")
            d.set(name, forKey: "jiufenName")
            d.set(at, forKey: "jiufenLoginAt")
        }
    }

    func logout() {
        signedIn = false
        DispatchQueue.global(qos: .userInitiated).async { Keychain.bank.delete() }
    }

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()
}
