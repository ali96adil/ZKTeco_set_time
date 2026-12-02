import AppIntents
import Foundation

private enum IntentProfileError: Error, LocalizedError {
    case missingProfile

    var errorDescription: String? {
        "Open ZK Clock and save a device profile before using this shortcut."
    }
}

private enum IntentProfileStore {
    static func activeProfile() throws -> ZKDeviceProfile {
        guard let data = UserDefaults.standard.data(forKey: "profiles"),
              let profiles = try? JSONDecoder().decode([ZKDeviceProfile].self, from: data),
              !profiles.isEmpty else { throw IntentProfileError.missingProfile }
        let activeID = UUID(uuidString: UserDefaults.standard.string(forKey: "activeProfile") ?? "")
        guard let profile = profiles.first(where: { $0.id == activeID }) ?? profiles.first,
              !profile.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw IntentProfileError.missingProfile
        }
        return profile
    }
}

struct ReadZKDeviceClockIntent: AppIntent {
    static var title: LocalizedStringResource = "Read ZKTeco clock"
    static var description = IntentDescription("Read the current time from the saved ZKTeco device over the local network.")

    func perform() async throws -> some ReturnsValue<String> & ProvidesDialog {
        let profile = try IntentProfileStore.activeProfile()
        let key = try KeychainStore.password(for: profile.id)
        let clock = try await ZKClient().readClock(profile: profile, password: key)
        return .result(value: clock.compact, dialog: IntentDialog(stringLiteral: clock.compact))
    }
}

struct PrepareZKClockSyncIntent: AppIntent {
    static var title: LocalizedStringResource = "Prepare iPhone clock sync"
    static var description = IntentDescription("Open ZK Clock to review and authorize syncing the device clock from this iPhone.")
    static var openAppWhenRun: Bool { true }

    func perform() async throws -> some ProvidesDialog {
        UserDefaults.standard.set(true, forKey: "pendingAppleShortcutSync")
        NotificationCenter.default.post(name: .zkClockShortcutSyncRequested, object: nil)
        return .result(dialog: IntentDialog(stringLiteral: "Review the device time, authenticate, and confirm in ZK Clock. No clock change was sent by this shortcut."))
    }
}

extension Notification.Name {
    static let zkClockShortcutSyncRequested = Notification.Name("ZKClockShortcutSyncRequested")
}

struct ZKClockAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ReadZKDeviceClockIntent(),
            phrases: ["Read the ZKTeco clock with \(.applicationName)"],
            shortTitle: "Read Clock",
            systemImageName: "clock.badge.checkmark"
        )
        AppShortcut(
            intent: PrepareZKClockSyncIntent(),
            phrases: ["Prepare a clock sync with \(.applicationName)"],
            shortTitle: "Prepare Sync",
            systemImageName: "clock.arrow.2.circlepath"
        )
    }
}
