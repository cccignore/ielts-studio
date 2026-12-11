import Foundation

/// 学习记录备份：做题、错题、单词本、笔记、作文和批改都在 study.db 里。
/// 每天第一次打开时用 VACUUM INTO 拷一份一致的快照到 iCloud 云盘（没有就放“文稿”），保留最近 14 份。
enum Backup {
    static let keep = 14
    static let interval: TimeInterval = 20 * 3600
    private static let queue = DispatchQueue(label: "study.backup", qos: .utility)
    private static let lastKey = "lastBackupAt"

    static var iCloudRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
    }

    static var usesICloud: Bool { FileManager.default.fileExists(atPath: iCloudRoot.path) }

    static var folder: URL {
        let base = usesICloud ? iCloudRoot
            : FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents", isDirectory: true)
        return base.appendingPathComponent("IELTS Studio 备份", isDirectory: true)
    }

    static var lastAt: Date? {
        let t = UserDefaults.standard.double(forKey: lastKey)
        return t > 0 ? Date(timeIntervalSince1970: t) : nil
    }

    struct Item: Identifiable, Hashable {
        var url: URL
        var date: Date
        var size: Int64
        var id: URL { url }
    }

    /// 已有的备份，新的在前
    static func items() -> [Item] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey])
        else { return [] }
        return urls.filter { $0.lastPathComponent.hasPrefix("study-") && $0.pathExtension == "db" }
            .map { u in
                let v = try? u.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                return Item(url: u, date: v?.contentModificationDate ?? .distantPast, size: Int64(v?.fileSize ?? 0))
            }
            .sorted { $0.url.lastPathComponent > $1.url.lastPathComponent }
    }

    /// 距上次备份超过 20 小时才备份
    static func runIfNeeded() {
        if let last = lastAt, Date().timeIntervalSince(last) < interval { return }
        run(completion: nil)
    }

    /// 立即备份一次，完成后在主线程回调结果
    static func run(completion: ((Result<URL, Error>) -> Void)?) {
        queue.async {
            let r = Result { try snapshot() }
            if case .success = r { UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastKey) }
            if let completion { DispatchQueue.main.async { completion(r) } }
        }
    }

    private static func snapshot() throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let day = Date().formatted(.iso8601.year().month().day().dateSeparator(.dash))
        let target = folder.appendingPathComponent("study-\(day).db")
        let partial = folder.appendingPathComponent(".study-\(day).db.partial")
        try? fm.removeItem(at: partial)
        // 单独开一个连接做快照，不占用界面用的连接
        let db = try SQLiteDB(path: Paths.studyDB.path)
        try db.execute("VACUUM INTO ?", [partial.path])
        if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
        try fm.moveItem(at: partial, to: target)
        // 轮换：只留最近 keep 份
        for old in items().dropFirst(keep) { try? fm.removeItem(at: old.url) }
        return target
    }
}
