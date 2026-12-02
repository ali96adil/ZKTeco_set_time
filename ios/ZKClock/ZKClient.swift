import Foundation
import Network

struct ZKAttendanceRecord: Equatable {
    let userID: String
    let uid: String
    let timestamp: Date
    let raw: [UInt8]
    let status: Int
    let punch: Int
}

struct ZKAttendanceSnapshot: Equatable {
    let records: [ZKAttendanceRecord]
    let deviceRecordCount: Int
}

struct ZKClockWriteReceipt: Equatable {
    let target: ZKClockTime
    let issuedAt: Date
}

enum ZKClientError: Error, LocalizedError {
    case deviceChangedSincePreview
    case connectionTimedOut
    case connectionFailed
    var errorDescription: String? {
        switch self {
        case .deviceChangedSincePreview: "The terminal clock changed since the preview. No correction was sent. Read the clock and prepare again."
        case .connectionTimedOut: "Connection timed out. Confirm the iPhone is on the expected Wi-Fi and the ZKTeco device is reachable."
        case .connectionFailed: "Could not connect to the ZKTeco device. Check its address, port, Wi-Fi route, and Local Network permission."
        }
    }
}

struct ZKClockCommandUncertainError: Error, LocalizedError {
    let underlying: Error
    let target: ZKClockTime
    let issuedAt: Date
    var errorDescription: String? { underlying.localizedDescription }
}

struct ZKClockCommandRejectedError: Error, LocalizedError {
    let code: UInt16
    var errorDescription: String? { "ZKTeco rejected the clock command (code \(code))." }
}

struct ZKDeviceProfile: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var host: String
    var port: UInt16 = 4370
    var timeZoneID = "Asia/Baghdad"
    var networkName = ""
    var secondaryNetworkName: String?
    var m5Host: String?
    var m5PreviousIP: String?
}

/// A local-only profile payload passed by the private install script at first launch.
/// It is intentionally not a bundled default and must never contain Wi-Fi passwords.
struct ZKLocalProfileBootstrap: Codable, Equatable {
    var name: String
    var host: String
    var port: UInt16
    var timeZoneID: String
    var networkName: String
    var secondaryNetworkName: String?
    var communicationKey: UInt32
    var m5Host: String?
    var m5PreviousIP: String?

    var profile: ZKDeviceProfile {
        ZKDeviceProfile(name: name, host: host, port: port, timeZoneID: timeZoneID,
                        networkName: networkName, secondaryNetworkName: secondaryNetworkName,
                        m5Host: m5Host, m5PreviousIP: m5PreviousIP)
    }
}

struct ZKClient {
    var timeout: TimeInterval = 6

    func readClock(profile: ZKDeviceProfile, password: UInt32 = 0) async throws -> ZKClockTime {
        let session = try Session(host: profile.host, port: profile.port, timeout: timeout)
        defer { session.close() }
        let connected = try await session.exchange(ZKProtocol.frame(command: 1000, session: 0, replyID: 0))
        let connectReply = try ZKProtocol.replyBody(from: connected)
        guard ZKProtocol.u16(connectReply, 0) == 2000 else { throw ZKProtocolError.rejected(ZKProtocol.u16(connectReply, 0)) }
        let sessionID = ZKProtocol.u16(connectReply, 4)
        var replyID = ZKProtocol.u16(connectReply, 6)
        if password != 0 {
            let auth = try await session.exchange(Self.authRequest(session: sessionID, replyID: replyID, key: password))
            let authReply = try ZKProtocol.replyBody(from: auth)
            guard ZKProtocol.u16(authReply, 0) == 2000 else { throw ZKProtocolError.rejected(ZKProtocol.u16(authReply, 0)) }
            replyID = ZKProtocol.u16(authReply, 6)
        }
        let response = try await session.exchange(ZKProtocol.timeRequest(session: sessionID, replyID: replyID))
        let body = try ZKProtocol.replyBody(from: response)
        guard ZKProtocol.u16(body, 0) == 2000 else { throw ZKProtocolError.rejected(ZKProtocol.u16(body, 0)) }
        guard body.count >= 12, let time = ZKClockTime.decode(Array(body[8..<12])) else { throw ZKProtocolError.invalidReply }
        return time
    }

    func setClockOnce(profile: ZKDeviceProfile, time: ZKClockTime, password: UInt32 = 0, syncPhoneTime: Bool = false) async throws -> ZKClockWriteReceipt {
        let session = try Session(host: profile.host, port: profile.port, timeout: timeout)
        defer { session.close() }
        let connected = try await session.exchange(ZKProtocol.frame(command: 1000, session: 0, replyID: 0))
        let connectReply = try ZKProtocol.replyBody(from: connected)
        guard ZKProtocol.u16(connectReply, 0) == 2000 else { throw ZKProtocolError.rejected(ZKProtocol.u16(connectReply, 0)) }
        let sid = ZKProtocol.u16(connectReply, 4)
        let rid = ZKProtocol.u16(connectReply, 6)
        var nextID = rid
        if password != 0 {
            let auth = try ZKProtocol.replyBody(from: await session.exchange(Self.authRequest(session: sid, replyID: rid, key: password)))
            guard ZKProtocol.u16(auth, 0) == 2000 else { throw ZKProtocolError.rejected(ZKProtocol.u16(auth, 0)) }
            nextID = ZKProtocol.u16(auth, 6)
        }
        let zone = TimeZone(identifier: profile.timeZoneID) ?? .current
        let target = syncPhoneTime ? ZKClockTime(date: Date(), timeZone: zone) : time
        let request = try ZKProtocol.setTimeRequest(target, session: sid, replyID: nextID)
        let issuedAt = Date()
        do {
            let setReply = try ZKProtocol.replyBody(from: await session.exchange(request))
            let responseCode = ZKProtocol.u16(setReply, 0)
            guard responseCode == 2000 else { throw ZKClockCommandRejectedError(code: responseCode) }
        } catch let rejected as ZKClockCommandRejectedError {
            throw rejected
        } catch let rejected as ZKProtocolError {
            throw ZKClockCommandUncertainError(underlying: rejected, target: target, issuedAt: issuedAt)
        } catch {
            throw ZKClockCommandUncertainError(underlying: error, target: target, issuedAt: issuedAt)
        }
        return ZKClockWriteReceipt(target: target, issuedAt: issuedAt)
    }

    static func matchesClockPreview(_ observed: ZKClockTime, preview: ZKClockTime, previewReadAt: Date, checkedAt: Date, timeZone: TimeZone, tolerance: TimeInterval = 3) -> Bool {
        guard let observedDate = observed.date(in: timeZone),
              let previewDate = preview.date(in: timeZone) else { return false }
        let expected = previewDate.addingTimeInterval(checkedAt.timeIntervalSince(previewReadAt))
        return abs(observedDate.timeIntervalSince(expected)) <= tolerance
    }

    /// Reads only attendance memory. It deliberately does not download user templates,
    /// clear attendance, or issue any device write command.
    func readAttendance(profile: ZKDeviceProfile, password: UInt32 = 0) async throws -> ZKAttendanceSnapshot {
        let session = try Session(host: profile.host, port: profile.port, timeout: max(timeout, 30))
        defer { session.close() }
        let connected = try ZKProtocol.replyBody(from: await session.exchange(ZKProtocol.frame(command: 1000, session: 0, replyID: 0)))
        guard ZKProtocol.u16(connected, 0) == 2000 else { throw ZKProtocolError.rejected(ZKProtocol.u16(connected, 0)) }
        let sid = ZKProtocol.u16(connected, 4)
        var rid = ZKProtocol.u16(connected, 6)
        if password != 0 {
            let auth = try ZKProtocol.replyBody(from: await session.exchange(Self.authRequest(session: sid, replyID: rid, key: password)))
            guard ZKProtocol.u16(auth, 0) == 2000 else { throw ZKProtocolError.rejected(ZKProtocol.u16(auth, 0)) }
            rid = ZKProtocol.u16(auth, 6)
        }

        let sizes = try ZKProtocol.replyBody(from: await session.exchange(ZKProtocol.frame(command: 50, session: sid, replyID: rid)))
        guard ZKProtocol.u16(sizes, 0) == 2000, sizes.count >= 40 else { throw ZKProtocolError.invalidReply }
        rid = ZKProtocol.u16(sizes, 6)
        let expectedRecords = Int(Int32(bitPattern: ZKProtocol.u32(sizes, 8 + 32)))
        guard expectedRecords >= 0, expectedRecords <= 2_000_000 else { throw ZKProtocolError.invalidReply }
        if expectedRecords == 0 { return ZKAttendanceSnapshot(records: [], deviceRecordCount: 0) }

        // CMD_ATTLOG_RRQ is wrapped in pyzk's buffered-read command (1503).
        let payload: [UInt8] = [1, 13, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        let first = try await session.exchangeLarge(ZKProtocol.frame(command: 1503, session: sid, replyID: rid, payload: payload), maximumBytes: 64 * 1024 * 1024)
        let firstBody = try ZKProtocol.replyBody(from: first, maximumLength: 64 * 1024 * 1024)
        rid = ZKProtocol.u16(firstBody, 6)
        let responseCode = ZKProtocol.u16(firstBody, 0)
        var attendanceData: [UInt8]
        if responseCode == 1501 { // Firmware returned data directly in one TCP frame.
            attendanceData = Array(firstBody.dropFirst(8))
        } else if responseCode == 1500 {
            // pyzk's buffered-read response prefixes its byte count with one status byte.
            guard firstBody.count >= 13 else { throw ZKProtocolError.invalidReply }
            let size = Int(ZKProtocol.u32(firstBody, 9))
            guard (4...64 * 1024 * 1024).contains(size) else { throw ZKProtocolError.invalidReply }
            var collected: [UInt8] = []; collected.reserveCapacity(size)
            let maximumChunk = 0xFFC0
            var start = 0
            while start < size {
                let chunkSize = min(maximumChunk, size - start)
                var chunkPayload = [UInt8](repeating: 0, count: 8)
                ZKProtocol.put32(UInt32(start), into: &chunkPayload, at: 0)
                ZKProtocol.put32(UInt32(chunkSize), into: &chunkPayload, at: 4)
                let result = try await session.exchangeDataChunk(ZKProtocol.frame(command: 1504, session: sid, replyID: rid, payload: chunkPayload), expectedSize: chunkSize)
                collected.append(contentsOf: result.bytes)
                rid = result.replyID
                start += chunkSize
            }
            let freed = try ZKProtocol.replyBody(from: await session.exchange(ZKProtocol.frame(command: 1502, session: sid, replyID: rid)))
            guard ZKProtocol.u16(freed, 0) == 2000 else { throw ZKProtocolError.invalidReply }
            attendanceData = collected
        } else {
            throw ZKProtocolError.rejected(responseCode)
        }
        guard attendanceData.count >= 4 else { return ZKAttendanceSnapshot(records: [], deviceRecordCount: expectedRecords) }
        let byteCount = Int(ZKProtocol.u32(attendanceData, 0))
        guard byteCount <= attendanceData.count - 4 else { throw ZKProtocolError.invalidReply }
        let recordsData = Array(attendanceData[4..<(4 + byteCount)])
        guard byteCount % expectedRecords == 0 else { throw ZKProtocolError.invalidReply }
        let recordSize = byteCount / expectedRecords
        guard [8, 16, 40].contains(recordSize) else { throw ZKProtocolError.invalidReply }
        var records: [ZKAttendanceRecord] = []; records.reserveCapacity(min(expectedRecords, byteCount / recordSize))
        for offset in stride(from: 0, to: byteCount, by: recordSize) {
            let raw = Array(recordsData[offset..<(offset + recordSize)])
            let record: ZKAttendanceRecord?
            switch recordSize {
            case 8:
                let uid = Int(ZKProtocol.u16(raw, 0)), time = ZKClockTime.decode(Array(raw[3..<7]))
                record = time.flatMap { $0.date(in: TimeZone(identifier: profile.timeZoneID) ?? .current).map { ZKAttendanceRecord(userID: String(uid), uid: String(uid), timestamp: $0, raw: raw, status: Int(raw[2]), punch: Int(raw[7])) } }
            case 16:
                let uid = String(ZKProtocol.u32(raw, 0)), time = ZKClockTime.decode(Array(raw[4..<8]))
                record = time.flatMap { $0.date(in: TimeZone(identifier: profile.timeZoneID) ?? .current).map { ZKAttendanceRecord(userID: uid, uid: uid, timestamp: $0, raw: raw, status: Int(raw[8]), punch: Int(raw[9])) } }
            default:
                let uid = String(ZKProtocol.u16(raw, 0))
                let nameBytes = Array(raw[2..<26]); let end = nameBytes.firstIndex(of: 0) ?? nameBytes.endIndex
                let userID = String(decoding: nameBytes[..<end], as: UTF8.self)
                let time = ZKClockTime.decode(Array(raw[27..<31]))
                record = time.flatMap { $0.date(in: TimeZone(identifier: profile.timeZoneID) ?? .current).map { ZKAttendanceRecord(userID: userID.isEmpty ? uid : userID, uid: uid, timestamp: $0, raw: raw, status: Int(raw[26]), punch: Int(raw[31])) } }
            }
            guard let record else { throw ZKProtocolError.invalidReply }
            records.append(record)
        }
        return ZKAttendanceSnapshot(records: records, deviceRecordCount: expectedRecords)
    }

    private static func authRequest(session: UInt16, replyID: UInt16, key: UInt32) -> [UInt8] {
        var reversed: UInt32 = 0
        for i in 0..<32 { reversed = (reversed << 1) | ((key >> i) & 1) }
        var bytes = [UInt8](repeating: 0, count: 4)
        ZKProtocol.put32(reversed &+ UInt32(session), into: &bytes, at: 0)
        for (i, magic) in [UInt8(90), 75, 83, 79].enumerated() { bytes[i] ^= magic }
        let swapped = [bytes[2], bytes[3], bytes[0], bytes[1]]
        let authData = [swapped[0] ^ 50, swapped[1] ^ 50, UInt8(50), swapped[3] ^ 50]
        var body = [UInt8](repeating: 0, count: 12)
        ZKProtocol.put16(1102, into: &body, at: 0); ZKProtocol.put16(session, into: &body, at: 4); ZKProtocol.put16(replyID, into: &body, at: 6)
        body.replaceSubrange(8..<12, with: authData)
        ZKProtocol.put16(ZKProtocol.checksum(body), into: &body, at: 2)
        let nextID = replyID == 65_534 ? 0 : replyID + 1; ZKProtocol.put16(nextID, into: &body, at: 6)
        var packet = [UInt8](repeating: 0, count: 20)
        ZKProtocol.put16(ZKProtocol.magic.0, into: &packet, at: 0); ZKProtocol.put16(ZKProtocol.magic.1, into: &packet, at: 2)
        ZKProtocol.put32(12, into: &packet, at: 4); packet.replaceSubrange(8..<20, with: body)
        return packet
    }
}

private final class Session: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "zkclock.network")
    private let timeout: TimeInterval
    private let timeoutLock = NSLock()
    private var didTimeOut = false
    private var started = false
    init(host: String, port: UInt16, timeout: TimeInterval) throws {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { throw ZKProtocolError.invalidFrame }
        connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        self.timeout = timeout
    }
    func exchange(_ request: [UInt8]) async throws -> [UInt8] {
        try await performExchange(request)
    }
    func exchangeLarge(_ request: [UInt8], maximumBytes: Int) async throws -> [UInt8] {
        try await withTimeout {
            try await self.startIfNeeded()
            try await self.send(request)
            let outer = try await self.receiveExactly(8)
            try self.validateOuterHeader(outer)
            let length = Int(ZKProtocol.u32(outer, 4))
            guard (8...maximumBytes).contains(length) else { throw ZKProtocolError.invalidFrame }
            let frame = try await self.receiveExactly(length)
            guard frame.count >= 8 else { throw ZKProtocolError.invalidFrame }
            return outer + frame
        }
    }
    func exchangeDataChunk(_ request: [UInt8], expectedSize: Int) async throws -> (bytes: [UInt8], replyID: UInt16) {
        try await withTimeout {
            try await self.startIfNeeded()
            try await self.send(request)
            let outer = try await self.receiveExactly(8)
            try self.validateOuterHeader(outer)
            let length = Int(ZKProtocol.u32(outer, 4))
            guard length == expectedSize + 8 else { throw ZKProtocolError.invalidReply }
            let dataHeader = try await self.receiveExactly(8)
            guard ZKProtocol.u16(dataHeader, 0) == 1501 else { throw ZKProtocolError.invalidReply }
            let chunk = try await self.receiveExactly(expectedSize)
            return (chunk, ZKProtocol.u16(dataHeader, 6))
        }
    }
    private func performExchange(_ request: [UInt8]) async throws -> [UInt8] {
        try await withTimeout {
            try await self.startIfNeeded()
            try await self.send(request)
            let header = try await self.receiveExactly(8)
            try self.validateOuterHeader(header)
            let length = Int(ZKProtocol.u32(header, 4))
            guard (8...65_536).contains(length) else { throw ZKProtocolError.invalidFrame }
            return header + (try await self.receiveExactly(length))
        }
    }
    private func withTimeout<T>(_ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        timeoutLock.withLock { didTimeOut = false }
        let timeoutWork = DispatchWorkItem {
            self.timeoutLock.withLock { self.didTimeOut = true }
            self.connection.cancel()
        }
        queue.asyncAfter(deadline: .now() + timeout, execute: timeoutWork)
        defer { timeoutWork.cancel() }
        do {
            return try await withTaskCancellationHandler {
                try await operation()
            } onCancel: {
                self.connection.cancel()
            }
        }
        catch {
            if Task.isCancelled { throw CancellationError() }
            if !Task.isCancelled && timeoutLock.withLock({ didTimeOut }) {
                throw ZKClientError.connectionTimedOut
            }
            if let urlError = error as? URLError, urlError.code == .cancelled {
                throw ZKClientError.connectionTimedOut
            }
            if let networkError = error as? NWError {
                switch networkError {
                case .posix(.ECONNREFUSED), .posix(.ENETUNREACH), .posix(.EHOSTUNREACH), .dns:
                    throw ZKClientError.connectionFailed
                default: throw networkError
                }
            }
            throw error
        }
    }
    private func startIfNeeded() async throws {
        guard !started else { return }
        started = true
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: self.connection.stateUpdateHandler = nil; continuation.resume()
                case .failed(let error): self.connection.stateUpdateHandler = nil; continuation.resume(throwing: error)
                case .cancelled: self.connection.stateUpdateHandler = nil; continuation.resume(throwing: URLError(.cancelled))
                default: break
                }
            }
            connection.start(queue: queue)
        }
    }
    private func send(_ request: [UInt8]) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: Data(request), completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }
    private func validateOuterHeader(_ header: [UInt8]) throws {
        guard header.count == 8, ZKProtocol.u16(header, 0) == ZKProtocol.magic.0,
              ZKProtocol.u16(header, 2) == ZKProtocol.magic.1 else { throw ZKProtocolError.invalidFrame }
    }
    private func receiveExactly(_ count: Int) async throws -> [UInt8] {
        var result: [UInt8] = []; result.reserveCapacity(count)
        while result.count < count {
            let remaining = count - result.count
            let part: [UInt8] = try await withCheckedThrowingContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: remaining) { data, _, complete, error in
                    if let error { continuation.resume(throwing: error) }
                    else if let data, !data.isEmpty { continuation.resume(returning: Array(data)) }
                    else if complete { continuation.resume(throwing: ZKProtocolError.invalidReply) }
                    else { continuation.resume(throwing: ZKProtocolError.invalidReply) }
                }
            }
            result.append(contentsOf: part)
        }
        return result
    }
    func close() { connection.cancel() }
}

struct M5AccountCredentials: Codable, Equatable, Sendable {
    var username: String
    var password: String
}

struct M5ClockReadReceipt: Equatable, Sendable {
    var clock: ZKClockTime
    var durationMilliseconds: Int?
}

enum M5ClockClientError: Error, LocalizedError {
    case invalidHost
    case credentialsRequired
    case unauthorized
    case rateLimited
    case terminalUnavailable
    case invalidResponse
    case tlsTrustRequired
    case connectionFailed

    var errorDescription: String? {
        switch self {
        case .invalidHost: "Enter the canonical M5 host zkclock.local."
        case .credentialsRequired: "Save the M5 account in this iPhone's Keychain first."
        case .unauthorized: "M5 login failed or its session expired. Check the M5 account."
        case .rateLimited: "M5 is limiting clock reads. Wait a few seconds before trying again."
        case .terminalUnavailable: "M5 is online but cannot reach the ZKTeco terminal."
        case .invalidResponse: "M5 returned an unexpected clock response."
        case .tlsTrustRequired: "iOS does not trust the M5 HTTPS certificate. Install and trust the M5 certificate on iPhone."
        case .connectionFailed: "Could not reach M5 over HTTPS. Check the current Wi-Fi and M5 host."
        }
    }
}

protocol M5HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

struct URLSessionM5Transport: M5HTTPTransport {
    private let session: URLSession

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpShouldSetCookies = false
            configuration.httpCookieStorage = nil
            self.session = URLSession(configuration: configuration)
        }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw M5ClockClientError.invalidResponse }
        return (data, http)
    }
}

/// Read-only adapter for the existing M5 HTTPS `/api/m9/read` route.
/// It relies on normal iOS TLS validation and never calls M5 mutation routes.
struct M5ClockClient: Sendable {
    private let transport: any M5HTTPTransport

    init(transport: any M5HTTPTransport = URLSessionM5Transport()) {
        self.transport = transport
    }

    func readClock(host: String, credentials: M5AccountCredentials) async throws -> M5ClockReadReceipt {
        let normalizedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalizedHost.lowercased() == "zkclock.local",
              let origin = Self.origin(for: normalizedHost),
              let loginURL = URL(string: origin + "/auth/login"),
              let readURL = URL(string: origin + "/api/m9/read") else {
            throw M5ClockClientError.invalidHost
        }
        guard !credentials.username.isEmpty, !credentials.password.isEmpty else {
            throw M5ClockClientError.credentialsRequired
        }

        var form = URLComponents()
        form.queryItems = [URLQueryItem(name: "user", value: credentials.username),
                           URLQueryItem(name: "password", value: credentials.password)]
        guard let body = form.percentEncodedQuery?.data(using: .utf8) else { throw M5ClockClientError.invalidResponse }
        var login = URLRequest(url: loginURL, timeoutInterval: 6)
        login.httpMethod = "POST"
        login.httpBody = body
        login.setValue(origin, forHTTPHeaderField: "Origin")
        login.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        let (loginData, loginResponse) = try await send(login)
        try validateHTTPStatus(loginResponse.statusCode)
        guard Self.responseIsOK(loginData),
              let setCookie = loginResponse.value(forHTTPHeaderField: "Set-Cookie"),
              let cookiePair = Self.validSessionCookie(setCookie) else {
            throw M5ClockClientError.unauthorized
        }

        var request = URLRequest(url: readURL, timeoutInterval: 8)
        request.httpMethod = "GET"
        request.setValue(cookiePair, forHTTPHeaderField: "Cookie")
        request.setValue(origin, forHTTPHeaderField: "Origin")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        let (data, response) = try await send(request)
        try validateHTTPStatus(response.statusCode)
        guard let payload = try? JSONDecoder().decode(M5ClockReadPayload.self, from: data),
              payload.ok, let clock = Self.parseClock(payload.deviceTime) else {
            throw M5ClockClientError.invalidResponse
        }
        return M5ClockReadReceipt(clock: clock, durationMilliseconds: payload.durationMilliseconds)
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do { return try await transport.send(request) }
        catch let error as URLError where [.serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
                                           .serverCertificateHasBadDate, .serverCertificateNotYetValid].contains(error.code) {
            throw M5ClockClientError.tlsTrustRequired
        } catch {
            throw M5ClockClientError.connectionFailed
        }
    }

    private func validateHTTPStatus(_ status: Int) throws {
        switch status {
        case 200: return
        case 401, 403: throw M5ClockClientError.unauthorized
        case 429: throw M5ClockClientError.rateLimited
        case 503: throw M5ClockClientError.terminalUnavailable
        default: throw M5ClockClientError.invalidResponse
        }
    }

    private static func origin(for host: String) -> String? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.port = 443
        guard let url = components.url, url.host != nil else { return nil }
        // Golden M5 firmware rejects login requests unless the Origin is this
        // canonical hostname; its HTTPS certificate and __Host cookie use it too.
        return "https://zkclock.local"
    }

    private static func responseIsOK(_ data: Data) -> Bool {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return json["ok"] as? Bool == true
    }

    private static func validSessionCookie(_ header: String) -> String? {
        guard let pair = header.split(separator: ";", maxSplits: 1).first.map(String.init),
              pair.hasPrefix("__Host-zkclock="),
              let token = pair.split(separator: "=", maxSplits: 1).last,
              token.count == 64, token.allSatisfy({ $0.isHexDigit }) else { return nil }
        return pair
    }

    private static func parseClock(_ value: String) -> ZKClockTime? {
        let fields = value.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard fields.count == 6 else { return nil }
        let clock = ZKClockTime(year: fields[0], month: fields[1], day: fields[2],
                                hour: fields[3], minute: fields[4], second: fields[5])
        return clock.date(in: TimeZone(secondsFromGMT: 0)!) == nil ? nil : clock
    }
}

private struct M5ClockReadPayload: Decodable {
    var ok: Bool
    var deviceTime: String
    var durationMilliseconds: Int?

    enum CodingKeys: String, CodingKey {
        case ok
        case deviceTime = "device_time"
        case durationMilliseconds = "duration_ms"
    }
}
