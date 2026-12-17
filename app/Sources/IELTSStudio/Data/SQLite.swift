import Foundation
import SQLite3

/// 极简 SQLite 封装：够用、无第三方依赖。
final class SQLiteDB {
    enum DBError: Error, LocalizedError {
        case open(String), prepare(String), step(String)
        var errorDescription: String? {
            switch self {
            case .open(let m): return "打开数据库失败：\(m)"
            case .prepare(let m): return "SQL 准备失败：\(m)"
            case .step(let m): return "SQL 执行失败：\(m)"
            }
        }
    }

    private(set) var handle: OpaquePointer?
    let path: String
    private let queue: DispatchQueue

    init(path: String, readOnly: Bool = false) throws {
        self.path = path
        self.queue = DispatchQueue(label: "sqlite.\(URL(fileURLWithPath: path).lastPathComponent)")
        let flags = (readOnly ? SQLITE_OPEN_READONLY : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)) | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(path, &handle, flags, nil) != SQLITE_OK {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            throw DBError.open(msg)
        }
        sqlite3_busy_timeout(handle, 5000)
    }

    deinit { sqlite3_close_v2(handle) }

    private var errorMessage: String { String(cString: sqlite3_errmsg(handle)) }

    @discardableResult
    func execute(_ sql: String, _ params: [Any?] = []) throws -> Int {
        try queue.sync { try run(sql, params) }
    }

    private func run(_ sql: String, _ params: [Any?] = []) throws -> Int {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK else { throw DBError.prepare("\(errorMessage) — \(sql)") }
        defer { sqlite3_finalize(stmt) }
        bind(stmt, params)
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else { throw DBError.step(errorMessage) }
        return Int(sqlite3_changes(handle))
    }

    typealias Change = (sql: String, values: [Any?])

    /// Each statement must change one row. A failed version check rolls back the whole batch.
    func commitChanges(_ changes: [Change], conflict: String) throws {
        try queue.sync {
            _ = try run("BEGIN IMMEDIATE", [])
            do {
                for (sql, params) in changes {
                    guard try run(sql, params) == 1 else { throw DBError.step(conflict) }
                }
                _ = try run("COMMIT", [])
            } catch {
                _ = try? run("ROLLBACK", [])
                throw error
            }
        }
    }

    func executeScript(_ sql: String) throws {
        try queue.sync {
            var err: UnsafeMutablePointer<CChar>?
            if sqlite3_exec(handle, sql, nil, nil, &err) != SQLITE_OK {
                let msg = err.map { String(cString: $0) } ?? errorMessage
                sqlite3_free(err)
                throw DBError.step(msg)
            }
        }
    }

    var lastInsertRowID: Int64 { sqlite3_last_insert_rowid(handle) }

    func query(_ sql: String, _ params: [Any?] = []) throws -> [Row] {
        try queue.sync {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK else { throw DBError.prepare("\(errorMessage) — \(sql)") }
            defer { sqlite3_finalize(stmt) }
            bind(stmt, params)
            var rows: [Row] = []
            let count = sqlite3_column_count(stmt)
            var names: [String] = []
            for i in 0..<count { names.append(String(cString: sqlite3_column_name(stmt, i))) }
            while true {
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_DONE { break }
                guard rc == SQLITE_ROW else { throw DBError.step(errorMessage) }
                var values: [String: Any] = [:]
                for i in 0..<count {
                    switch sqlite3_column_type(stmt, i) {
                    case SQLITE_INTEGER: values[names[Int(i)]] = Int(sqlite3_column_int64(stmt, i))
                    case SQLITE_FLOAT: values[names[Int(i)]] = sqlite3_column_double(stmt, i)
                    case SQLITE_TEXT: values[names[Int(i)]] = String(cString: sqlite3_column_text(stmt, i))
                    case SQLITE_BLOB:
                        if let p = sqlite3_column_blob(stmt, i) {
                            values[names[Int(i)]] = Data(bytes: p, count: Int(sqlite3_column_bytes(stmt, i)))
                        }
                    default: break
                    }
                }
                rows.append(Row(values: values))
            }
            return rows
        }
    }

    func scalar<T>(_ sql: String, _ params: [Any?] = []) -> T? {
        guard let row = try? query(sql, params).first, let key = row.values.keys.first else { return nil }
        return row.values[key] as? T
    }

    private func bind(_ stmt: OpaquePointer?, _ params: [Any?]) {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, p) in params.enumerated() {
            let idx = Int32(i + 1)
            switch p {
            case nil: sqlite3_bind_null(stmt, idx)
            case let v as Int: sqlite3_bind_int64(stmt, idx, Int64(v))
            case let v as Int64: sqlite3_bind_int64(stmt, idx, v)
            case let v as Double: sqlite3_bind_double(stmt, idx, v)
            case let v as Bool: sqlite3_bind_int64(stmt, idx, v ? 1 : 0)
            case let v as String: sqlite3_bind_text(stmt, idx, v, -1, transient)
            case let v as Date: sqlite3_bind_double(stmt, idx, v.timeIntervalSince1970)
            case let v as Data:
                _ = v.withUnsafeBytes { sqlite3_bind_blob(stmt, idx, $0.baseAddress, Int32(v.count), transient) }
            default: sqlite3_bind_text(stmt, idx, "\(p!)", -1, transient)
            }
        }
    }

    struct Row {
        let values: [String: Any]
        subscript(_ key: String) -> Any? { values[key] }
        func string(_ key: String) -> String? { values[key] as? String }
        func int(_ key: String) -> Int? {
            if let v = values[key] as? Int { return v }
            if let v = values[key] as? Double { return Int(v) }
            if let v = values[key] as? String { return Int(v) }
            return nil
        }
        func double(_ key: String) -> Double? {
            if let v = values[key] as? Double { return v }
            if let v = values[key] as? Int { return Double(v) }
            return nil
        }
    }
}
