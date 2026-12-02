import Foundation
import CryptoKit
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

struct ArchiveImportResult: Equatable {
    let recordsRead: Int
    let recordsInserted: Int
    let usersRead: Int
    let alreadyImported: Bool
}

/// Private, device-local attendance copy. Source archives are opened read-only.
final class ArchiveStore: @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()
    private var db: OpaquePointer?

    init(url: URL? = nil) throws {
        if let url { self.url = url }
        else {
            let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                .appendingPathComponent("ZKClock", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            self.url = root.appendingPathComponent("attendance.sqlite3")
        }
        var handle: OpaquePointer?
        let status = sqlite3_open_v2(self.url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        guard status == SQLITE_OK, let handle else { throw Self.error(handle, code: status) }
        db = handle
        sqlite3_busy_timeout(handle, 5_000)
        try Self.exec(handle, "PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA foreign_keys=ON;")
        try Self.exec(handle, """
            CREATE TABLE IF NOT EXISTS device_punches (
                source_key TEXT PRIMARY KEY, user_id TEXT NOT NULL, occurred TEXT NOT NULL,
                uid TEXT NOT NULL, status INTEGER NOT NULL, punch INTEGER NOT NULL,
                occurrence INTEGER NOT NULL, first_seen TEXT NOT NULL, last_seen TEXT NOT NULL
            );
            CREATE INDEX IF NOT EXISTS ix_punches_date ON device_punches(occurred DESC);
            CREATE INDEX IF NOT EXISTS ix_punches_user_date ON device_punches(user_id, occurred DESC);
            CREATE TABLE IF NOT EXISTS device_users (
                user_id TEXT PRIMARY KEY, display_name TEXT NOT NULL, last_seen TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS imports (
                id INTEGER PRIMARY KEY AUTOINCREMENT, imported_at TEXT NOT NULL,
                device_host TEXT NOT NULL, record_count INTEGER NOT NULL, inserted_count INTEGER NOT NULL
            );
            CREATE TABLE IF NOT EXISTS imported_sources (
                sha256 TEXT PRIMARY KEY, imported_at TEXT NOT NULL,
                records_read INTEGER NOT NULL, records_inserted INTEGER NOT NULL, users_read INTEGER NOT NULL
            );
            CREATE TABLE IF NOT EXISTS annotations (
                id INTEGER PRIMARY KEY AUTOINCREMENT, user_id TEXT NOT NULL,
                day TEXT NOT NULL, note TEXT NOT NULL, created_at TEXT NOT NULL
            );
            """)
        var protectedURL = self.url
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try? protectedURL.setResourceValues(values)
        var protectedDirectory = self.url.deletingLastPathComponent()
        try? protectedDirectory.setResourceValues(values)
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: protectedDirectory.path)
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: self.url.path)
    }

    deinit { if let db { sqlite3_close(db) } }

    func importArchive(from sourceURL: URL) throws -> ArchiveImportResult {
        try lock.withLock {
            guard let targetDB = db else { throw ArchiveStoreError.notOpen }
            let source = try Self.openReadOnly(sourceURL)
            defer { sqlite3_close(source) }
            try Self.validateArchive(source)
            let digest = try Self.sha256(file: sourceURL)
            if try Self.scalarInt(targetDB, "SELECT COUNT(*) FROM imported_sources WHERE sha256=?", text: digest) > 0 {
                return ArchiveImportResult(recordsRead: 0, recordsInserted: 0, usersRead: 0, alreadyImported: true)
            }
            try Self.exec(targetDB, "BEGIN IMMEDIATE")
            do {
                let punchImport = try Self.copyPunches(from: source, to: targetDB)
                let recordCount = punchImport.read
                let changes = punchImport.inserted
                let usersCount = try Self.copyUsers(from: source, to: targetDB)
                let now = ISO8601DateFormatter().string(from: Date())
                try Self.run(targetDB, "INSERT INTO imported_sources(sha256, imported_at, records_read, records_inserted, users_read) VALUES(?,?,?,?,?)", bindings: [.text(digest), .text(now), .int(recordCount), .int(changes), .int(usersCount)])
                try Self.run(targetDB, "INSERT INTO imports(imported_at, device_host, record_count, inserted_count) VALUES(?,?,?,?)", bindings: [.text(now), .text("Imported SQLite archive"), .int(recordCount), .int(changes)])
                try Self.exec(targetDB, "COMMIT")
                try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
                return ArchiveImportResult(recordsRead: recordCount, recordsInserted: changes, usersRead: usersCount, alreadyImported: false)
            } catch {
                try? Self.exec(targetDB, "ROLLBACK")
                throw error
            }
        }
    }

    func counts() throws -> (records: Int, employees: Int) {
        try lock.withLock { (try Self.scalarInt(db, "SELECT COUNT(*) FROM device_punches"), try Self.scalarInt(db, "SELECT COUNT(*) FROM device_users")) }
    }

    private enum Binding { case text(String), int(Int) }
    private static func openReadOnly(_ url: URL) throws -> OpaquePointer {
        var handle: OpaquePointer?
        let status = sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil)
        guard status == SQLITE_OK, let handle else { throw error(handle, code: status) }
        sqlite3_busy_timeout(handle, 5_000)
        return handle
    }
    private static func validateArchive(_ source: OpaquePointer) throws {
        let quickCheck = try textValue(source, "PRAGMA quick_check")
        guard quickCheck == "ok" else { throw ArchiveStoreError.invalidDatabase }
        let tables = try Set(readRows(source, "SELECT name FROM sqlite_master WHERE type='table'").compactMap { $0["name"] as? String })
        guard tables.contains("device_punches"), tables.contains("device_users") else { throw ArchiveStoreError.unsupportedSchema }
        let punches = try Set(readRows(source, "PRAGMA table_info(device_punches)").compactMap { $0["name"] as? String })
        let users = try Set(readRows(source, "PRAGMA table_info(device_users)").compactMap { $0["name"] as? String })
        guard Set(["source_key", "user_id", "occurred", "uid", "status", "punch", "occurrence", "first_seen", "last_seen"]).isSubset(of: punches), Set(["user_id", "display_name", "last_seen"]).isSubset(of: users) else { throw ArchiveStoreError.unsupportedSchema }
    }
    private static func copyPunches(from source: OpaquePointer, to target: OpaquePointer) throws -> (read: Int, inserted: Int) {
        let sql = "SELECT source_key,user_id,occurred,uid,status,punch,occurrence,first_seen,last_seen FROM device_punches"
        let insert = "INSERT OR IGNORE INTO device_punches(source_key,user_id,occurred,uid,status,punch,occurrence,first_seen,last_seen) VALUES(?,?,?,?,?,?,?,?,?)"
        return try copyRows(source, sql: sql, target: target, insert: insert, textColumns: [0,1,2,3,7,8], integerColumns: [4,5,6])
    }
    private static func copyUsers(from source: OpaquePointer, to target: OpaquePointer) throws -> Int {
        let sql = "SELECT user_id,display_name,last_seen FROM device_users"
        let insert = "INSERT INTO device_users(user_id,display_name,last_seen) VALUES(?,?,?) ON CONFLICT(user_id) DO UPDATE SET display_name=CASE WHEN excluded.display_name<>'' THEN excluded.display_name ELSE device_users.display_name END,last_seen=MAX(device_users.last_seen,excluded.last_seen)"
        return try copyRows(source, sql: sql, target: target, insert: insert, textColumns: [0,1,2], integerColumns: []).read
    }
    private static func copyRows(_ source: OpaquePointer, sql: String, target: OpaquePointer, insert: String, textColumns: [Int], integerColumns: [Int]) throws -> (read: Int, inserted: Int) {
        var reader: OpaquePointer?; guard sqlite3_prepare_v2(source, sql, -1, &reader, nil) == SQLITE_OK, let reader else { throw error(source) }; defer { sqlite3_finalize(reader) }
        var writer: OpaquePointer?; guard sqlite3_prepare_v2(target, insert, -1, &writer, nil) == SQLITE_OK, let writer else { throw error(target) }; defer { sqlite3_finalize(writer) }
        var count = 0; var inserted = 0
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        while sqlite3_step(reader) == SQLITE_ROW {
            count += 1; sqlite3_reset(writer); sqlite3_clear_bindings(writer)
            for column in textColumns { guard let text = sqlite3_column_text(reader, Int32(column)) else { throw ArchiveStoreError.invalidDatabase }; let value = String(cString: text); sqlite3_bind_text(writer, Int32(column + 1), value, -1, transient) }
            for column in integerColumns { sqlite3_bind_int64(writer, Int32(column + 1), sqlite3_column_int64(reader, Int32(column))) }
            guard sqlite3_step(writer) == SQLITE_DONE else { throw error(target) }
            inserted += Int(sqlite3_changes(target))
        }
        guard sqlite3_errcode(source) == SQLITE_OK || sqlite3_errcode(source) == SQLITE_DONE else { throw error(source) }
        return (count, inserted)
    }
    private static func readRows(_ db: OpaquePointer, _ sql: String) throws -> [[String: Any]] {
        var statement: OpaquePointer?; guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw error(db) }; defer { sqlite3_finalize(statement) }
        var rows: [[String: Any]] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            var row: [String: Any] = [:]
            for i in 0..<sqlite3_column_count(statement) { if let name = sqlite3_column_name(statement, i), let value = sqlite3_column_text(statement, i) { row[String(cString: name)] = String(cString: value) } }
            rows.append(row)
        }
        guard sqlite3_errcode(db) == SQLITE_OK || sqlite3_errcode(db) == SQLITE_DONE else { throw error(db) }
        return rows
    }
    private static func textValue(_ db: OpaquePointer, _ sql: String) throws -> String {
        var statement: OpaquePointer?; guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw error(db) }; defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW, let text = sqlite3_column_text(statement, 0) else { throw error(db) }
        return String(cString: text)
    }
    private static func scalarInt(_ db: OpaquePointer?, _ sql: String, text: String? = nil) throws -> Int {
        guard let db else { throw ArchiveStoreError.notOpen }
        var statement: OpaquePointer?; guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw error(db) }; defer { sqlite3_finalize(statement) }
        if let text { sqlite3_bind_text(statement, 1, text, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
        guard sqlite3_step(statement) == SQLITE_ROW else { throw error(db) }
        return Int(sqlite3_column_int64(statement, 0))
    }
    private static func run(_ db: OpaquePointer?, _ sql: String, bindings: [Binding]) throws {
        guard let db else { throw ArchiveStoreError.notOpen }
        var statement: OpaquePointer?; guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw error(db) }; defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, binding) in bindings.enumerated() { switch binding { case .text(let v): sqlite3_bind_text(statement, Int32(i + 1), v, -1, transient); case .int(let v): sqlite3_bind_int64(statement, Int32(i + 1), Int64(v)) } }
        guard sqlite3_step(statement) == SQLITE_DONE else { throw error(db) }
    }
    private static func exec(_ db: OpaquePointer?, _ sql: String) throws {
        guard let db else { throw ArchiveStoreError.notOpen }
        var message: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, sql, nil, nil, &message) == SQLITE_OK else { let description = message.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(db)); sqlite3_free(message); throw ArchiveStoreError.sqlite(description) }
    }
    private static func sha256(file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file); defer { try? handle.close() }
        var hasher = SHA256()
        while true { let data = try handle.read(upToCount: 1_048_576) ?? Data(); if data.isEmpty { break }; hasher.update(data: data) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
    private static func error(_ db: OpaquePointer?, code: Int32? = nil) -> ArchiveStoreError { ArchiveStoreError.sqlite(db.map { String(cString: sqlite3_errmsg($0)) } ?? "SQLite error \(code ?? SQLITE_ERROR)") }
}

enum ArchiveStoreError: Error, LocalizedError {
    case sqlite(String), invalidDatabase, unsupportedSchema, notOpen
    var errorDescription: String? {
        switch self { case .sqlite(let detail): "Archive database error: \(detail)"; case .invalidDatabase: "The selected archive failed SQLite integrity validation."; case .unsupportedSchema: "The selected archive is not a supported ZK Clock archive."; case .notOpen: "Local archive is unavailable." }
    }
}

private extension NSLock { func withLock<T>(_ body: () throws -> T) rethrows -> T { lock(); defer { unlock() }; return try body() } }
