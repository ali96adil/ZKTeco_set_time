import Foundation
import LocalAuthentication
import Security

enum AppLanguage: String, Codable, CaseIterable { case english = "en", arabic = "ar" }
enum AppAppearance: String, Codable, CaseIterable { case system, light, dark
    var colorScheme: ColorScheme? { switch self { case .system: nil; case .light: .light; case .dark: .dark } }
}
import SwiftUI

struct ClockAuditEvent: Identifiable, Codable {
    var id = UUID()
    var happenedAt: Date
    var deviceName: String
    var before: String
    var target: String
    var offsetSeconds: Int
    var result: String
}

@MainActor final class AppModel: ObservableObject {
    @Published var profiles: [ZKDeviceProfile] = [] { didSet { save(profiles, key: "profiles") } }
    @Published var activeProfileID: UUID? { didSet { UserDefaults.standard.set(activeProfileID?.uuidString, forKey: "activeProfile") } }
    @Published var shortcuts: [ClockShortcut] = [] { didSet { save(shortcuts, key: "shortcuts") } }
    @Published var audit: [ClockAuditEvent] = [] { didSet { save(Array(audit.prefix(100)), key: "audit") } }
    @Published var deviceTime: ZKClockTime?
    @Published var readAt: Date?
    @Published var isBusy = false
    @Published var isReadingClock = false
    @Published var isSyncingAttendance = false
    @Published var isImportingArchive = false
    @Published var message = ""
    @Published var isError = false
    @Published var showSettings = false
    @Published var showShortcutEditor = false
    @Published var editingShortcut: ClockShortcut?
    @Published var showConfirm = false
    @Published var proposedTime: ZKClockTime?
    @Published var proposedFromPhone = false
    @Published var proposedShortcut: ClockShortcut?
    @Published var language: AppLanguage = .english { didSet { UserDefaults.standard.set(language.rawValue, forKey: "language") } }
    @Published var appearance: AppAppearance = .system { didSet { UserDefaults.standard.set(appearance.rawValue, forKey: "appearance") } }
    @Published var archiveMessage = ""
    @Published var archiveRecordCount = 0
    @Published var archiveEmployeeCount = 0

    var locale: Locale { Locale(identifier: language.rawValue) }
    func localized(_ key: String) -> String {
        guard let path = Bundle.main.path(forResource: language.rawValue, ofType: "lproj"),
              let localizedBundle = Bundle(path: path) else { return key }
        return localizedBundle.localizedString(forKey: key, value: key, table: "Localizable")
    }
    var activeProfile: ZKDeviceProfile? { profiles.first { $0.id == activeProfileID } ?? profiles.first }
    var deviceTimeZone: TimeZone { TimeZone(identifier: activeProfile?.timeZoneID ?? "Asia/Baghdad") ?? .current }
    private let client = ZKClient()

    init() {
        var storedProfiles = load([ZKDeviceProfile].self, key: "profiles") ?? [ZKDeviceProfile(name: "ZKTeco", host: "")]
        var selectedProfileID = UUID(uuidString: UserDefaults.standard.string(forKey: "activeProfile") ?? "") ?? storedProfiles.first?.id
        #if DEBUG
        let encodedLocalProfile = ProcessInfo.processInfo.environment["ZKCLOCK_LOCAL_PROFILE_B64"]
        if let encoded = encodedLocalProfile,
           let data = Data(base64Encoded: encoded),
           let bootstrap = try? JSONDecoder().decode(ZKLocalProfileBootstrap.self, from: data) {
            let profile = bootstrap.profile
            if let index = storedProfiles.firstIndex(where: { $0.host == profile.host && $0.port == profile.port }) {
                var updated = profile
                updated.id = storedProfiles[index].id
                storedProfiles[index] = updated
                selectedProfileID = updated.id
            } else {
                storedProfiles.append(profile)
                selectedProfileID = profile.id
            }
            save(storedProfiles, key: "profiles")
            try? KeychainStore.setPassword(String(bootstrap.communicationKey), for: selectedProfileID ?? profile.id)
        }
        #endif
        profiles = storedProfiles
        activeProfileID = selectedProfileID
        shortcuts = Array((load([ClockShortcut].self, key: "shortcuts") ?? [ClockShortcut(name: "Sync from iPhone", kind: .syncPhone)])
            .filter { ClockShortcut.isValid($0, timeZone: deviceTimeZone) }.prefix(ClockShortcut.maximumCount))
        audit = load([ClockAuditEvent].self, key: "audit") ?? []
        language = AppLanguage(rawValue: UserDefaults.standard.string(forKey: "language") ?? "en") ?? .english
        appearance = AppAppearance(rawValue: UserDefaults.standard.string(forKey: "appearance") ?? "system") ?? .system
    }

    func readClock() async {
        guard let profile = activeProfile, !profile.host.isEmpty else { message = localized("Configure a device address first."); isError = true; return }
        message = ""; isError = false; archiveMessage = ""
        isBusy = true; isReadingClock = true; defer { isBusy = false; isReadingClock = false }
        do {
            deviceTime = try await client.readClock(profile: profile, password: try KeychainStore.password(for: profile.id))
            // The terminal timestamp arrives with the reply. Start preview
            // drift accounting after the round trip, not before it.
            readAt = Date(); message = localized("Clock read successfully."); isError = false
        } catch { message = connectionDescription(error); isError = true }
    }

    func connectionDescription(_ error: Error) -> String {
        if let error = error as? ZKClientError {
            switch error {
            case .connectionTimedOut: return localized("Connection timed out. Confirm the iPhone is on the expected Wi-Fi and the ZKTeco device is reachable.")
            case .connectionFailed: return localized("Could not connect to the ZKTeco device. Check its address, port, Wi-Fi route, and Local Network permission.")
            case .deviceChangedSincePreview: return localized(error.localizedDescription)
            case .connectionRejected(let code): return String(format: localized("TCP connected, but ZKTeco rejected the session (code %d)."), locale: locale, code)
            case .authenticationRejected(let code): return String(format: localized("TCP connected, but ZKTeco authentication failed (code %d). Check the communication key."), locale: locale, code)
            case .clockReadRejected(let code): return String(format: localized("TCP and authentication succeeded, but ZKTeco rejected the clock read (code %d)."), locale: locale, code)
            }
        }
        if error is ZKCommunicationKeyError { return localized("Communication key must be a whole number from 0 to 4294967295.") }
        return error.localizedDescription
    }

    func prepare(_ shortcut: ClockShortcut) {
        guard let deviceTime else { message = localized("Read the device clock before preparing a correction."); isError = true; return }
        let now = ZKClockTime(date: Date(), timeZone: deviceTimeZone)
        proposedFromPhone = shortcut.kind == .syncPhone
        proposedShortcut = shortcut
        switch shortcut.kind {
        case .syncPhone: proposedTime = now
        case .setFixed:
            proposedTime = ZKClockTime(date: Date(timeIntervalSince1970: Double(shortcut.value)), timeZone: deviceTimeZone)
        case .shiftForward, .shiftBackward:
            let amount = shortcut.kind == .shiftForward ? abs(shortcut.value) : -abs(shortcut.value)
            let base = deviceTime.date(in: deviceTimeZone) ?? Date()
            var calendar = Calendar(identifier: .gregorian); calendar.timeZone = deviceTimeZone
            proposedTime = ZKClockTime(date: calendar.date(byAdding: .second, value: amount, to: base) ?? base, timeZone: calendar.timeZone)
        }
        showConfirm = true
    }

    func preparePhoneSync() async {
        let previousRead = readAt
        await readClock()
        guard !isError, readAt != previousRead else { return }
        prepare(ClockShortcut(name: localized("Sync from iPhone"), kind: .syncPhone))
    }

    func consumePendingAppleSyncShortcut() {
        guard AppleClockSyncRequestStore.consumePending() else { return }
        Task { await preparePhoneSyncFromAppleShortcut() }
    }

    private func preparePhoneSyncFromAppleShortcut() async {
        await preparePhoneSync()
    }

    func applyProposedTime() async {
        guard let profile = activeProfile, let preview = deviceTime, let previewReadAt = readAt,
              let proposal = proposedTime else { return }
        let timeZone = TimeZone(identifier: profile.timeZoneID) ?? .current
        isBusy = true; showConfirm = false; defer { isBusy = false }
        var auditBefore = preview
        var auditTarget = proposal
        var offset = 0
        var result = "UNVERIFIED"
        do {
            let communicationKey = try KeychainStore.password(for: profile.id)
            try await authorizeClockMaintenance()
            let refreshedClock = try await client.readClock(profile: profile, password: communicationKey)
            let checkedAt = Date()
            guard ZKClient.matchesClockPreview(refreshedClock, preview: preview, previewReadAt: previewReadAt,
                                               checkedAt: checkedAt, timeZone: timeZone) else {
                deviceTime = refreshedClock; readAt = checkedAt
                throw ZKClientError.deviceChangedSincePreview
            }
            auditBefore = refreshedClock
            deviceTime = refreshedClock; readAt = checkedAt
            var target = proposal
            if let shortcut = proposedShortcut, shortcut.kind == .shiftForward || shortcut.kind == .shiftBackward {
                let amount = shortcut.kind == .shiftForward ? abs(shortcut.value) : -abs(shortcut.value)
                let base = refreshedClock.date(in: timeZone) ?? Date()
                var calendar = Calendar(identifier: .gregorian); calendar.timeZone = timeZone
                target = ZKClockTime(date: calendar.date(byAdding: .second, value: amount, to: base) ?? base, timeZone: timeZone)
            }
            auditTarget = target
            let receipt = try await client.setClockOnce(profile: profile, time: target, password: communicationKey,
                                                        syncPhoneTime: proposedFromPhone)
            auditTarget = receipt.target
            offset = Int((receipt.target.date(in: timeZone) ?? Date()).timeIntervalSince(refreshedClock.date(in: timeZone) ?? Date()))
            try await Task.sleep(for: .milliseconds(900))
            let firstCheckStarted = Date()
            let check1 = try await client.readClock(profile: profile, password: try KeychainStore.password(for: profile.id))
            try await Task.sleep(for: .milliseconds(1100))
            let secondCheckStarted = Date()
            let check2 = try await client.readClock(profile: profile, password: try KeychainStore.password(for: profile.id))
            func error(for check: ZKClockTime, readBeganAt: Date) -> Double {
                let expected = receipt.target.date(in: timeZone)?.addingTimeInterval(readBeganAt.timeIntervalSince(receipt.issuedAt)) ?? Date()
                return expected.timeIntervalSince(check.date(in: timeZone) ?? Date())
            }
            let firstError = error(for: check1, readBeganAt: firstCheckStarted)
            let secondError = error(for: check2, readBeganAt: secondCheckStarted)
            if abs(firstError) <= 3, abs(secondError) <= 3 { result = "VERIFIED"; deviceTime = check2; readAt = Date(); message = localized("Clock correction verified."); isError = false }
            else { message = localized("Clock write was sent, but verification failed. Inspect the device before another attempt."); isError = true }
        } catch {
            if let zkError = error as? ZKClientError, case .deviceChangedSincePreview = zkError {
                message = localized("The terminal clock changed since the preview. No correction was sent. Read the clock and prepare again.")
                result = "CANCELLED"
            } else if let rejected = error as? ZKClockCommandRejectedError {
                message = String(format: localized("The terminal rejected the clock correction (code %d)."), locale: locale, rejected.code)
                result = "REJECTED"
            } else if let uncertain = error as? ZKClockCommandUncertainError {
                // A transport error after starting CMD_SET_TIME is ambiguous. Never retry automatically.
                auditTarget = uncertain.target
                offset = Int((uncertain.target.date(in: timeZone) ?? Date()).timeIntervalSince(auditBefore.date(in: timeZone) ?? Date()))
                message = error.localizedDescription + " — " + localized("check the terminal before retrying")
                result = "UNVERIFIED"
            } else {
                message = error.localizedDescription
                result = "CANCELLED"
            }
            isError = true
        }
        audit.insert(ClockAuditEvent(happenedAt: Date(), deviceName: profile.name, before: auditBefore.compact, target: auditTarget.compact, offsetSeconds: offset, result: result), at: 0)
    }

    func saveShortcut(_ shortcut: ClockShortcut) {
        guard ClockShortcut.isValid(shortcut, timeZone: deviceTimeZone) else { return }
        if let i = shortcuts.firstIndex(where: { $0.id == shortcut.id }) { shortcuts[i] = shortcut }
        else if shortcuts.count < ClockShortcut.maximumCount { shortcuts.append(shortcut) }
    }

    private func authorizeClockMaintenance() async throws {
        try await authorizeDevice(reason: localized("Authorize this ZKTeco clock correction."))
    }
    func authorizeArchiveAccess() async throws {
        try await authorizeDevice(reason: localized("Authorize access to the private attendance archive."))
    }
    private func authorizeDevice(reason: String) async throws {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            throw error ?? NSError(domain: "ZKClock.Authorization", code: 1, userInfo: [NSLocalizedDescriptionKey: localized("Device authentication is unavailable.")])
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { success, authError in
                if success { continuation.resume() }
                else { continuation.resume(throwing: authError ?? NSError(domain: "ZKClock.Authorization", code: 2)) }
            }
        }
    }
    func deleteShortcut(at offsets: IndexSet) { shortcuts.remove(atOffsets: offsets) }
    func moveShortcut(from source: IndexSet, to destination: Int) { shortcuts.move(fromOffsets: source, toOffset: destination) }
    func importArchive(from url: URL) async {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        isBusy = true; isImportingArchive = true; archiveMessage = localized("Importing archive…"); defer { isBusy = false; isImportingArchive = false }
        do {
            try await authorizeArchiveAccess()
            let result = try await Task.detached(priority: .userInitiated) {
                let store = try ArchiveStore()
                let imported = try store.importArchive(from: url)
                return (imported, try store.counts())
            }.value
            archiveRecordCount = result.1.records; archiveEmployeeCount = result.1.employees
            if result.0.alreadyImported { archiveMessage = localized("This exact archive snapshot was already imported.") }
            else { archiveMessage = String(format: localized("Imported %d records; %d new. Archive now has %d records for %d employees."), locale: locale, result.0.recordsRead, result.0.recordsInserted, archiveRecordCount, archiveEmployeeCount) }
        } catch { archiveMessage = error.localizedDescription }
    }
    func refreshArchiveSummary() async {
        do {
            let counts = try await Task.detached(priority: .utility) { try ArchiveStore().counts() }.value
            archiveRecordCount = counts.records; archiveEmployeeCount = counts.employees
        } catch { archiveMessage = error.localizedDescription }
    }
    func syncAttendance() async {
        guard let profile = activeProfile, !profile.host.isEmpty else { archiveMessage = localized("Configure a device address first."); return }
        isBusy = true; isSyncingAttendance = true; archiveMessage = localized("Reading attendance from device…"); defer { isBusy = false; isSyncingAttendance = false }
        do {
            try await authorizeArchiveAccess()
            let password = try KeychainStore.password(for: profile.id)
            let snapshot = try await client.readAttendance(profile: profile, password: password)
            let result = try await Task.detached(priority: .userInitiated) {
                let store = try ArchiveStore()
                let imported = try store.importAttendance(snapshot.records, deviceHost: profile.host, timeZone: TimeZone(identifier: profile.timeZoneID) ?? .current)
                return (imported, try store.counts())
            }.value
            archiveRecordCount = result.1.records; archiveEmployeeCount = result.1.employees
            archiveMessage = String(format: localized("Read %d device events; %d new. Archive now has %d events for %d employees."), locale: locale, snapshot.deviceRecordCount, result.0.recordsInserted, archiveRecordCount, archiveEmployeeCount)
        } catch { archiveMessage = error.localizedDescription }
    }
    func createArchiveBackup(passphrase: String) async throws -> Data {
        isBusy = true; defer { isBusy = false }
        try await authorizeArchiveAccess()
        return try await Task.detached(priority: .userInitiated) { try ArchiveStore().encryptedBackup(passphrase: passphrase) }.value
    }
    func restoreArchiveBackup(from url: URL, passphrase: String) async {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        isBusy = true; defer { isBusy = false }
        do {
            try await authorizeArchiveAccess()
            let result = try await Task.detached(priority: .userInitiated) {
                let data = try Data(contentsOf: url, options: .mappedIfSafe)
                let store = try ArchiveStore()
                let restored = try store.restoreEncryptedBackup(data, passphrase: passphrase)
                return (restored, try store.counts())
            }.value
            archiveRecordCount = result.1.records; archiveEmployeeCount = result.1.employees
            archiveMessage = result.0.alreadyImported ? localized("This exact backup was already restored.") : String(format: localized("Restored %d records; %d were new."), locale: locale, result.0.recordsRead, result.0.recordsInserted)
        } catch { archiveMessage = error.localizedDescription }
    }
    func saveProfile(_ profile: ZKDeviceProfile, password: String) throws {
        try KeychainStore.setPassword(password, for: profile.id)
        if let i = profiles.firstIndex(where: { $0.id == profile.id }) { profiles[i] = profile } else { profiles.append(profile) }
        activeProfileID = profile.id
    }
    func saveM5Credentials(username: String, password: String, for id: UUID) throws {
        try KeychainStore.setM5Credentials(M5AccountCredentials(username: username, password: password), for: id)
    }
    func readM5Clock(host: String, profileID: UUID) async throws -> M5ClockReadReceipt {
        let credentials = try KeychainStore.m5Credentials(for: profileID)
        return try await M5ClockClient().readClock(host: host, credentials: credentials)
    }
    func deleteProfile(_ id: UUID) { profiles.removeAll { $0.id == id }; try? KeychainStore.deletePassword(for: id); try? KeychainStore.deleteM5Credentials(for: id); activeProfileID = profiles.first?.id }

    private func save<T: Encodable>(_ value: T, key: String) { if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: key) } }
    private func load<T: Decodable>(_ type: T.Type, key: String) -> T? { guard let data = UserDefaults.standard.data(forKey: key) else { return nil }; return try? JSONDecoder().decode(type, from: data) }
}

enum KeychainStore {
    private static let m5Service = "com.aliadil.zkclock.m5"

    static func password(for id: UUID) throws -> UInt32 {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.aliadil.zkclock.device", kSecAttrAccount as String: id.uuidString, kSecReturnData as String: true]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return 0 }
        guard status == errSecSuccess, let data = result as? Data, let value = String(data: data, encoding: .utf8) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        return try ZKCommunicationKey.parse(value)
    }
    static func setPassword(_ password: String, for id: UUID) throws {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.aliadil.zkclock.device", kSecAttrAccount as String: id.uuidString]
        let trimmed = password.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            let status = SecItemDelete(base as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
            return
        }
        let key = try ZKCommunicationKey.parse(trimmed)
        let data = Data(String(key).utf8)
        let status = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = base; item[kSecValueData as String] = data; item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            let addStatus = SecItemAdd(item as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(addStatus)) }
        } else if status != errSecSuccess { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
    static func deletePassword(for id: UUID) throws { let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.aliadil.zkclock.device", kSecAttrAccount as String: id.uuidString]; SecItemDelete(query as CFDictionary) }

    static func m5Credentials(for id: UUID) throws -> M5AccountCredentials {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: m5Service, kSecAttrAccount as String: id.uuidString, kSecReturnData as String: true]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data,
              let value = try? JSONDecoder().decode(M5AccountCredentials.self, from: data) else {
            throw M5ClockClientError.credentialsRequired
        }
        return value
    }

    static func setM5Credentials(_ credentials: M5AccountCredentials, for id: UUID) throws {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: m5Service, kSecAttrAccount as String: id.uuidString]
        SecItemDelete(base as CFDictionary)
        guard !credentials.username.isEmpty, !credentials.password.isEmpty else { return }
        var item = base
        item[kSecValueData as String] = try JSONEncoder().encode(credentials)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }

    static func deleteM5Credentials(for id: UUID) throws {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: m5Service, kSecAttrAccount as String: id.uuidString]
        SecItemDelete(query as CFDictionary)
    }
}
