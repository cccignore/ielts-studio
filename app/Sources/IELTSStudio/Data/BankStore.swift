import Foundation

enum Paths {
    static let dataDir: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/IELTSStudio", isDirectory: true)
    static var bankDB: URL { dataDir.appendingPathComponent("bank.db") }
    static var studyDB: URL { dataDir.appendingPathComponent("study.db") }
    static var audioDir: URL { dataDir.appendingPathComponent("audio", isDirectory: true) }
    static var syncScript: URL { dataDir.appendingPathComponent("sync/ieltsync.py") }
    static var syncLog: URL { dataDir.appendingPathComponent("logs/sync.log") }
    static var speakingDir: URL { dataDir.appendingPathComponent("speaking", isDirectory: true) }

    static func ensure() {
        try? FileManager.default.createDirectory(at: audioDir, withIntermediateDirectories: true)
    }
}

// MARK: - 题库目录模型

enum Channel: String, CaseIterable, Identifiable {
    case listening, reading, writing
    var id: String { rawValue }
    var title: String {
        switch self {
        case .listening: return "听力"
        case .reading: return "阅读"
        case .writing: return "写作"
        }
    }
    var symbol: String {
        switch self {
        case .listening: return "headphones"
        case .reading: return "book.pages"
        case .writing: return "pencil.and.scribble"
        }
    }
}

struct AlbumInfo: Identifiable, Hashable {
    var id: String
    var kind: String
    var channel: String
    var title: String
    var unitCount: Int
    var order: Int
}

struct UnitSummary: Identifiable, Hashable {
    var id: String
    var channel: String
    var title: String
    var titleZh: String?
    var partNo: String?
    var taskType: String?
    var heat: Int?
    var cardBody: String?
    var thumbnail: URL?
    var tagColor: String?
    var hasContent: Bool
    var hasAnswers: Bool
    var entryMode: String? = nil
    var entryLabel: String? = nil
    var entryURL: URL? = nil

    /// 回忆梗概：官方只提供一个外部链接（答案句/答案词），没有可做的题目内容
    var isMemoryLink: Bool { entryMode == "memory_link" }

    /// 与官方 app 一致：只打开 http/https 且不带账号密码的链接
    var safeEntryURL: URL? {
        guard let u = entryURL, let s = u.scheme?.lowercased(), s == "http" || s == "https",
              u.user == nil, u.password == nil else { return nil }
        return u
    }

    /// 单元 ID 是 snowflake，取出其中的创建时间
    var createdAt: Date? {
        guard let n = Int64(id) else { return nil }
        let ms = (n >> 22) + 1_288_834_974_657
        return Date(timeIntervalSince1970: Double(ms) / 1000)
    }

    var isNew: Bool {
        guard let d = createdAt else { return false }
        return Date().timeIntervalSince(d) < 30 * 86400
    }
}

struct HotRow: Identifiable, Hashable {
    var id: String
    var title: String
    var titleZh: String?
    var partNo: String?
    var rank: Int
    var previousRank: Int?
    var heat: Int?
    var slot: String
    var channel: String
}

struct SyncEvent: Identifiable, Hashable {
    var id: Int
    var at: String
    var kind: String
    var unitId: String?
    var detail: String?
}

struct BankStatus: Equatable {
    var units: [String: Int] = [:]
    var content = 0
    var answers = 0
    var answersToday = 0
    var lastRunAt: String?
    var lastRunStatus: String?
    var runningSince: String?
    var authError: String?
    /// 同步时遇到的账号权限不足（错误码，逗号分隔存在 meta 里）
    var entitlementMissing: [String] = []
}

// MARK: - 题库只读访问

final class BankStore {
    private var db: SQLiteDB?
    /// 打开时题库文件的身份（inode），文件被整个替换时才需要重新打开
    private(set) var openedIdentity: String?
    /// 题目列表缓存：切页面时不用每次重新查和解析
    private var unitsCache: [String: [UnitSummary]] = [:]

    init() { reopen() }

    /// A separate connection for building recommendations off the main thread.
    init(readOnlyAt path: String) throws {
        db = try SQLiteDB(path: path, readOnly: true)
    }

    func reopen() {
        unitsCache = [:]
        openedIdentity = Self.fileIdentity()
        guard FileManager.default.fileExists(atPath: Paths.bankDB.path) else { db = nil; return }
        db = try? SQLiteDB(path: Paths.bankDB.path)
        migrate()
    }

    /// 题库内容有变化时清掉缓存
    func invalidateCaches() { unitsCache = [:] }

    static func fileIdentity() -> String? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: Paths.bankDB.path) else { return nil }
        return "\(a[.systemFileNumber] ?? 0)-\(a[.systemNumber] ?? 0)"
    }

    /// 与同步脚本相同的迁移：units 表补上入口类型列（回忆梗概单元用）
    private func migrate() {
        guard let db, let cols = try? db.query("PRAGMA table_info(units)") else { return }
        let names = Set(cols.compactMap { $0.string("name") })
        guard !names.isEmpty else { return }
        var added = false
        for col in ["entry_mode", "entry_label", "entry_url"] where !names.contains(col) {
            _ = try? db.execute("ALTER TABLE units ADD COLUMN \(col) TEXT")
            added = true
        }
        // 新增列后让下一次同步完整拉一遍目录，回填入口类型
        if added { _ = try? db.execute("DELETE FROM meta WHERE key='directory_hash'") }
    }

    var isReady: Bool {
        if db == nil { reopen() }
        return (db?.scalar("SELECT COUNT(*) FROM units") as Int?) ?? 0 > 0
    }

    private func rows(_ sql: String, _ params: [Any?] = []) -> [SQLiteDB.Row] {
        if db == nil { reopen() }
        return (try? db?.query(sql, params)) ?? []
    }

    func albums() -> [AlbumInfo] {
        rows("SELECT album_id, kind, channel, title, unit_count, display_order FROM albums WHERE active=1 ORDER BY kind, display_order")
            .map { r in
                AlbumInfo(id: r.string("album_id") ?? "", kind: r.string("kind") ?? "", channel: r.string("channel") ?? "",
                          title: r.string("title") ?? "", unitCount: r.int("unit_count") ?? 0, order: r.int("display_order") ?? 0)
            }
    }

    private static let unitColumns = """
        u.unit_id, u.channel, u.title, u.title_zh, u.part_no, u.task_type,
        u.entry_mode, u.entry_label, u.entry_url,
        EXISTS(SELECT 1 FROM unit_content c WHERE c.unit_id=u.unit_id) AS has_content,
        EXISTS(SELECT 1 FROM answers a WHERE a.unit_id=u.unit_id AND a.attempt_id IS NOT NULL) AS has_answers
        """

    private func summary(_ r: SQLiteDB.Row, info: String?) -> UnitSummary {
        var s = UnitSummary(id: r.string("unit_id") ?? "", channel: r.string("channel") ?? "", title: r.string("title") ?? "",
                            titleZh: r.string("title_zh"), partNo: r.string("part_no"), taskType: r.string("task_type"),
                            heat: nil, cardBody: nil, thumbnail: nil, tagColor: nil,
                            hasContent: (r.int("has_content") ?? 0) != 0, hasAnswers: (r.int("has_answers") ?? 0) != 0,
                            entryMode: r.string("entry_mode"), entryLabel: r.string("entry_label"),
                            entryURL: r.string("entry_url").flatMap(URL.init(string:)))
        if let info, let d = info.data(using: .utf8), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            s.heat = j["sevenDayReportTotal"] as? Int
            s.cardBody = j["cardBodyText"] as? String
            s.tagColor = j["topicTagColor"] as? String
            if s.partNo == nil { s.partNo = j["partNo"] as? String }
            if let m = j["materialThumbnail"] as? [String: Any] {
                s.thumbnail = ((m["thumbnailUrl"] as? String) ?? (m["url"] as? String)).flatMap(URL.init(string:))
            }
        }
        return s
    }

    func units(inAlbum albumId: String) -> [UnitSummary] {
        rows("SELECT \(Self.unitColumns), au.info FROM album_units au JOIN units u ON u.unit_id=au.unit_id WHERE au.album_id=? AND u.removed=0 ORDER BY au.position", [albumId])
            .map { summary($0, info: $0.string("info")) }
    }

    func units(channel: String) -> [UnitSummary] {
        if let hit = unitsCache[channel] { return hit }
        let list = queryUnits(channel: channel)
        unitsCache[channel] = list
        return list
    }

    private func queryUnits(channel: String) -> [UnitSummary] {
        rows("SELECT \(Self.unitColumns), (SELECT info FROM album_units x WHERE x.unit_id=u.unit_id LIMIT 1) AS info FROM units u WHERE u.channel=? AND u.removed=0 ORDER BY u.unit_id DESC", [channel])
            .map { summary($0, info: $0.string("info")) }
    }

    func unit(_ id: String) -> UnitSummary? {
        rows("SELECT \(Self.unitColumns), (SELECT info FROM album_units x WHERE x.unit_id=u.unit_id LIMIT 1) AS info FROM units u WHERE u.unit_id=?", [id])
            .first.map { summary($0, info: $0.string("info")) }
    }

    func contentJSON(_ unitId: String) -> Data? {
        rows("SELECT json FROM unit_content WHERE unit_id=?", [unitId]).first?.string("json")?.data(using: .utf8)
    }

    func loadExam(_ unitId: String) -> ExamUnit? {
        guard let d = contentJSON(unitId) else { return nil }
        do { return try JSONDecoder().decode(ExamUnit.self, from: d) } catch {
            NSLog("exam decode failed \(unitId): \(error)")
            return nil
        }
    }

    func loadWriting(_ unitId: String) -> WritingDoc? {
        guard let d = contentJSON(unitId) else { return nil }
        return try? JSONDecoder().decode(WritingDoc.self, from: d)
    }

    /// 题号 → 标准答案
    func answerKeys(_ unitId: String) -> [String: String] {
        var out: [String: String] = [:]
        for r in rows("SELECT q_number, right_answer FROM answer_keys WHERE unit_id=?", [unitId]) {
            if let q = r.string("q_number"), let a = r.string("right_answer"), !a.isEmpty { out[q] = a }
        }
        return out
    }

    /// 某个频道全部有答案的题：拼写练习统计高频答案词用
    func answerRows(channel: String) -> [(unit: String, q: String, answer: String)] {
        rows("""
            SELECT k.unit_id, k.q_number, k.right_answer FROM answer_keys k JOIN units u ON u.unit_id=k.unit_id
            WHERE u.channel=? AND u.removed=0 AND k.right_answer<>''
            """, [channel]).compactMap { r in
            guard let u = r.string("unit_id"), let q = r.string("q_number"), let a = r.string("right_answer") else { return nil }
            return (u, q, a)
        }
    }

    /// 每篇听力原文和阅读文章的正文，背词按它统计真题词频
    func articleTexts() -> [(unit: String, text: String)] {
        rows("""
            SELECT u.unit_id AS unit, group_concat(json_extract(p.value,'$.article'), ' ') AS text
            FROM units u JOIN unit_content c ON c.unit_id=u.unit_id, json_each(c.json,'$.parts') p
            WHERE u.removed=0 AND u.channel IN ('listening','reading') AND json_valid(c.json)
            GROUP BY u.unit_id
            """).compactMap { r in
            guard let u = r.string("unit"), let t = r.string("text"), !t.isEmpty else { return nil }
            return (u, t)
        }
    }

    func hotRows(channel: String) -> [HotRow] {
        guard let raw = rows("SELECT raw FROM hot_lists WHERE channel=? LIMIT 1", [channel]).first?.string("raw"),
              let d = raw.data(using: .utf8),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let slots = j["slots"] as? [[String: Any]] else { return [] }
        var out: [HotRow] = []
        for slot in slots {
            let label = slot["label"] as? String ?? ""
            for row in slot["list"] as? [[String: Any]] ?? [] {
                guard let id = row["id"] as? String else { continue }
                out.append(HotRow(id: id, title: row["title"] as? String ?? "", titleZh: row["titleZh"] as? String,
                                  partNo: row["partNo"] as? String, rank: row["rank"] as? Int ?? 0,
                                  previousRank: row["previousRank"] as? Int,
                                  heat: row["sevenDayReportTotal"] as? Int, slot: label, channel: channel))
            }
        }
        return out
    }

    func events(limit: Int = 60, kinds: [String]? = nil) -> [SyncEvent] {
        var sql = "SELECT id, at, kind, unit_id, detail FROM events"
        var params: [Any?] = []
        if let kinds, !kinds.isEmpty {
            sql += " WHERE kind IN (\(kinds.map { _ in "?" }.joined(separator: ",")))"
            params = kinds
        }
        sql += " ORDER BY id DESC LIMIT \(limit)"
        return rows(sql, params).map {
            SyncEvent(id: $0.int("id") ?? 0, at: $0.string("at") ?? "", kind: $0.string("kind") ?? "",
                      unitId: $0.string("unit_id"), detail: $0.string("detail"))
        }
    }

    func status() -> BankStatus { Self.status(db: db) }

    /// 同步状态。传入单独的连接，就能在后台线程读
    static func status(db: SQLiteDB?) -> BankStatus {
        func rows(_ sql: String, _ params: [Any?] = []) -> [SQLiteDB.Row] { (try? db?.query(sql, params)) ?? [] }
        var s = BankStatus()
        for r in rows("SELECT channel, COUNT(*) AS n FROM units WHERE removed=0 AND COALESCE(entry_mode,'') != 'memory_link' GROUP BY channel") {
            s.units[r.string("channel") ?? "?"] = r.int("n") ?? 0
        }
        s.content = rows("SELECT COUNT(*) AS n FROM unit_content c JOIN units u ON u.unit_id=c.unit_id WHERE u.removed=0 AND COALESCE(u.entry_mode,'') != 'memory_link'").first?.int("n") ?? 0
        s.answers = rows("SELECT COUNT(*) AS n FROM answers WHERE attempt_id IS NOT NULL").first?.int("n") ?? 0
        let today = DateFormatter.day.string(from: Date())
        s.answersToday = rows("SELECT COUNT(*) AS n FROM events WHERE day=? AND kind='answers_fetched'", [today]).first?.int("n") ?? 0
        if let r = rows("SELECT finished_at, status FROM sync_runs WHERE status!='running' ORDER BY id DESC LIMIT 1").first {
            s.lastRunAt = r.string("finished_at"); s.lastRunStatus = r.string("status")
        }
        if let r = rows("SELECT started_at FROM sync_runs WHERE status='running' ORDER BY id DESC LIMIT 1").first {
            s.runningSince = r.string("started_at")
        }
        if let a = rows("SELECT value FROM meta WHERE key='auth_error_at'").first?.string("value"), !a.isEmpty {
            s.authError = a
        }
        if let e = rows("SELECT value FROM meta WHERE key='entitlement_missing'").first?.string("value"), !e.isEmpty {
            s.entitlementMissing = e.split(separator: ",").map(String.init)
        }
        return s
    }
}

extension DateFormatter {
    static let day: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()
}
