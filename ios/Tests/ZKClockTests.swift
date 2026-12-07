import XCTest
import Network
import SQLite3
import CryptoKit
@testable import ZKClockCore

final class ZKProtocolTests: XCTestCase {
    func testCommunicationKeyTreatsBlankAsZeroAndRejectsMalformedValues() throws {
        XCTAssertEqual(try ZKCommunicationKey.parse(""), 0)
        XCTAssertEqual(try ZKCommunicationKey.parse("  \n"), 0)
        XCTAssertEqual(try ZKCommunicationKey.parse("4294967295"), UInt32.max)
        XCTAssertThrowsError(try ZKCommunicationKey.parse("4294967296"))
        XCTAssertThrowsError(try ZKCommunicationKey.parse("abc"))
    }

    func testLocalBootstrapKeepsHistoricalM5AddressSeparateFromCurrentTerminal() throws {
        let json = #"{"name":"Fixture","host":"10.0.0.20","port":4370,"timeZoneID":"Asia/Baghdad","networkName":"Primary","secondaryNetworkName":"Backup","communicationKey":0,"m5Host":"zkclock.local","m5PreviousIP":"10.0.0.78"}"#
        let bootstrap = try JSONDecoder().decode(ZKLocalProfileBootstrap.self, from: Data(json.utf8))
        XCTAssertEqual(bootstrap.profile.host, "10.0.0.20")
        XCTAssertEqual(bootstrap.profile.port, 4370)
        XCTAssertEqual(bootstrap.profile.networkName, "Primary")
        XCTAssertEqual(bootstrap.profile.secondaryNetworkName, "Backup")
        XCTAssertEqual(bootstrap.profile.m5Host, "zkclock.local")
        XCTAssertEqual(bootstrap.profile.m5PreviousIP, "10.0.0.78")
        XCTAssertEqual(bootstrap.communicationKey, 0)
    }

    func testPreviouslySavedDeviceProfileDecodesWithoutNewOptionalFields() throws {
        let oldProfile = #"{"id":"D3457000-DF03-4D0D-8D20-446981950A13","name":"Old","host":"10.0.0.20","port":4370,"timeZoneID":"Asia/Baghdad","networkName":"Primary"}"#
        let decoded = try JSONDecoder().decode(ZKDeviceProfile.self, from: Data(oldProfile.utf8))
        XCTAssertNil(decoded.secondaryNetworkName)
        XCTAssertNil(decoded.m5Host)
        XCTAssertNil(decoded.m5PreviousIP)
    }

    func testShortcutValidationMatchesGoldenBounds() {
        let utc = TimeZone(secondsFromGMT: 0)!
        XCTAssertTrue(ClockShortcut.isValid(ClockShortcut(name: "Sync", kind: .syncPhone), timeZone: utc))
        XCTAssertTrue(ClockShortcut.isValid(ClockShortcut(name: "Forward", kind: .shiftForward, value: 86_400), timeZone: utc))
        XCTAssertFalse(ClockShortcut.isValid(ClockShortcut(name: "Forward", kind: .shiftForward, value: 86_401), timeZone: utc))
        XCTAssertFalse(ClockShortcut.isValid(ClockShortcut(name: "Bad<name", kind: .syncPhone), timeZone: utc))
        XCTAssertFalse(ClockShortcut.isValid(ClockShortcut(name: "A name that is longer than thirty two chars", kind: .syncPhone), timeZone: utc))
        let outOfRange = 4_102_444_800 // 2100-01-01 UTC
        XCTAssertFalse(ClockShortcut.isValid(ClockShortcut(name: "Fixed", kind: .setFixed, value: outOfRange), timeZone: utc))
    }

    func testAppleShortcutSyncRequestIsPersistentAndConsumedOnlyOnce() throws {
        let suiteName = "ZKClockTests.shortcuts.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        XCTAssertFalse(AppleClockSyncRequestStore.consumePending(in: defaults))
        AppleClockSyncRequestStore.request(in: defaults)
        let relaunchedDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        XCTAssertTrue(AppleClockSyncRequestStore.consumePending(in: relaunchedDefaults))
        XCTAssertFalse(AppleClockSyncRequestStore.consumePending(in: relaunchedDefaults))
    }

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

    func testClockPreviewAllowsNormalProgressionAndRejectsAnUnexpectedChange() {
        let zone = TimeZone(secondsFromGMT: 0)!
        let readAt = Date(timeIntervalSince1970: 1_800_000_000)
        let preview = ZKClockTime(date: readAt, timeZone: zone)
        let checkedAt = readAt.addingTimeInterval(45)
        let natural = ZKClockTime(date: checkedAt, timeZone: zone)
        let changed = ZKClockTime(date: checkedAt.addingTimeInterval(25), timeZone: zone)
        XCTAssertTrue(ZKClient.matchesClockPreview(natural, preview: preview, previewReadAt: readAt, checkedAt: checkedAt, timeZone: zone))
        XCTAssertFalse(ZKClient.matchesClockPreview(changed, preview: preview, previewReadAt: readAt, checkedAt: checkedAt, timeZone: zone))
    }

    func testClockPreviewUsesReplyCompletionAfterSlowNetworkRoundTrip() {
        let zone = TimeZone(secondsFromGMT: 0)!
        let requestStartedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let replyCompletedAt = requestStartedAt.addingTimeInterval(8)
        let confirmationAt = replyCompletedAt.addingTimeInterval(7)
        let preview = ZKClockTime(date: replyCompletedAt, timeZone: zone)
        let observed = ZKClockTime(date: confirmationAt, timeZone: zone)
        XCTAssertTrue(ZKClient.matchesClockPreview(observed, preview: preview, previewReadAt: replyCompletedAt,
                                                   checkedAt: confirmationAt, timeZone: zone))
        XCTAssertFalse(ZKClient.matchesClockPreview(observed, preview: preview, previewReadAt: requestStartedAt,
                                                    checkedAt: confirmationAt, timeZone: zone))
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

final class M5ClockClientTests: XCTestCase {
    func testAuthenticatedReadUsesGoldenCanonicalOriginAndNoMutationRoute() async throws {
        let cookie = "__Host-zkclock=" + String(repeating: "a", count: 64) + "; Secure; HttpOnly; Path=/"
        let transport = M5FixtureTransport(responses: [
            .init(status: 200, headers: ["Set-Cookie": cookie], data: Data(#"{"ok":true}"#.utf8)),
            .init(status: 200, headers: [:], data: Data(#"{"ok":true,"device_time":"2026-10-29T12:34:56","duration_ms":72}"#.utf8))
        ])
        let receipt = try await M5ClockClient(transport: transport).readClock(
            host: "zkclock.local",
            credentials: M5AccountCredentials(username: "fixture-user", password: "fixture-secret")
        )

        XCTAssertEqual(receipt.clock, ZKClockTime(year: 2026, month: 10, day: 29, hour: 12, minute: 34, second: 56))
        XCTAssertEqual(receipt.durationMilliseconds, 72)
        let requests = await transport.capturedRequests()
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests[0].httpMethod, "POST")
        XCTAssertEqual(requests[0].url?.absoluteString, "https://zkclock.local/auth/login")
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "Origin"), "https://zkclock.local")
        XCTAssertTrue(String(data: requests[0].httpBody ?? Data(), encoding: .utf8)?.contains("fixture-secret") == true)
        XCTAssertEqual(requests[1].httpMethod, "GET")
        XCTAssertEqual(requests[1].url?.absoluteString, "https://zkclock.local/api/m9/read")
        XCTAssertEqual(requests[1].value(forHTTPHeaderField: "Cookie"), String(cookie.split(separator: ";")[0]))
        XCTAssertTrue(requests.allSatisfy { !($0.url?.path.contains("save") ?? false) })
    }

    func testM5ReadRejectsNonCanonicalHostBeforeSendingCredentials() async {
        let transport = M5FixtureTransport(responses: [])
        do {
            _ = try await M5ClockClient(transport: transport).readClock(
                host: "10.1.65.78",
                credentials: M5AccountCredentials(username: "fixture-user", password: "fixture-secret")
            )
            XCTFail("Expected the firmware's canonical hostname requirement")
        } catch let error as M5ClockClientError {
            guard case .invalidHost = error else { return XCTFail("Unexpected error: \(error)") }
        } catch { XCTFail("Unexpected error: \(error)") }
        let requests = await transport.capturedRequests()
        XCTAssertTrue(requests.isEmpty)
    }

    func testM5TerminalOfflineResponseIsReportedWithoutRetry() async {
        let cookie = "__Host-zkclock=" + String(repeating: "b", count: 64) + "; Secure; HttpOnly; Path=/"
        let transport = M5FixtureTransport(responses: [
            .init(status: 200, headers: ["Set-Cookie": cookie], data: Data(#"{"ok":true}"#.utf8)),
            .init(status: 503, headers: [:], data: Data(#"{"ok":false}"#.utf8))
        ])
        do {
            _ = try await M5ClockClient(transport: transport).readClock(
                host: "zkclock.local",
                credentials: M5AccountCredentials(username: "fixture-user", password: "fixture-secret")
            )
            XCTFail("Expected terminal offline status")
        } catch let error as M5ClockClientError {
            guard case .terminalUnavailable = error else { return XCTFail("Unexpected error: \(error)") }
        } catch { XCTFail("Unexpected error: \(error)") }
        let requests = await transport.capturedRequests()
        XCTAssertEqual(requests.count, 2)
    }

    func testUntrustedM5CertificateIsReportedWithoutTrustBypass() async {
        do {
            _ = try await M5ClockClient(transport: M5UntrustedTLSFixture()).readClock(
                host: "zkclock.local",
                credentials: M5AccountCredentials(username: "fixture-user", password: "fixture-secret")
            )
            XCTFail("Expected normal iOS TLS validation to reject the certificate")
        } catch let error as M5ClockClientError {
            guard case .tlsTrustRequired = error else { return XCTFail("Unexpected error: \(error)") }
        } catch { XCTFail("Unexpected error: \(error)") }
    }
}

private actor M5FixtureTransport: M5HTTPTransport {
    struct Reply: Sendable {
        var status: Int
        var headers: [String: String]
        var data: Data
    }
    private let replies: [Reply]
    private var requests: [URLRequest] = []
    private var nextReply = 0

    init(responses: [Reply]) { replies = responses }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        guard replies.indices.contains(nextReply), let url = request.url else {
            throw URLError(.badServerResponse)
        }
        let reply = replies[nextReply]
        nextReply += 1
        return (reply.data, HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!)
    }

    func capturedRequests() -> [URLRequest] { requests }
}

private struct M5UntrustedTLSFixture: M5HTTPTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        throw URLError(.serverCertificateUntrusted)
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

    func testUnauthenticatedConnectPromptsForCorrectDefaultKeyAuthentication() async throws {
        let server = try await ZKFixtureServer(connectResponseCode: 2005)
        defer { server.stop() }
        let profile = ZKDeviceProfile(name: "Fixture", host: "127.0.0.1", port: server.port)
        _ = try await ZKClient(timeout: 2).readClock(profile: profile, password: try ZKCommunicationKey.parse("  "))
        XCTAssertEqual(server.commands, [1000, 1102, 201])
        XCTAssertEqual(server.authRequestBody, [78, 4, 161, 4, 123, 0, 2, 0, 97, 125, 50, 121])
    }

    func testAuthenticationRejectionIsDistinctAndStopsBeforeClockRead() async throws {
        let server = try await ZKFixtureServer(connectResponseCode: 2005, authResponseCode: 2005)
        defer { server.stop() }
        let profile = ZKDeviceProfile(name: "Fixture", host: "127.0.0.1", port: server.port)
        do {
            _ = try await ZKClient(timeout: 2).readClock(profile: profile, password: 0)
            XCTFail("Expected authentication rejection")
        } catch let error as ZKClientError {
            guard case .authenticationRejected(2005) = error else { return XCTFail("Unexpected error: \(error)") }
        }
        XCTAssertEqual(server.commands, [1000, 1102])
    }

    func testClockRead2005IsReportedAfterSuccessfulConnectionWithoutAuthChallenge() async throws {
        let server = try await ZKFixtureServer(clockResponseCode: 2005)
        defer { server.stop() }
        let profile = ZKDeviceProfile(name: "Fixture", host: "127.0.0.1", port: server.port)
        do {
            _ = try await ZKClient(timeout: 2).readClock(profile: profile)
            XCTFail("Expected clock read rejection")
        } catch let error as ZKClientError {
            guard case .clockReadRejected(2005) = error else { return XCTFail("Unexpected error: \(error)") }
        }
        XCTAssertEqual(server.commands, [1000, 201])
    }

    func testReadTimeoutIsReportedAndNextAttemptReconnects() async throws {
        let server = try await ZKFixtureServer(silentConnections: 1)
        defer { server.stop() }
        let profile = ZKDeviceProfile(name: "Fixture", host: "127.0.0.1", port: server.port)
        var client = ZKClient(timeout: 0.2)
        do {
            _ = try await client.readClock(profile: profile)
            XCTFail("The silent synthetic device should time out")
        } catch let error as ZKClientError {
            guard case .connectionTimedOut = error else { return XCTFail("Expected timeout, got \(error)") }
        }

        client.timeout = 2
        let recovered = try await client.readClock(profile: profile)
        XCTAssertEqual(recovered, ZKClockTime(year: 2026, month: 10, day: 29, hour: 12, minute: 34, second: 56))
        XCTAssertEqual(server.commands, [1000, 201], "The recovery must use a new connection and must not replay a clock write")
    }

    func testCanceledReadClosesPendingConnectionPromptly() async throws {
        let server = try await ZKFixtureServer(silentConnections: 1)
        defer { server.stop() }
        let profile = ZKDeviceProfile(name: "Fixture", host: "127.0.0.1", port: server.port)
        let task = Task { try await ZKClient(timeout: 6).readClock(profile: profile) }
        try await Task.sleep(for: .milliseconds(50))
        let cancelledAt = Date()
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("The cancelled read must not return a clock")
        } catch is CancellationError {
            XCTAssertLessThan(Date().timeIntervalSince(cancelledAt), 1, "Cancellation must not wait for the network timeout")
        }
    }

    func testClosedLoopbackPortReturnsReachabilityError() async throws {
        let server = try await ZKFixtureServer()
        let closedPort = server.port
        server.stop()
        let profile = ZKDeviceProfile(name: "Closed fixture", host: "127.0.0.1", port: closedPort)
        do {
            _ = try await ZKClient(timeout: 1).readClock(profile: profile)
            XCTFail("The closed synthetic port should reject the connection")
        } catch let error as ZKClientError {
            switch error {
            case .connectionFailed, .connectionTimedOut: break
            default: XCTFail("Expected a connection or timeout diagnostic, got \(error)")
            }
        }
    }

    func testSetClockSendsOneAuthorizedClockCommandToFixture() async throws {
        let server = try await ZKFixtureServer()
        defer { server.stop() }
        let target = ZKClockTime(year: 2026, month: 10, day: 29, hour: 8, minute: 15, second: 30)
        let receipt = try await ZKClient(timeout: 2).setClockOnce(profile: ZKDeviceProfile(name: "Fixture", host: "127.0.0.1", port: server.port), time: target)
        XCTAssertEqual(server.commands, [1000, 202])
        XCTAssertEqual(server.setPayload, target.encoded)
        XCTAssertEqual(receipt.target, target)
    }

    func testPhoneSyncTimeIsCapturedNearTheCommand() async throws {
        let server = try await ZKFixtureServer()
        defer { server.stop() }
        let profile = ZKDeviceProfile(name: "Fixture", host: "127.0.0.1", port: server.port)
        let stalePreview = ZKClockTime(year: 2000, month: 1, day: 1, hour: 0, minute: 0, second: 0)
        let receipt = try await ZKClient(timeout: 2).setClockOnce(profile: profile, time: stalePreview, syncPhoneTime: true)
        let zone = TimeZone(identifier: profile.timeZoneID)!
        let now = ZKClockTime(date: Date(), timeZone: zone)
        XCTAssertEqual(server.commands, [1000, 202])
        XCTAssertEqual(server.setPayload, receipt.target.encoded)
        let receiptDate = try XCTUnwrap(receipt.target.date(in: zone))
        let currentDate = try XCTUnwrap(now.date(in: zone))
        XCTAssertLessThan(abs(receiptDate.timeIntervalSince(currentDate)), 2)
    }

    func testReadOnlyAttendanceUsesBufferedCommandsAndNeverWritesEvents() async throws {
        for recordSize in [8, 16, 40] {
            let server = try await ZKAttendanceFixtureServer(recordSize: recordSize)
            let profile = ZKDeviceProfile(name: "Synthetic", host: "127.0.0.1", port: server.port, timeZoneID: "UTC")
            let snapshot = try await ZKClient(timeout: 3).readAttendance(profile: profile)
            XCTAssertEqual(snapshot.deviceRecordCount, 2)
            XCTAssertEqual(snapshot.records.count, 2)
            XCTAssertEqual(snapshot.records.map(\.userID), ["12", "13"])
            XCTAssertEqual(snapshot.records.map(\.status), [0, 1])
            XCTAssertEqual(snapshot.records.first?.timestamp, ZKClockTime(year: 2026, month: 10, day: 29, hour: 8, minute: 1, second: 0).date(in: TimeZone(secondsFromGMT: 0)!))
            XCTAssertEqual(server.commands, [1000, 50, 1503, 1504, 1502])
            XCTAssertFalse(server.commands.contains { [202, 14, 15, 1507].contains($0) })
            server.stop()
        }
    }
}

final class AttendanceArchiveSyncTests: XCTestCase {
    func testRepeatedReadIsIdempotentAndCreatesIDOnlyEmployees() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = try ArchiveStore(url: folder.appendingPathComponent("local.sqlite3"))
        let time = ZKClockTime(year: 2026, month: 10, day: 29, hour: 8, minute: 1, second: 0)
        let raw = [UInt8(12), 0, 0] + time.encoded! + [0]
        let record = ZKAttendanceRecord(userID: "12", uid: "12", timestamp: time.date(in: TimeZone(secondsFromGMT: 0)!)!, raw: raw, status: 0, punch: 0)
        let first = try store.importAttendance([record], deviceHost: "10.0.0.20", timeZone: TimeZone(secondsFromGMT: 0)!)
        let second = try store.importAttendance([record], deviceHost: "10.0.0.20", timeZone: TimeZone(secondsFromGMT: 0)!)
        XCTAssertEqual(first.recordsInserted, 1)
        XCTAssertEqual(second.recordsInserted, 0)
        XCTAssertEqual(try store.counts().records, 1)
        XCTAssertEqual(try store.employees().first?.displayName, "")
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

final class ArchiveScaleTests: XCTestCase {
    func testReadOnlyArchiveImportDedupAndBackupWithFiftyThousandSyntheticRecords() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let sourceURL = folder.appendingPathComponent("synthetic-50k.sqlite3")
        let localURL = folder.appendingPathComponent("local.sqlite3")
        let totalRecords = 50_000
        let employeeCount = 100

        var source: OpaquePointer?
        guard sqlite3_open(sourceURL.path, &source) == SQLITE_OK, let source else {
            throw NSError(domain: "ArchiveScaleTests", code: 1)
        }
        defer { sqlite3_close(source) }
        let schema = """
            CREATE TABLE device_punches(source_key TEXT PRIMARY KEY,user_id TEXT NOT NULL,occurred TEXT NOT NULL,uid TEXT NOT NULL,status INTEGER NOT NULL,punch INTEGER NOT NULL,occurrence INTEGER NOT NULL,first_seen TEXT NOT NULL,last_seen TEXT NOT NULL);
            CREATE TABLE device_users(user_id TEXT PRIMARY KEY,display_name TEXT NOT NULL,last_seen TEXT NOT NULL);
            BEGIN IMMEDIATE;
            """
        guard sqlite3_exec(source, schema, nil, nil, nil) == SQLITE_OK else {
            throw NSError(domain: "ArchiveScaleTests", code: 2)
        }

        let insertPunchSQL = "INSERT INTO device_punches VALUES(?,?,?,?,?,?,?,?,?)"
        var punch: OpaquePointer?
        guard sqlite3_prepare_v2(source, insertPunchSQL, -1, &punch, nil) == SQLITE_OK, let punch else {
            throw NSError(domain: "ArchiveScaleTests", code: 3)
        }
        defer { sqlite3_finalize(punch) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for index in 0..<totalRecords {
            let userID = String(index % employeeCount + 1)
            let day = index % 28 + 1
            let hour = index / 60 % 10 + 8
            let minute = index / 10 % 60
            let second = index * 7 % 60
            let occurred = String(format: "2026-01-%02d %02d:%02d:%02d", day, hour, minute, second)
            let sourceKey = "synthetic:\(index)"
            let uid = String(index % 32_000 + 1)
            sqlite3_reset(punch); sqlite3_clear_bindings(punch)
            sqlite3_bind_text(punch, 1, sourceKey, -1, transient)
            sqlite3_bind_text(punch, 2, userID, -1, transient)
            sqlite3_bind_text(punch, 3, occurred, -1, transient)
            sqlite3_bind_text(punch, 4, uid, -1, transient)
            sqlite3_bind_int(punch, 5, 0); sqlite3_bind_int(punch, 6, Int32(index % 3))
            sqlite3_bind_int(punch, 7, 1)
            sqlite3_bind_text(punch, 8, "2026-01-31T23:59:00Z", -1, transient)
            sqlite3_bind_text(punch, 9, "2026-01-31T23:59:00Z", -1, transient)
            guard sqlite3_step(punch) == SQLITE_DONE else { throw NSError(domain: "ArchiveScaleTests", code: 4) }
        }
        var userStatement: OpaquePointer?
        guard sqlite3_prepare_v2(source, "INSERT INTO device_users VALUES(?,?,?)", -1, &userStatement, nil) == SQLITE_OK,
              let userStatement else { throw NSError(domain: "ArchiveScaleTests", code: 5) }
        defer { sqlite3_finalize(userStatement) }
        for index in 1...employeeCount {
            sqlite3_reset(userStatement); sqlite3_clear_bindings(userStatement)
            sqlite3_bind_text(userStatement, 1, String(index), -1, transient)
            sqlite3_bind_text(userStatement, 2, "Synthetic Employee \(index)", -1, transient)
            sqlite3_bind_text(userStatement, 3, "2026-01-31T23:59:00Z", -1, transient)
            guard sqlite3_step(userStatement) == SQLITE_DONE else { throw NSError(domain: "ArchiveScaleTests", code: 6) }
        }
        guard sqlite3_exec(source, "COMMIT; PRAGMA journal_mode=DELETE;", nil, nil, nil) == SQLITE_OK else {
            throw NSError(domain: "ArchiveScaleTests", code: 7)
        }
        let sourceDigest = SHA256.hash(data: try Data(contentsOf: sourceURL))
        let store = try ArchiveStore(url: localURL)
        let importStarted = ProcessInfo.processInfo.systemUptime
        let imported = try store.importArchive(from: sourceURL)
        let importDuration = ProcessInfo.processInfo.systemUptime - importStarted
        print("[SYNTHETIC ARCHIVE] imported \(totalRecords) rows in \(String(format: "%.2f", importDuration)) seconds")
        XCTAssertEqual(imported, ArchiveImportResult(recordsRead: totalRecords, recordsInserted: totalRecords, usersRead: employeeCount, alreadyImported: false))
        XCTAssertLessThan(importDuration, 180, "50,000-record import exceeded the three-minute performance budget")
        XCTAssertEqual(try store.counts().records, totalRecords)
        XCTAssertEqual(try store.counts().employees, employeeCount)
        XCTAssertEqual(try store.employees().count, employeeCount)
        XCTAssertTrue(try store.employees(search: "Synthetic Employee 42").contains { $0.userID == "42" })

        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let reportToday = utc.date(from: DateComponents(year: 2026, month: 1, day: 31))!
        let report = try store.monthReport(userID: "42", month: "2026-01", timeZone: utc.timeZone, today: reportToday)
        XCTAssertEqual(report.days.count, 31)
        XCTAssertEqual(report.days.reduce(0) { $0 + $1.count }, 500)

        let duplicateImport = try store.importArchive(from: sourceURL)
        XCTAssertTrue(duplicateImport.alreadyImported)
        XCTAssertEqual(duplicateImport.recordsInserted, 0)
        XCTAssertEqual(try store.counts().records, totalRecords)
        XCTAssertEqual(SHA256.hash(data: try Data(contentsOf: sourceURL)), sourceDigest, "the source archive must remain byte-for-byte unchanged")

        let backup = try store.encryptedBackup(passphrase: "Synthetic archive scale!2026")
        XCTAssertFalse(String(decoding: backup, as: UTF8.self).contains("Synthetic Employee"))
        let restored = try ArchiveStore(url: folder.appendingPathComponent("restored.sqlite3"))
        let restoreResult = try restored.restoreEncryptedBackup(backup, passphrase: "Synthetic archive scale!2026")
        XCTAssertEqual(restoreResult.recordsInserted, totalRecords)
        XCTAssertEqual(try restored.counts().records, totalRecords)
        XCTAssertEqual(try restored.counts().employees, employeeCount)
        XCTAssertTrue(try restored.restoreEncryptedBackup(backup, passphrase: "Synthetic archive scale!2026").alreadyImported)
    }
}

private final class ZKFixtureServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "zkclock.fixture")
    private let lock = NSLock()
    private var received: [UInt16] = []
    private var timePayload: [UInt8]?
    private var authBody: [UInt8]?
    private let silentConnectionCount: Int
    private let connectResponseCode: UInt16
    private let authResponseCode: UInt16
    private let clockResponseCode: UInt16
    private var acceptedConnections = 0
    private var retainedConnections: [NWConnection] = []
    var port: UInt16 { listener.port?.rawValue ?? 0 }
    var commands: [UInt16] { lock.withLock { received } }
    var setPayload: [UInt8]? { lock.withLock { timePayload } }
    var authRequestBody: [UInt8]? { lock.withLock { authBody } }

    init(silentConnections: Int = 0, connectResponseCode: UInt16 = 2000, authResponseCode: UInt16 = 2000, clockResponseCode: UInt16 = 2000) async throws {
        silentConnectionCount = silentConnections
        self.connectResponseCode = connectResponseCode
        self.authResponseCode = authResponseCode
        self.clockResponseCode = clockResponseCode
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

    func stop() {
        listener.cancel()
        let connections = lock.withLock { retainedConnections }
        connections.forEach { $0.cancel() }
    }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        let shouldBeSilent = lock.withLock {
            retainedConnections.append(connection)
            acceptedConnections += 1
            return acceptedConnections <= silentConnectionCount
        }
        guard !shouldBeSilent else { return }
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
            if command == 1102 { authBody = requestBody }
        }
        let sid = command == 1000 ? UInt16(123) : ZKProtocol.u16(requestBody, 4)
        let replyID: UInt16 = command == 1000 ? 1 : 2
        let payload: [UInt8] = command == 201 ? [0x70, 0x99, 0x64, 0x33] : []
        var body = [UInt8](repeating: 0, count: 8 + payload.count)
        let responseCode = command == 1000 ? connectResponseCode : command == 1102 ? authResponseCode : command == 201 ? clockResponseCode : 2000
        ZKProtocol.put16(responseCode, into: &body, at: 0); ZKProtocol.put16(sid, into: &body, at: 4); ZKProtocol.put16(replyID, into: &body, at: 6)
        if !payload.isEmpty { body.replaceSubrange(8..., with: payload) }
        var packet = [UInt8](repeating: 0, count: 8 + body.count)
        ZKProtocol.put16(ZKProtocol.magic.0, into: &packet, at: 0); ZKProtocol.put16(ZKProtocol.magic.1, into: &packet, at: 2)
        ZKProtocol.put32(UInt32(body.count), into: &packet, at: 4); packet.replaceSubrange(8..., with: body)
        connection.send(content: Data(packet), completion: .contentProcessed { [weak self] _ in
            self?.readHeader(connection)
        })
    }
}

private final class ZKAttendanceFixtureServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "zkclock.attendance.fixture")
    private let lock = NSLock()
    private var received: [UInt16] = []
    private let rows: [[UInt8]]
    var port: UInt16 { listener.port?.rawValue ?? 0 }
    var commands: [UInt16] { lock.withLock { received } }

    init(recordSize: Int) async throws {
        func row(_ uid: UInt16, _ time: ZKClockTime, _ status: UInt8, size: Int) -> [UInt8] {
            switch size {
            case 8: return [UInt8(uid & 255), UInt8(uid >> 8), status] + time.encoded! + [UInt8(uid % 2)]
            case 16: return [UInt8(uid & 255), UInt8(uid >> 8), 0, 0] + time.encoded! + [status, UInt8(uid % 2), 0, 0, 0, 0, 0, 0]
            default:
                let encodedUserID = Array(String(uid).utf8)
                var name = encodedUserID
                name.append(contentsOf: [UInt8](repeating: 0, count: 24 - encodedUserID.count))
                let encodedTime = time.encoded!
                var record = [UInt8]()
                record.reserveCapacity(40)
                record.append(UInt8(uid & 255)); record.append(UInt8(uid >> 8))
                record.append(contentsOf: name); record.append(status)
                record.append(contentsOf: encodedTime); record.append(UInt8(uid % 2))
                record.append(contentsOf: [UInt8](repeating: 0, count: 8))
                return record
            }
        }
        rows = [row(12, ZKClockTime(year: 2026, month: 10, day: 29, hour: 8, minute: 1, second: 0), 0, size: recordSize),
                row(13, ZKClockTime(year: 2026, month: 10, day: 29, hour: 16, minute: 2, second: 0), 1, size: recordSize)]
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
    private func accept(_ connection: NWConnection) { connection.start(queue: queue); readRequest(connection) }

    private func readRequest(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 8, maximumLength: 8) { [weak self] headerData, _, _, error in
            guard let self, error == nil, let headerData, headerData.count == 8 else { return }
            let header = Array(headerData); let length = Int(ZKProtocol.u32(header, 4))
            guard (8...128).contains(length) else { return }
            connection.receive(minimumIncompleteLength: length, maximumLength: length) { bodyData, _, _, bodyError in
                guard bodyError == nil, let bodyData, bodyData.count == length else { return }
                self.respond(connection, body: Array(bodyData))
            }
        }
    }

    private func respond(_ connection: NWConnection, body: [UInt8]) {
        let command = ZKProtocol.u16(body, 0)
        lock.withLock { received.append(command) }
        let sid = command == 1000 ? UInt16(123) : ZKProtocol.u16(body, 4)
        switch command {
        case 1000:
            send(connection, inner: response(code: 2000, sid: sid, replyID: ZKProtocol.u16(body, 6), payload: [])) { self.readRequest(connection) }
        case 50:
            var memory = [UInt8](repeating: 0, count: 80)
            ZKProtocol.put32(2, into: &memory, at: 32)
            send(connection, inner: response(code: 2000, sid: sid, replyID: ZKProtocol.u16(body, 6), payload: memory)) { self.readRequest(connection) }
        case 1503:
            var size = [UInt8](repeating: 0, count: 5)
            ZKProtocol.put32(UInt32(rows.reduce(0) { $0 + $1.count } + 4), into: &size, at: 1)
            send(connection, inner: response(code: 1500, sid: sid, replyID: ZKProtocol.u16(body, 6), payload: size)) { self.readRequest(connection) }
        case 1504:
            let start = Int(ZKProtocol.u32(body, 8)), count = Int(ZKProtocol.u32(body, 12))
            let data = [UInt8](withSizeHeader()) + rows.flatMap { $0 }
            guard start >= 0, count > 0, start + count <= data.count else { return }
            let chunk = Array(data[start..<(start + count)])
            let frame = Array(response(code: 1501, sid: sid, replyID: ZKProtocol.u16(body, 6), payload: []).dropFirst(8))
            var outer = [UInt8](repeating: 0, count: 8)
            ZKProtocol.put16(ZKProtocol.magic.0, into: &outer, at: 0); ZKProtocol.put16(ZKProtocol.magic.1, into: &outer, at: 2)
            ZKProtocol.put32(UInt32(8 + chunk.count), into: &outer, at: 4)
            sendBytes(connection, bytes: outer + frame + chunk) { self.readRequest(connection) }
        case 1502:
            send(connection, inner: response(code: 2000, sid: sid, replyID: ZKProtocol.u16(body, 6), payload: [])) { self.readRequest(connection) }
        default:
            send(connection, inner: response(code: 2000, sid: sid, replyID: ZKProtocol.u16(body, 6), payload: [])) { self.readRequest(connection) }
        }
    }

    private func withSizeHeader() -> [UInt8] {
        var result = [UInt8](repeating: 0, count: 4)
        ZKProtocol.put32(UInt32(rows.reduce(0) { $0 + $1.count }), into: &result, at: 0)
        return result
    }

    private func response(code: UInt16, sid: UInt16, replyID: UInt16, payload: [UInt8]) -> [UInt8] {
        var frame = [UInt8](repeating: 0, count: 8 + payload.count)
        ZKProtocol.put16(code, into: &frame, at: 0); ZKProtocol.put16(sid, into: &frame, at: 4); ZKProtocol.put16(replyID, into: &frame, at: 6)
        if !payload.isEmpty { frame.replaceSubrange(8..., with: payload) }
        var outer = [UInt8](repeating: 0, count: 8)
        ZKProtocol.put16(ZKProtocol.magic.0, into: &outer, at: 0); ZKProtocol.put16(ZKProtocol.magic.1, into: &outer, at: 2)
        ZKProtocol.put32(UInt32(frame.count), into: &outer, at: 4)
        return outer + frame
    }

    private func send(_ connection: NWConnection, inner: [UInt8], completion: @escaping @Sendable () -> Void) {
        sendBytes(connection, bytes: inner, completion: completion)
    }

    private func sendBytes(_ connection: NWConnection, bytes: [UInt8], completion: @escaping @Sendable () -> Void) {
        connection.send(content: Data(bytes), completion: .contentProcessed { _ in completion() })
    }
}
