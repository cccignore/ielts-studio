import Foundation

/// 调用同步引擎（ieltsync.py），并定期读取题库状态。
@Observable
final class SyncService {
    var isRunning = false
    var log: [String] = []
    var status = BankStatus()
    var lastError: String?
    var onFinish: (() -> Void)?

    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastSignature = ""
    @ObservationIgnored private let pollQueue = DispatchQueue(label: "sync.poll", qos: .utility)
    /// 只在 pollQueue 上用的读连接
    @ObservationIgnored private var pollDB: SQLiteDB?
    @ObservationIgnored private var pollIdentity: String?
    /// 同步进行中题库每隔几秒就变一次；页面最多 2 分钟刷新一次，避免列表频繁重载
    @ObservationIgnored private var lastNotify = Date.distantPast
    @ObservationIgnored private var pendingNotify = false

    var scriptInstalled: Bool { FileManager.default.fileExists(atPath: Paths.syncScript.path) }

    /// 每 20 秒在后台读一次题库状态；只有变化时才回到主线程更新界面
    func startPolling(bank: BankStore, onChange: @escaping (Bool) -> Void) {
        status = bank.status()
        lastSignature = Self.signature(status)
        let tick = { [weak self] in
            guard let self else { return }
            self.pollQueue.async {
                let id = BankStore.fileIdentity()
                if id != self.pollIdentity || self.pollDB == nil {
                    self.pollDB = id == nil ? nil : try? SQLiteDB(path: Paths.bankDB.path)
                    self.pollIdentity = id
                }
                let s = BankStore.status(db: self.pollDB)
                DispatchQueue.main.async {
                    // 题库文件被整个替换（比如重建）时，主连接也重新打开
                    if id != bank.openedIdentity { bank.reopen() }
                    if s != self.status { self.status = s }
                    let sig = Self.signature(s)
                    if sig != self.lastSignature {
                        self.lastSignature = sig
                        self.pendingNotify = true
                    }
                    let quiet = Date().timeIntervalSince(self.lastNotify) >= 120 || !self.isRunning && s.runningSince == nil
                    if self.pendingNotify && quiet {
                        self.pendingNotify = false
                        self.lastNotify = Date()
                        bank.invalidateCaches()
                        onChange(true)
                    }
                }
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { _ in tick() }
        timer?.tolerance = 5
    }

    private static func signature(_ s: BankStatus) -> String {
        "\(s.content)-\(s.answers)-\(s.units.sorted { $0.key < $1.key })-\(s.lastRunAt ?? "")"
    }

    /// mode: sync（完整同步）/ catalog / answers / recheck
    func run(_ args: [String], completion: ((Bool) -> Void)? = nil) {
        guard !isRunning else { completion?(false); return }
        guard scriptInstalled else {
            lastError = "没有找到同步引擎：\(Paths.syncScript.path)。请用 scripts/build_app.sh 重新安装 App，它会自带同步引擎。"
            completion?(false)
            return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = ["-I", Paths.syncScript.path] + args
        let pipe = Pipe()
        p.standardError = pipe
        p.standardOutput = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            guard !data.isEmpty, let s = String(data: data, encoding: .utf8) else { return }
            let lines = s.split(separator: "\n").map(String.init)
            DispatchQueue.main.async {
                self?.log.append(contentsOf: lines)
                if let c = self?.log.count, c > 400 { self?.log.removeFirst(c - 400) }
            }
        }
        p.terminationHandler = { [weak self] proc in
            pipe.fileHandleForReading.readabilityHandler = nil
            DispatchQueue.main.async {
                self?.isRunning = false
                let ok = proc.terminationStatus == 0
                if !ok { self?.lastError = self?.log.last }
                self?.onFinish?()
                completion?(ok)
            }
        }
        do {
            isRunning = true
            lastError = nil
            log.append("▶︎ ieltsync \(args.joined(separator: " "))")
            try p.run()
            process = p
        } catch {
            isRunning = false
            lastError = error.localizedDescription
            completion?(false)
        }
    }

    func cancel() { process?.terminate() }

    func tailLogFile(lines: Int = 80) -> [String] {
        guard let s = try? String(contentsOf: Paths.syncLog, encoding: .utf8) else { return [] }
        return Array(s.split(separator: "\n").suffix(lines).map(String.init))
    }
}
