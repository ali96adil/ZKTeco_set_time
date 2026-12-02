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

struct ArchiveEmployee: Identifiable, Equatable {
    var id: String { userID }
    let userID: String
    let displayName: String
    let totalPunches: Int
    let firstPunch: String?
    let lastPunch: String?
}

enum ArchiveDayKind: String, Equatable {
    case weekendWithEvents, weekend, future, noEvents, morningAndEvening, morningOnly, eveningOnly, uncategorized
}

struct ArchiveDayReport: Identifiable {
    var id: String { date }
    let date: String
    let kind: ArchiveDayKind
    let count: Int
    let first: String?
    let last: String?
    let nearRepeats: Int
}

struct ArchiveMonthReport {
    let userID: String
    let displayName: String
    let month: String
    let days: [ArchiveDayReport]
}

struct ArchiveAnnotation: Identifiable {
    let id: Int
    let userID: String
    let day: String
    let note: String
    let createdAt: String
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
            CREATE UNIQUE INDEX IF NOT EXISTS ix_annotations_unique ON annotations(user_id,day,note,created_at);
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
        return try lock.withLock {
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

    func importAttendance(_ records: [ZKAttendanceRecord], deviceHost: String, timeZone: TimeZone) throws -> ArchiveImportResult {
        guard deviceHost.count <= 253, !deviceHost.isEmpty, records.count <= 2_000_000 else { throw ArchiveStoreError.invalidFilter }
        return try lock.withLock {
            guard let db else { throw ArchiveStoreError.notOpen }
            try Self.exec(db, "BEGIN IMMEDIATE")
            do {
                var statement: OpaquePointer?
                let sql = "INSERT OR IGNORE INTO device_punches(source_key,user_id,occurred,uid,status,punch,occurrence,first_seen,last_seen) VALUES(?,?,?,?,?,?,?,?,?)"
                guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw Self.error(db) }
                defer { sqlite3_finalize(statement) }
                let now = ISO8601DateFormatter().string(from: Date())
                let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = timeZone; formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
                let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                var seen: [String: Int] = [:]; var inserted = 0
                for record in records {
                    guard record.raw.count == 8 || record.raw.count == 16 || record.raw.count == 40,
                          record.userID.count <= 32, record.uid.count <= 32 else { throw ArchiveStoreError.invalidDatabase }
                    let fingerprint = SHA256.hash(data: Data(record.raw)).map { String(format: "%02x", $0) }.joined()
                    let ordinal = (seen[fingerprint] ?? 0) + 1; seen[fingerprint] = ordinal
                    let sourceMaterial = Data((deviceHost + "|" + fingerprint + "|" + String(ordinal)).utf8)
                    let sourceKey = "zk:" + SHA256.hash(data: sourceMaterial).map { String(format: "%02x", $0) }.joined()
                    sqlite3_reset(statement); sqlite3_clear_bindings(statement)
                    sqlite3_bind_text(statement, 1, sourceKey, -1, transient)
                    sqlite3_bind_text(statement, 2, record.userID, -1, transient)
                    sqlite3_bind_text(statement, 3, formatter.string(from: record.timestamp), -1, transient)
                    sqlite3_bind_text(statement, 4, record.uid, -1, transient)
                    sqlite3_bind_int(statement, 5, Int32(record.status)); sqlite3_bind_int(statement, 6, Int32(record.punch))
                    sqlite3_bind_int(statement, 7, Int32(ordinal))
                    sqlite3_bind_text(statement, 8, now, -1, transient); sqlite3_bind_text(statement, 9, now, -1, transient)
                    guard sqlite3_step(statement) == SQLITE_DONE else { throw Self.error(db) }
                    inserted += Int(sqlite3_changes(db))
                }
                let nowDate = ISO8601DateFormatter().string(from: Date())
                try Self.run(db, "INSERT INTO imports(imported_at, device_host, record_count, inserted_count) VALUES(?,?,?,?)", bindings: [.text(nowDate), .text(deviceHost), .int(records.count), .int(inserted)])
                try Self.exec(db, "COMMIT")
                try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
                return ArchiveImportResult(recordsRead: records.count, recordsInserted: inserted, usersRead: 0, alreadyImported: records.isEmpty || inserted == 0)
            } catch {
                try? Self.exec(db, "ROLLBACK")
                throw error
            }
        }
    }

    func counts() throws -> (records: Int, employees: Int) {
        try lock.withLock { (try Self.scalarInt(db, "SELECT COUNT(*) FROM device_punches"), try Self.scalarInt(db, "SELECT COUNT(*) FROM device_users")) }
    }

    func employees(search: String = "") throws -> [ArchiveEmployee] {
        guard search.count <= 120 else { throw ArchiveStoreError.invalidFilter }
        return try lock.withLock {
            guard let db else { throw ArchiveStoreError.notOpen }
            let sql = """
                SELECT d.user_id,COALESCE(u.display_name,'') AS display_name,COUNT(p.source_key) AS total,
                       MIN(p.occurred) AS first_punch,MAX(p.occurred) AS last_punch
                FROM (SELECT user_id FROM device_users UNION SELECT user_id FROM device_punches) d
                LEFT JOIN device_users u ON u.user_id=d.user_id
                LEFT JOIN device_punches p ON p.user_id=d.user_id
                WHERE (?='' OR d.user_id LIKE ? OR u.display_name LIKE ?)
                GROUP BY d.user_id ORDER BY last_punch DESC,d.user_id LIMIT 200
                """
            var statement: OpaquePointer?; guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw Self.error(db) }; defer { sqlite3_finalize(statement) }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            let pattern = "%\(search)%"
            sqlite3_bind_text(statement, 1, search, -1, transient); sqlite3_bind_text(statement, 2, pattern, -1, transient); sqlite3_bind_text(statement, 3, pattern, -1, transient)
            var result: [ArchiveEmployee] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                result.append(ArchiveEmployee(userID: Self.columnText(statement, 0), displayName: Self.columnText(statement, 1), totalPunches: Int(sqlite3_column_int64(statement, 2)), firstPunch: Self.optionalText(statement, 3), lastPunch: Self.optionalText(statement, 4)))
            }
            guard sqlite3_errcode(db) == SQLITE_OK || sqlite3_errcode(db) == SQLITE_DONE else { throw Self.error(db) }
            return result
        }
    }

    func monthReport(userID: String, month: String, morning: String = "08:30", evening: String = "14:45", timeZone: TimeZone = .current, today: Date = Date()) throws -> ArchiveMonthReport {
        guard userID.range(of: "^[0-9]{1,32}$", options: .regularExpression) != nil,
              month.range(of: "^[0-9]{4}-(0[1-9]|1[0-2])$", options: .regularExpression) != nil,
              let morningMinutes = Self.minutes(morning), let eveningMinutes = Self.minutes(evening), morningMinutes < eveningMinutes else { throw ArchiveStoreError.invalidFilter }
        let pieces = month.split(separator: "-").compactMap { Int($0) }
        guard pieces.count == 2 else { throw ArchiveStoreError.invalidFilter }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = timeZone
        var dateComponents = DateComponents(); dateComponents.year = pieces[0]; dateComponents.month = pieces[1]; dateComponents.day = 1
        guard let firstDay = calendar.date(from: dateComponents), calendar.component(.year, from: firstDay) == pieces[0], calendar.component(.month, from: firstDay) == pieces[1], let dayRange = calendar.range(of: .day, in: .month, for: firstDay) else { throw ArchiveStoreError.invalidFilter }
        let lastDay = calendar.date(byAdding: .day, value: dayRange.count, to: firstDay)!
        let dayFormatter = DateFormatter(); dayFormatter.locale = Locale(identifier: "en_US_POSIX"); dayFormatter.timeZone = timeZone; dayFormatter.dateFormat = "yyyy-MM-dd"
        let stampFormatter = DateFormatter(); stampFormatter.locale = Locale(identifier: "en_US_POSIX"); stampFormatter.timeZone = timeZone; stampFormatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let start = dayFormatter.string(from: firstDay) + " 00:00:00", end = dayFormatter.string(from: calendar.date(byAdding: .day, value: -1, to: lastDay)!) + " 23:59:59"
        let stamps: [String] = try lock.withLock {
            guard let db else { throw ArchiveStoreError.notOpen }
            var statement: OpaquePointer?; guard sqlite3_prepare_v2(db, "SELECT occurred FROM device_punches WHERE user_id=? AND occurred>=? AND occurred<=? ORDER BY occurred", -1, &statement, nil) == SQLITE_OK, let statement else { throw Self.error(db) }; defer { sqlite3_finalize(statement) }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(statement, 1, userID, -1, transient); sqlite3_bind_text(statement, 2, start, -1, transient); sqlite3_bind_text(statement, 3, end, -1, transient)
            var rows: [String] = []; while sqlite3_step(statement) == SQLITE_ROW { rows.append(Self.columnText(statement, 0)) }
            guard sqlite3_errcode(db) == SQLITE_OK || sqlite3_errcode(db) == SQLITE_DONE else { throw Self.error(db) }; return rows
        }
        let grouped = Dictionary(grouping: stamps, by: { String($0.prefix(10)) })
        let nowDay = dayFormatter.string(from: today)
        var days: [ArchiveDayReport] = []
        for offset in 0..<dayRange.count {
            let date = dayFormatter.string(from: calendar.date(byAdding: .day, value: offset, to: firstDay)!)
            let rows = grouped[date] ?? []
            let weekday = calendar.component(.weekday, from: stampFormatter.date(from: date + " 12:00:00")!) // 1=Sunday, 6=Friday, 7=Saturday
            let weekend = weekday == 6 || weekday == 7
            let kind: ArchiveDayKind
            if weekend { kind = rows.isEmpty ? .weekend : .weekendWithEvents }
            else if date > nowDay { kind = .future }
            else if rows.isEmpty { kind = .noEvents }
            else {
                let minutes = rows.compactMap { stampFormatter.date(from: $0) }.map { calendar.component(.hour, from: $0) * 60 + calendar.component(.minute, from: $0) }
                let morningSeen = minutes.contains { $0 <= morningMinutes }, eveningSeen = minutes.contains { $0 >= eveningMinutes }
                if morningSeen && eveningSeen { kind = .morningAndEvening }
                else if morningSeen { kind = .morningOnly }
                else if eveningSeen { kind = .eveningOnly }
                else { kind = .uncategorized }
            }
            let times = rows.compactMap { stampFormatter.date(from: $0) }
            let near = zip(times, times.dropFirst()).filter { $1.timeIntervalSince($0) <= 10 }.count
            days.append(ArchiveDayReport(date: date, kind: kind, count: rows.count, first: rows.first.map { String($0.suffix(8)) }, last: rows.last.map { String($0.suffix(8)) }, nearRepeats: near))
        }
        let person = try lock.withLock { () throws -> String in
            guard let db else { throw ArchiveStoreError.notOpen }
            var statement: OpaquePointer?; guard sqlite3_prepare_v2(db, "SELECT display_name FROM device_users WHERE user_id=?", -1, &statement, nil) == SQLITE_OK, let statement else { throw Self.error(db) }; defer { sqlite3_finalize(statement) }
            sqlite3_bind_text(statement, 1, userID, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            return sqlite3_step(statement) == SQLITE_ROW ? Self.columnText(statement, 0) : ""
        }
        return ArchiveMonthReport(userID: userID, displayName: person, month: month, days: days)
    }

    func annotations(userID: String, day: String) throws -> [ArchiveAnnotation] {
        try lock.withLock {
            guard let db else { throw ArchiveStoreError.notOpen }
            var statement: OpaquePointer?; guard sqlite3_prepare_v2(db, "SELECT id,user_id,day,note,created_at FROM annotations WHERE user_id=? AND day=? ORDER BY id DESC", -1, &statement, nil) == SQLITE_OK, let statement else { throw Self.error(db) }; defer { sqlite3_finalize(statement) }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(statement, 1, userID, -1, transient); sqlite3_bind_text(statement, 2, day, -1, transient)
            var result: [ArchiveAnnotation] = []; while sqlite3_step(statement) == SQLITE_ROW { result.append(ArchiveAnnotation(id: Int(sqlite3_column_int64(statement, 0)), userID: Self.columnText(statement, 1), day: Self.columnText(statement, 2), note: Self.columnText(statement, 3), createdAt: Self.columnText(statement, 4))) }
            guard sqlite3_errcode(db) == SQLITE_OK || sqlite3_errcode(db) == SQLITE_DONE else { throw Self.error(db) }; return result
        }
    }

    func addAnnotation(userID: String, day: String, note: String) throws {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard userID.range(of: "^[0-9]{1,32}$", options: .regularExpression) != nil, Self.validDay(day), !trimmed.isEmpty, trimmed.count <= 1_000 else { throw ArchiveStoreError.invalidFilter }
        try lock.withLock { try Self.run(db, "INSERT INTO annotations(user_id,day,note,created_at) VALUES(?,?,?,?)", bindings: [.text(userID), .text(day), .text(trimmed), .text(ISO8601DateFormatter().string(from: Date()))]) }
    }

    func deleteAnnotation(id: Int) throws {
        try lock.withLock { try Self.run(db, "DELETE FROM annotations WHERE id=?", bindings: [.int(id)]) }
    }

    func encryptedBackup(passphrase: String) throws -> Data {
        guard passphrase.count >= ArchiveBackupCodec.minimumPassphraseLength else { throw ArchiveBackupError.passphraseTooShort }
        return try lock.withLock {
            guard let db else { throw ArchiveStoreError.notOpen }
            let temporaryURL = url.deletingLastPathComponent().appendingPathComponent("backup-\(UUID().uuidString).sqlite3")
            defer { try? FileManager.default.removeItem(at: temporaryURL) }
            var destination: OpaquePointer?
            let openStatus = sqlite3_open_v2(temporaryURL.path, &destination, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
            guard openStatus == SQLITE_OK, let destination else { throw Self.error(destination, code: openStatus) }
            defer { sqlite3_close(destination) }
            let backup = sqlite3_backup_init(destination, "main", db, "main")
            guard let backup else { throw Self.error(destination) }
            var status = sqlite3_backup_step(backup, -1)
            while status == SQLITE_BUSY || status == SQLITE_LOCKED { sqlite3_sleep(50); status = sqlite3_backup_step(backup, -1) }
            let finishStatus = sqlite3_backup_finish(backup)
            guard status == SQLITE_DONE, finishStatus == SQLITE_OK else { throw Self.error(destination, code: status != SQLITE_DONE ? status : finishStatus) }
            // A standalone encrypted backup must open read-only without WAL sidecars.
            try Self.exec(destination, "PRAGMA journal_mode=DELETE;")
            try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: temporaryURL.path)
            let plaintext = try Data(contentsOf: temporaryURL, options: .mappedIfSafe)
            return try ArchiveBackupCodec.seal(plaintext, passphrase: passphrase)
        }
    }

    func restoreEncryptedBackup(_ encrypted: Data, passphrase: String) throws -> ArchiveImportResult {
        let plaintext = try ArchiveBackupCodec.open(encrypted, passphrase: passphrase)
        let temporaryURL = url.deletingLastPathComponent().appendingPathComponent("restore-\(UUID().uuidString).sqlite3")
        defer { try? FileManager.default.removeItem(at: temporaryURL) }
        try plaintext.write(to: temporaryURL, options: .atomic)
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: temporaryURL.path)
        let source = try Self.openReadOnly(temporaryURL)
        defer { sqlite3_close(source) }
        try Self.validateArchive(source)
        let digest = SHA256.hash(data: plaintext).map { String(format: "%02x", $0) }.joined()
        return try lock.withLock {
            guard let targetDB = db else { throw ArchiveStoreError.notOpen }
            if try Self.scalarInt(targetDB, "SELECT COUNT(*) FROM imported_sources WHERE sha256=?", text: digest) > 0 {
                return ArchiveImportResult(recordsRead: 0, recordsInserted: 0, usersRead: 0, alreadyImported: true)
            }
            try Self.exec(targetDB, "BEGIN IMMEDIATE")
            do {
                let punchImport = try Self.copyPunches(from: source, to: targetDB)
                let usersCount = try Self.copyUsers(from: source, to: targetDB)
                let annotationsCount = try Self.copyAnnotations(from: source, to: targetDB)
                let now = ISO8601DateFormatter().string(from: Date())
                try Self.run(targetDB, "INSERT INTO imported_sources(sha256, imported_at, records_read, records_inserted, users_read) VALUES(?,?,?,?,?)", bindings: [.text(digest), .text(now), .int(punchImport.read), .int(punchImport.inserted), .int(usersCount)])
                try Self.run(targetDB, "INSERT INTO imports(imported_at, device_host, record_count, inserted_count) VALUES(?,?,?,?)", bindings: [.text(now), .text("Restored encrypted archive backup"), .int(punchImport.read), .int(punchImport.inserted)])
                try Self.exec(targetDB, "COMMIT")
                _ = annotationsCount
                return ArchiveImportResult(recordsRead: punchImport.read, recordsInserted: punchImport.inserted, usersRead: usersCount, alreadyImported: false)
            } catch { try? Self.exec(targetDB, "ROLLBACK"); throw error }
        }
    }

    private enum Binding { case text(String), int(Int) }
    private static func columnText(_ statement: OpaquePointer, _ index: Int32) -> String { guard let value = sqlite3_column_text(statement, index) else { return "" }; return String(cString: value) }
    private static func optionalText(_ statement: OpaquePointer, _ index: Int32) -> String? { sqlite3_column_type(statement, index) == SQLITE_NULL ? nil : columnText(statement, index) }
    private static func minutes(_ value: String) -> Int? { guard value.range(of: "^(?:[01][0-9]|2[0-3]):[0-5][0-9]$", options: .regularExpression) != nil else { return nil }; let p = value.split(separator: ":").compactMap { Int($0) }; return p.count == 2 ? p[0] * 60 + p[1] : nil }
    private static func validDay(_ value: String) -> Bool { guard value.range(of: "^[0-9]{4}-[0-9]{2}-[0-9]{2}$", options: .regularExpression) != nil else { return false }; let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(secondsFromGMT: 0); f.dateFormat = "yyyy-MM-dd"; guard let date = f.date(from: value) else { return false }; return f.string(from: date) == value }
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
    private static func copyAnnotations(from source: OpaquePointer, to target: OpaquePointer) throws -> Int {
        let hasTable = try scalarInt(source, "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='annotations'") > 0
        guard hasTable else { return 0 }
        let sql = "SELECT user_id,day,note,created_at FROM annotations"
        let insert = "INSERT OR IGNORE INTO annotations(user_id,day,note,created_at) VALUES(?,?,?,?)"
        return try copyRows(source, sql: sql, target: target, insert: insert, textColumns: [0,1,2,3], integerColumns: []).inserted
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
    case sqlite(String), invalidDatabase, unsupportedSchema, notOpen, invalidFilter
    var errorDescription: String? {
        switch self { case .sqlite(let detail): "Archive database error: \(detail)"; case .invalidDatabase: "The selected archive failed SQLite integrity validation."; case .unsupportedSchema: "The selected archive is not a supported ZK Clock archive."; case .notOpen: "Local archive is unavailable."; case .invalidFilter: "The archive filter or annotation is invalid." }
    }
}

enum ArchiveBackupError: Error, LocalizedError {
    case passphraseTooShort, invalidBackup, incorrectPassphrase
    var errorDescription: String? {
        switch self {
        case .passphraseTooShort: "Choose a backup passphrase with at least 12 characters."
        case .invalidBackup: "This is not a supported encrypted ZK Clock backup."
        case .incorrectPassphrase: "The passphrase is incorrect or the backup file is damaged."
        }
    }
}

enum ArchiveBackupCodec {
    static let minimumPassphraseLength = 12
    private static let rounds = 250_000
    private static let magic = Data([0x5a, 0x4b, 0x43, 0x42, 0x01]) // ZKCB, format 1

    static func seal(_ plaintext: Data, passphrase: String) throws -> Data {
        guard passphrase.count >= minimumPassphraseLength else { throw ArchiveBackupError.passphraseTooShort }
        let salt = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        let nonceBytes = Data((0..<12).map { _ in UInt8.random(in: 0...255) })
        let header = magic + salt
        let key = SymmetricKey(data: pbkdf2(passphrase: Data(passphrase.utf8), salt: salt))
        let nonce = try AES.GCM.Nonce(data: nonceBytes)
        let sealed = try AES.GCM.seal(plaintext, using: key, nonce: nonce, authenticating: header)
        return header + nonceBytes + sealed.ciphertext + sealed.tag
    }

    static func open(_ encrypted: Data, passphrase: String) throws -> Data {
        guard passphrase.count >= minimumPassphraseLength else { throw ArchiveBackupError.passphraseTooShort }
        guard encrypted.count >= 49, Data(encrypted.prefix(5)) == magic else { throw ArchiveBackupError.invalidBackup }
        let header = Data(encrypted.prefix(21)), salt = Data(encrypted[5..<21]), nonceBytes = Data(encrypted[21..<33])
        let ciphertext = Data(encrypted[33..<(encrypted.count - 16)]), tag = Data(encrypted.suffix(16))
        let key = SymmetricKey(data: pbkdf2(passphrase: Data(passphrase.utf8), salt: salt))
        do {
            let nonce = try AES.GCM.Nonce(data: nonceBytes)
            let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
            return try AES.GCM.open(box, using: key, authenticating: header)
        } catch { throw ArchiveBackupError.incorrectPassphrase }
    }

    private static func pbkdf2(passphrase: Data, salt: Data) -> Data {
        let key = SymmetricKey(data: passphrase)
        var first = salt; first.append(contentsOf: [0, 0, 0, 1])
        var u = Data(HMAC<SHA256>.authenticationCode(for: first, using: key))
        var output = Array(u)
        for _ in 1..<rounds {
            u = Data(HMAC<SHA256>.authenticationCode(for: u, using: key))
            let bytes = Array(u)
            for index in output.indices { output[index] ^= bytes[index] }
        }
        return Data(output)
    }
}

private extension NSLock { func withLock<T>(_ body: () throws -> T) rethrows -> T { lock(); defer { unlock() }; return try body() } }
