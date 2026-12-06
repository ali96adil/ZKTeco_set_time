import Foundation

struct ClockShortcut: Identifiable, Codable, Equatable {
    static let maximumCount = 12
    static let maximumNameLength = 32
    var id = UUID()
    var name: String
    var kind: Kind
    var value: Int = 0
    enum Kind: String, Codable, CaseIterable { case syncPhone, setFixed, shiftForward, shiftBackward }

    static func isValid(_ shortcut: ClockShortcut, timeZone: TimeZone = .current) -> Bool {
        let name = shortcut.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let containsControl = name.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
        guard !name.isEmpty, name.count <= maximumNameLength, !containsControl,
              !name.contains("<"), !name.contains(">") else { return false }
        switch shortcut.kind {
        case .syncPhone: return true
        case .setFixed:
            let date = Date(timeIntervalSince1970: TimeInterval(shortcut.value))
            let year = Calendar(identifier: .gregorian).dateComponents(in: timeZone, from: date).year ?? 0
            return (2000...2099).contains(year)
        case .shiftForward, .shiftBackward: return (1...86_400).contains(shortcut.value)
        }
    }
}

enum AppleClockSyncRequestStore {
    private static let key = "pendingAppleShortcutSync"

    static func request(in defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: key)
    }

    static func consumePending(in defaults: UserDefaults = .standard) -> Bool {
        guard defaults.bool(forKey: key) else { return false }
        defaults.removeObject(forKey: key)
        return true
    }
}

struct ZKClockTime: Equatable, Codable {
    var year: Int
    var month: Int
    var day: Int
    var hour: Int
    var minute: Int
    var second: Int

    init(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int) {
        self.year = year; self.month = month; self.day = day
        self.hour = hour; self.minute = minute; self.second = second
    }

    var date: Date? { date(in: TimeZone(identifier: "Asia/Baghdad") ?? .current) }

    func date(in timeZone: TimeZone) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var components = DateComponents()
        components.calendar = calendar
        components.timeZone = calendar.timeZone
        components.year = year; components.month = month; components.day = day
        components.hour = hour; components.minute = minute; components.second = second
        guard let value = calendar.date(from: components) else { return nil }
        let resolved = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: value)
        guard resolved.year == year, resolved.month == month, resolved.day == day,
              resolved.hour == hour, resolved.minute == minute, resolved.second == second else { return nil }
        return value
    }

    init(date: Date, timeZone: TimeZone = TimeZone(identifier: "Asia/Baghdad")!) {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        year = c.year ?? 2000; month = c.month ?? 1; day = c.day ?? 1
        hour = c.hour ?? 0; minute = c.minute ?? 0; second = c.second ?? 0
    }

    var compact: String { String(format: "%04d-%02d-%02d %02d:%02d:%02d", year, month, day, hour, minute, second) }

    var encoded: [UInt8]? {
        guard date != nil, (2000...2099).contains(year), (1...12).contains(month), (1...31).contains(day), (0...23).contains(hour), (0...59).contains(minute), (0...59).contains(second) else { return nil }
        let value = (((UInt32(year - 2000) * 12 + UInt32(month - 1)) * 31 + UInt32(day - 1)) * 86_400)
            + UInt32(hour * 3_600 + minute * 60 + second)
        return (0..<4).map { UInt8((value >> (8 * $0)) & 0xff) }
    }

    static func decode(_ bytes: [UInt8]) -> ZKClockTime? {
        guard bytes.count == 4 else { return nil }
        let value = bytes.enumerated().reduce(UInt32(0)) { $0 | (UInt32($1.element) << (8 * $1.offset)) }
        var rest = value
        let second = Int(rest % 60); rest /= 60
        let minute = Int(rest % 60); rest /= 60
        let hour = Int(rest % 24); rest /= 24
        let day = Int(rest % 31) + 1; rest /= 31
        let month = Int(rest % 12) + 1; rest /= 12
        let time = ZKClockTime(year: Int(rest) + 2000, month: month, day: day, hour: hour, minute: minute, second: second)
        return time.date == nil ? nil : time
    }
}

enum ZKProtocolError: Error, LocalizedError {
    case invalidFrame, invalidReply, rejected(UInt16), unsupportedDate
    var errorDescription: String? {
        switch self {
        case .invalidFrame: "Invalid ZKTeco TCP frame"
        case .invalidReply: "Unexpected ZKTeco response"
        case .rejected(let code): "ZKTeco returned command code \(code)"
        case .unsupportedDate: "Date is outside the ZKTeco supported range (2000–2099)"
        }
    }
}

enum ZKCommunicationKey {
    static func parse(_ text: String) throws -> UInt32 {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 0 }
        guard let value = UInt32(trimmed) else { throw ZKCommunicationKeyError.invalid }
        return value
    }
}

enum ZKCommunicationKeyError: Error { case invalid }

enum ZKProtocol {
    static let magic: (UInt16, UInt16) = (20_560, 32_130)
    static func u16(_ bytes: [UInt8], _ offset: Int) -> UInt16 { UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8 }
    static func u32(_ bytes: [UInt8], _ offset: Int) -> UInt32 { (0..<4).reduce(UInt32(0)) { $0 | UInt32(bytes[offset + $1]) << (8 * $1) } }
    static func put16(_ value: UInt16, into bytes: inout [UInt8], at offset: Int) { bytes[offset] = UInt8(value & 255); bytes[offset + 1] = UInt8(value >> 8) }
    static func put32(_ value: UInt32, into bytes: inout [UInt8], at offset: Int) { for i in 0..<4 { bytes[offset + i] = UInt8((value >> (8 * i)) & 255) } }

    // Matches include/zk_wire.h and pyzk's one's-complement checksum.
    static func checksum(_ bytes: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0; var i = 0
        while i + 1 < bytes.count { sum += UInt32(u16(bytes, i)); if sum > 65_535 { sum -= 65_535 }; i += 2 }
        if i < bytes.count { sum += UInt32(bytes[i]) }
        while sum > 65_535 { sum -= 65_535 }
        var result = ~Int32(sum)
        while result < 0 { result += 65_535 }
        return UInt16(result)
    }

    static func frame(command: UInt16, session: UInt16, replyID: UInt16, payload: [UInt8] = []) -> [UInt8] {
        var body = [UInt8](repeating: 0, count: 8 + payload.count)
        put16(command, into: &body, at: 0); put16(session, into: &body, at: 4); put16(replyID, into: &body, at: 6)
        if !payload.isEmpty { body.replaceSubrange(8..., with: payload) }
        put16(checksum(body), into: &body, at: 2)
        let nextID = replyID == 65_534 ? 0 : replyID + 1
        put16(nextID, into: &body, at: 6)
        var packet = [UInt8](repeating: 0, count: 8 + body.count)
        put16(magic.0, into: &packet, at: 0); put16(magic.1, into: &packet, at: 2)
        put32(UInt32(body.count), into: &packet, at: 4)
        packet.replaceSubrange(8..., with: body)
        return packet
    }

    static func replyBody(from packet: [UInt8], maximumLength: Int = 65_536) throws -> [UInt8] {
        guard packet.count >= 16, u16(packet, 0) == magic.0, u16(packet, 2) == magic.1 else { throw ZKProtocolError.invalidFrame }
        let length = Int(u32(packet, 4))
        guard (8...maximumLength).contains(length), packet.count == length + 8 else { throw ZKProtocolError.invalidFrame }
        return Array(packet[8...])
    }

    static func timeRequest(session: UInt16, replyID: UInt16) -> [UInt8] { frame(command: 201, session: session, replyID: replyID) }
    static func setTimeRequest(_ time: ZKClockTime, session: UInt16, replyID: UInt16) throws -> [UInt8] {
        guard let encoded = time.encoded else { throw ZKProtocolError.unsupportedDate }
        return frame(command: 202, session: session, replyID: replyID, payload: encoded)
    }
}
