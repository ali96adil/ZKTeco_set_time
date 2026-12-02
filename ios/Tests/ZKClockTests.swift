import XCTest
import Network
import SQLite3
import CryptoKit
@testable import ZKClockCore

final class ZKProtocolTests: XCTestCase {
    func testClockReadRequestMatchesGoldenPyZKFixture() {
        let expected: [UInt8] = [0x50, 0x50, 0x82, 0x7d, 0x08, 0, 0, 0, 0xc9, 0, 0xba, 0xfe, 0x7b, 0, 0x01, 0]
        XCTAssertEqual(ZKProtocol.timeRequest(session: 123, replyID: 0), expected)
    }

    func testSetTimeRequestMatchesGoldenPyZKFixture() throws {
        let time = ZKClockTime(year: 2026, month: 10, day: 29, hour: 8, minute: 15, second: 30)
        let expected: [UInt8] = [0x50,0x50,0x82,0x7d,0x0c,0,0,0,0xca,0x00,0xb2,0x6e,0x7b,0x00,0x02,0x00,0xa2,0x5c,0x64,0x33]
        XCTAssertEqual(try ZKProtocol.setTimeRequest(time, session: 123, replyID: 1), expected)
    }

    func testZKMonth31DateEncodingAndLeapValidation() {
        let leapDay = ZKClockTime(year: 2024, month: 2, day: 29, hour: 11, minute: 52, second: 0)
        XCTAssertEqual(ZKClockTime.decode(leapDay.encoded!), leapDay)
        XCTAssertNil(ZKClockTime(year: 2026, month: 2, day: 29, hour: 0, minute: 0, second: 0).encoded)
        XCTAssertNil(ZKClockTime(year: 2100, month: 1, day: 1, hour: 0, minute: 0, second: 0).encoded)
    }

    func testReplyFrameRejectsInvalidMagicAndLength() throws {
        let response: [UInt8] = [0x50,0x50,0x82,0x7d,0x0c,0,0,0,0xd0,0x07,0,0,0x7b,0,0x02,0,0x70,0x99,0x64,0x33]
        XCTAssertEqual(try ZKProtocol.replyBody(from: response).count, 12)
        var invalidMagic = response; invalidMagic[0] = 0
        XCTAssertThrowsError(try ZKProtocol.replyBody(from: invalidMagic))
        var invalidLength = response; invalidLength[4] = 7
        XCTAssertThrowsError(try ZKProtocol.replyBody(from: invalidLength))
    }
}

final class ZKTransportIntegrationTests: XCTestCase {
    func testReadClockAgainstSyntheticTCPDevice() async throws {
        let server = try await ZKFixtureServer()
        defer { server.stop() }
        let profile = ZKDeviceProfile(name: "Fixture", host: "127.0.0.1", port: server.port)
        let clock = try await ZKClient(timeout: 2).readClock(profile: profile)
        XCTAssertEqual(clock, ZKClockTime(year: 2026, month: 10, day: 29, hour: 12, minute: 34, second: 56))
        XCTAssertEqual(server.commands, [1000, 201])
    }

    func testSetClockSendsOneAuthorizedClockCommandToFixture() async throws {
        let server = try await ZKFixtureServer()
        defer { server.stop() }
        let target = ZKClockTime(year: 2026, month: 10, day: 29, hour: 8, minute: 15, second: 30)
        try await ZKClient(timeout: 2).setClockOnce(profile: ZKDeviceProfile(name: "Fixture", host: "127.0.0.1", port: server.port), time: target)
        XCTAssertEqual(server.commands, [1000, 202])
        XCTAssertEqual(server.setPayload, target.encoded)
    }
}

final class ArchiveImportTests: XCTestCase {
    func testSyntheticArchiveImportsReadOnlyAndSkipsDuplicateSnapshot() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let sourceURL = folder.appendingPathComponent("fixture.sqlite3")
        let localURL = folder.appendingPathComponent("local.sqlite3")
        var source: OpaquePointer?
        XCTAssertEqual(sqlite3_open(sourceURL.path, &source), SQLITE_OK)
        let fixtureSQL = """
            CREATE TABLE device_punches(source_key TEXT PRIMARY KEY,user_id TEXT NOT NULL,occurred TEXT NOT NULL,uid TEXT NOT NULL,status INTEGER NOT NULL,punch INTEGER NOT NULL,occurrence INTEGER NOT NULL,first_seen TEXT NOT NULL,last_seen TEXT NOT NULL);
            CREATE TABLE device_users(user_id TEXT PRIMARY KEY,display_name TEXT NOT NULL,last_seen TEXT NOT NULL);
            INSERT INTO device_punches VALUES('fixture-a','12','2026-10-29 08:01:00','1',0,0,1,'2026-10-29T08:02:00Z','2026-10-29T08:02:00Z');
            INSERT INTO device_punches VALUES('fixture-b','12','2026-10-29 16:02:00','2',0,0,1,'2026-10-29T16:03:00Z','2026-10-29T16:03:00Z');
            INSERT INTO device_users VALUES('12','Synthetic Employee','2026-10-29T16:03:00Z');
            """
        XCTAssertEqual(sqlite3_exec(source, fixtureSQL, nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_close(source), SQLITE_OK)
        let sourceDigest = SHA256.hash(data: try Data(contentsOf: sourceURL))

        let store = try ArchiveStore(url: localURL)
        let first = try store.importArchive(from: sourceURL)
        XCTAssertEqual(first, ArchiveImportResult(recordsRead: 2, recordsInserted: 2, usersRead: 1, alreadyImported: false))
        let directory = try store.employees(search: "Synthetic")
        XCTAssertEqual(directory.first?.userID, "12")
        XCTAssertEqual(directory.first?.totalPunches, 2)
        let today = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 10, day: 31))!
        let month = try store.monthReport(userID: "12", month: "2026-10", timeZone: TimeZone(secondsFromGMT: 0)!, today: today)
        XCTAssertEqual(month.days.count, 31)
        XCTAssertEqual(month.days[28].kind, .morningAndEvening)
        XCTAssertEqual(month.days[29].kind, .weekend)
        try store.addAnnotation(userID: "12", day: "2026-10-29", note: "Synthetic admin note")
        XCTAssertEqual(try store.annotations(userID: "12", day: "2026-10-29").first?.note, "Synthetic admin note")
        XCTAssertEqual(try store.counts().records, 2)
        let annotationID = try XCTUnwrap(store.annotations(userID: "12", day: "2026-10-29").first?.id)
        try store.deleteAnnotation(id: annotationID)
        XCTAssertTrue(try store.annotations(userID: "12", day: "2026-10-29").isEmpty)
        try store.addAnnotation(userID: "12", day: "2026-10-29", note: "Private backup note")
        let encryptedBackup = try store.encryptedBackup(passphrase: "Synthetic only!2026")
        XCTAssertEqual(String(data: encryptedBackup.prefix(5), encoding: .ascii), "ZKCB\u{1}")
        XCTAssertFalse(String(decoding: encryptedBackup, as: UTF8.self).contains("Private backup note"))
        XCTAssertThrowsError(try ArchiveBackupCodec.open(encryptedBackup, passphrase: "Wrong passphrase"))
        let restoredStore = try ArchiveStore(url: folder.appendingPathComponent("restored.sqlite3"))
        let restore = try restoredStore.restoreEncryptedBackup(encryptedBackup, passphrase: "Synthetic only!2026")
        XCTAssertEqual(restore.recordsInserted, 2)
        XCTAssertEqual(try restoredStore.counts().records, 2)
        XCTAssertEqual(try restoredStore.annotations(userID: "12", day: "2026-10-29").first?.note, "Private backup note")
        XCTAssertTrue(try restoredStore.restoreEncryptedBackup(encryptedBackup, passphrase: "Synthetic only!2026").alreadyImported)
        let repeated = try store.importArchive(from: sourceURL)
        XCTAssertEqual(repeated, ArchiveImportResult(recordsRead: 0, recordsInserted: 0, usersRead: 0, alreadyImported: true))
        XCTAssertEqual(try store.counts().records, 2)
        XCTAssertEqual(SHA256.hash(data: try Data(contentsOf: sourceURL)), sourceDigest)

        XCTAssertEqual(sqlite3_open(sourceURL.path, &source), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(source, "INSERT INTO device_punches VALUES('fixture-c','12','2026-10-30 08:03:00','3',0,0,1,'2026-10-30T08:04:00Z','2026-10-30T08:04:00Z')", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_close(source), SQLITE_OK)
        let changedSnapshot = try store.importArchive(from: sourceURL)
        XCTAssertEqual(changedSnapshot, ArchiveImportResult(recordsRead: 3, recordsInserted: 1, usersRead: 1, alreadyImported: false))
        XCTAssertEqual(try store.counts().records, 3)

        var readOnly: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(sourceURL.path, &readOnly, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_db_readonly(readOnly, "main"), 1)
        XCTAssertEqual(sqlite3_close(readOnly), SQLITE_OK)
    }
}

private final class ZKFixtureServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "zkclock.fixture")
    private let lock = NSLock()
    private var received: [UInt16] = []
    private var timePayload: [UInt8]?
    var port: UInt16 { listener.port?.rawValue ?? 0 }
    var commands: [UInt16] { lock.withLock { received } }
    var setPayload: [UInt8]? { lock.withLock { timePayload } }

    init() async throws {
        listener = try NWListener(using: .tcp, on: .any)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: continuation.resume()
                case .failed(let error): continuation.resume(throwing: error)
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
            listener.start(queue: queue)
        }
    }

    func stop() { listener.cancel() }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        readHeader(connection)
    }

    private func readHeader(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 8, maximumLength: 8) { [weak self] data, _, _, error in
            guard let self, error == nil, let data, data.count == 8 else { return }
            let header = Array(data); let length = Int(ZKProtocol.u32(header, 4))
            guard (8...64).contains(length) else { return }
            connection.receive(minimumIncompleteLength: length, maximumLength: length) { bodyData, _, _, bodyError in
                guard bodyError == nil, let bodyData, bodyData.count == length else { return }
                self.respond(connection, requestBody: Array(bodyData))
            }
        }
    }

    private func respond(_ connection: NWConnection, requestBody: [UInt8]) {
        let command = ZKProtocol.u16(requestBody, 0)
        lock.withLock {
            received.append(command)
            if command == 202, requestBody.count >= 12 { timePayload = Array(requestBody[8..<12]) }
        }
        let sid = command == 1000 ? UInt16(123) : ZKProtocol.u16(requestBody, 4)
        let replyID: UInt16 = command == 1000 ? 1 : 2
        let payload: [UInt8] = command == 201 ? [0x70, 0x99, 0x64, 0x33] : []
        var body = [UInt8](repeating: 0, count: 8 + payload.count)
        ZKProtocol.put16(2000, into: &body, at: 0); ZKProtocol.put16(sid, into: &body, at: 4); ZKProtocol.put16(replyID, into: &body, at: 6)
        if !payload.isEmpty { body.replaceSubrange(8..., with: payload) }
        var packet = [UInt8](repeating: 0, count: 8 + body.count)
        ZKProtocol.put16(ZKProtocol.magic.0, into: &packet, at: 0); ZKProtocol.put16(ZKProtocol.magic.1, into: &packet, at: 2)
        ZKProtocol.put32(UInt32(body.count), into: &packet, at: 4); packet.replaceSubrange(8..., with: body)
        connection.send(content: Data(packet), completion: .contentProcessed { [weak self] _ in
            if command == 1000 { self?.readHeader(connection) }
        })
    }
}
