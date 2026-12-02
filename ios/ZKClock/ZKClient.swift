import Foundation
import Network

struct ZKDeviceProfile: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var host: String
    var port: UInt16 = 4370
    var timeZoneID = "Asia/Baghdad"
    var networkName = ""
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

    func setClockOnce(profile: ZKDeviceProfile, time: ZKClockTime, password: UInt32 = 0) async throws {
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
        let setReply = try ZKProtocol.replyBody(from: await session.exchange(ZKProtocol.setTimeRequest(time, session: sid, replyID: nextID)))
        guard ZKProtocol.u16(setReply, 0) == 2000 else { throw ZKProtocolError.rejected(ZKProtocol.u16(setReply, 0)) }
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
    private var started = false
    init(host: String, port: UInt16, timeout: TimeInterval) throws {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { throw ZKProtocolError.invalidFrame }
        connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        self.timeout = timeout
    }
    func exchange(_ request: [UInt8]) async throws -> [UInt8] {
        try await performExchange(request)
    }
    private func performExchange(_ request: [UInt8]) async throws -> [UInt8] {
        let timeoutWork = DispatchWorkItem { self.connection.cancel() }
        queue.asyncAfter(deadline: .now() + timeout, execute: timeoutWork)
        defer { timeoutWork.cancel() }
        if !started {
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
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: Data(request), completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
        let header = try await receive(minimum: 8, exact: 8)
        guard ZKProtocol.u16(header, 0) == ZKProtocol.magic.0, ZKProtocol.u16(header, 2) == ZKProtocol.magic.1 else { throw ZKProtocolError.invalidFrame }
        let length = Int(ZKProtocol.u32(header, 4))
        guard (8...64).contains(length) else { throw ZKProtocolError.invalidFrame }
        return header + (try await receive(minimum: length, exact: length))
    }
    private func receive(minimum: Int, exact: Int) async throws -> [UInt8] {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: minimum, maximumLength: exact) { data, _, _, error in
                if let error { continuation.resume(throwing: error) }
                else if let data, data.count >= minimum { continuation.resume(returning: Array(data)) }
                else { continuation.resume(throwing: ZKProtocolError.invalidReply) }
            }
        }
    }
    func close() { connection.cancel() }
}
