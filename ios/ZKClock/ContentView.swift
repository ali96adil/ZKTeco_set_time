import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var showAudit = false
    @State private var showArchive = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    phoneClock
                    deviceClock
                    if !model.message.isEmpty {
                        Label(model.message, systemImage: model.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .font(.footnote).foregroundStyle(model.isError ? .red : .green)
                            .frame(maxWidth: .infinity, alignment: .leading).padding().cardStyle()
                    }
                    driftPanel
                    shortcutPanel
                    archivePanel
                    Button { showAudit = true } label: { Label("Maintenance history", systemImage: "list.bullet.rectangle") }.frame(maxWidth: .infinity, alignment: .leading)
                }.padding()
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("ZK Clock")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { model.showShortcutEditor = true; model.editingShortcut = nil } label: { Image(systemName: "plus") }.accessibilityLabel("Add shortcut")
                    Button { model.showSettings = true } label: { Image(systemName: "gearshape") }.accessibilityLabel("Settings")
                }
            }
            .sheet(isPresented: $model.showSettings) { SettingsView() }
            .sheet(isPresented: $model.showShortcutEditor) { ShortcutEditorView(shortcut: model.editingShortcut) }
            .sheet(isPresented: $showAudit) { AuditView() }
            .sheet(isPresented: $showArchive) { ArchiveBrowserView() }
            .confirmationDialog("Confirm clock maintenance", isPresented: $model.showConfirm, titleVisibility: .visible) {
                Button("Set device clock", role: .destructive) { Task { await model.applyProposedTime() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(confirmationText)
            }
            .onReceive(NotificationCenter.default.publisher(for: .zkClockShortcutSyncRequested)) { _ in
                model.consumePendingAppleSyncShortcut()
            }
            .onAppear { model.consumePendingAppleSyncShortcut() }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                Task {
                    try? await Task.sleep(for: .milliseconds(500))
                    model.consumePendingAppleSyncShortcut()
                }
            }
        }
    }

    private var confirmationText: String {
        let before = model.deviceTime?.compact ?? "—", after = model.proposedTime?.compact ?? "—"
        let seconds = Int((model.proposedTime?.date(in: model.deviceTimeZone) ?? Date()).timeIntervalSince(model.deviceTime?.date(in: model.deviceTimeZone) ?? Date()))
        let direction = seconds < 0 ? model.localized("backward") : model.localized("forward")
        return String(format: model.localized("Device: %@\nTarget: %@\nChange: %d seconds (%@). Before sending, the app rereads the clock and cancels if it changed."), locale: model.locale, before, after, seconds, direction)
    }

    private var phoneClock: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("iPhone time", systemImage: "iphone.gen3").font(.headline)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(context.date.formatted(Date.FormatStyle(date: .complete, time: .standard, locale: model.locale))).font(.system(.title3, design: .rounded, weight: .semibold)).monospacedDigit()
            }
            Text(TimeZone(identifier: model.activeProfile?.timeZoneID ?? "Asia/Baghdad")?.identifier ?? "Asia/Baghdad").font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading).padding().cardStyle()
    }

    private var deviceClock: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack { Label("Device clock", systemImage: "clock.badge.checkmark").font(.headline); Spacer(); connectionTag }
            Text(model.deviceTime?.compact ?? "—").font(.system(size: 27, weight: .medium, design: .rounded)).monospacedDigit().minimumScaleFactor(0.7).lineLimit(1)
            if let readAt = model.readAt { Text(String(format: model.localized("Last read %@"), locale: model.locale, readAt.formatted(Date.FormatStyle(date: .omitted, time: .standard, locale: model.locale)))).font(.caption).foregroundStyle(.secondary) }
            Button { Task { await model.readClock() } } label: {
                HStack { if model.isReadingClock { ProgressView().tint(.white) }; Text("Read device clock").fontWeight(.semibold); Spacer(); Image(systemName: "arrow.clockwise") }
                    .padding().foregroundStyle(.white).background(Color.accentColor, in: RoundedRectangle(cornerRadius: 13))
            }.disabled(model.isBusy || model.activeProfile?.host.isEmpty != false)
            Button { Task { await model.preparePhoneSync() } } label: {
                Label("Sync clock to iPhone time", systemImage: "clock.arrow.circlepath")
                    .fontWeight(.semibold).frame(maxWidth: .infinity).padding()
                    .foregroundStyle(.white).background(.green, in: RoundedRectangle(cornerRadius: 13))
            }.disabled(model.isBusy || model.activeProfile?.host.isEmpty != false)
        }.frame(maxWidth: .infinity, alignment: .leading).padding().cardStyle()
    }

    private var connectionTag: some View {
        Text(model.activeProfile?.host.isEmpty == false ? "TCP · 4370" : model.localized("Setup needed"))
            .font(.caption.weight(.medium)).padding(.horizontal, 9).padding(.vertical, 5).background(.secondary.opacity(0.13), in: Capsule())
    }

    private var driftPanel: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Estimated difference").font(.headline)
            if let device = model.deviceTime, let date = device.date(in: model.deviceTimeZone) {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let predictedDevice = date.addingTimeInterval(context.date.timeIntervalSince(model.readAt ?? context.date))
                    let seconds = Int(context.date.timeIntervalSince(predictedDevice))
                    Text(String(format: model.localized("%+d seconds"), locale: model.locale, seconds)).font(.title2.monospacedDigit().weight(.semibold))
                }
                Text("Approximate: the terminal reports whole seconds and network delay adds uncertainty.").font(.caption).foregroundStyle(.secondary)
            } else { Text("Read the device to calculate the difference.").foregroundStyle(.secondary) }
        }.frame(maxWidth: .infinity, alignment: .leading).padding().cardStyle()
    }

    private var archivePanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Attendance archive", systemImage: "archivebox.fill").font(.headline)
            Button {
                Task { do { try await model.authorizeArchiveAccess(); showArchive = true } catch { model.message = error.localizedDescription; model.isError = true } }
            } label: {
                Label("Open attendance archive", systemImage: "list.bullet.rectangle")
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    .background(.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            }.disabled(model.isBusy)
            Button { Task { await model.syncAttendance() } } label: {
                HStack(spacing: 10) {
                    if model.isSyncingAttendance { ProgressView() }
                    Label("Read-only sync from device", systemImage: "arrow.down.to.line.compact")
                    Spacer()
                }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    .foregroundStyle(.white).background(Color.accentColor, in: RoundedRectangle(cornerRadius: 12))
            }.disabled(model.isBusy || model.activeProfile?.host.isEmpty != false)
            if !model.archiveMessage.isEmpty {
                HStack(spacing: 8) {
                    if model.isImportingArchive || model.isSyncingAttendance { ProgressView() }
                    Text(model.archiveMessage).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if model.archiveRecordCount > 0 {
                Text(String(format: model.localized("Local archive: %d records · %d employees"), locale: model.locale, model.archiveRecordCount, model.archiveEmployeeCount))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding().cardStyle()
    }

    private var shortcutPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack { Text("Clock shortcuts").font(.headline); Spacer(); Text("Reorder").font(.caption).foregroundStyle(.secondary) }
            ForEach(Array(model.shortcuts.enumerated()), id: \.element.id) { index, item in
                HStack(spacing: 10) {
                    Button { model.prepare(item) } label: {
                        HStack { Image(systemName: icon(for: item.kind)).frame(width: 24); VStack(alignment: .leading) { Text(shortcutName(item)).fontWeight(.medium); Text(kindDescription(item)).font(.caption).foregroundStyle(.secondary) }; Spacer(); Image(systemName: "arrow.right.circle.fill").foregroundStyle(.tint) }
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(model.isBusy || model.deviceTime == nil)
                    Button { model.editingShortcut = item; model.showShortcutEditor = true } label: { Image(systemName: "pencil").padding(8) }.accessibilityLabel("Edit shortcut")
                    Menu {
                        Button("Move up", systemImage: "arrow.up") { model.moveShortcut(from: IndexSet(integer: index), to: max(0, index - 1)) }.disabled(index == 0)
                        Button("Move down", systemImage: "arrow.down") { model.moveShortcut(from: IndexSet(integer: index), to: min(model.shortcuts.count, index + 2)) }.disabled(index == model.shortcuts.count - 1)
                        Button("Delete shortcut", systemImage: "trash", role: .destructive) { model.shortcuts.remove(at: index) }
                    } label: { Image(systemName: "ellipsis").padding(8) }.accessibilityLabel("Shortcut actions")
                }.padding(.vertical, 4)
                if item.id != model.shortcuts.last?.id { Divider() }
            }
            if model.shortcuts.isEmpty { Text("Add an approved maintenance shortcut.").font(.caption).foregroundStyle(.secondary) }
        }.frame(maxWidth: .infinity, alignment: .leading).padding().cardStyle()
    }

    private func icon(for kind: ClockShortcut.Kind) -> String {
        switch kind { case .syncPhone: "iphone.gen3"; case .setFixed: "calendar"; case .shiftForward: "forward.end"; case .shiftBackward: "backward.end" }
    }
    private func shortcutName(_ item: ClockShortcut) -> String {
        item.name == "Sync from iPhone" ? model.localized("Sync from iPhone") : item.name
    }
    private func kindDescription(_ item: ClockShortcut) -> String {
        let target: Date?
        switch item.kind {
        case .syncPhone: target = Date()
        case .setFixed: target = Date(timeIntervalSince1970: Double(item.value))
        case .shiftForward, .shiftBackward:
            if let current = model.deviceTime?.date(in: model.deviceTimeZone) {
                var calendar = Calendar(identifier: .gregorian); calendar.timeZone = model.deviceTimeZone
                let delta = item.kind == .shiftForward ? abs(item.value) : -abs(item.value)
                target = calendar.date(byAdding: .second, value: delta, to: current)
            } else { target = nil }
        }
        guard let target else { return model.localized("Target time unavailable") }
        return target.formatted(Date.FormatStyle(date: .complete, time: .standard, locale: model.locale, timeZone: model.deviceTimeZone))
    }
}

private struct ShortcutEditorView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var kind: ClockShortcut.Kind = .syncPhone
    @State private var value = 60
    @State private var fixedDate = Date()
    let shortcut: ClockShortcut?
    var body: some View {
        NavigationStack {
            Form {
                TextField("Shortcut name", text: $name)
                Picker("Action", selection: $kind) {
                    Text("Sync from iPhone").tag(ClockShortcut.Kind.syncPhone)
                    Text("Set saved date and time").tag(ClockShortcut.Kind.setFixed)
                    Text("Move clock forward").tag(ClockShortcut.Kind.shiftForward)
                    Text("Move clock backward").tag(ClockShortcut.Kind.shiftBackward)
                }
                if kind == .setFixed { DatePicker("Target date and time", selection: $fixedDate, displayedComponents: [.date, .hourAndMinute]).environment(\.timeZone, model.deviceTimeZone) }
                if kind == .shiftForward || kind == .shiftBackward { Stepper(String(format: model.localized("%d seconds"), locale: model.locale, value), value: $value, in: 1...86_400) }
                Text("Every shortcut opens a confirmation with the exact old time, target, and signed difference.").font(.footnote).foregroundStyle(.secondary)
            }
            .navigationTitle(shortcut == nil ? "New shortcut" : "Edit shortcut")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }; ToolbarItem(placement: .confirmationAction) { Button("Save") { let storedValue = kind == .setFixed ? Int(fixedDate.timeIntervalSince1970) : value; model.saveShortcut(ClockShortcut(id: shortcut?.id ?? UUID(), name: name.trimmingCharacters(in: .whitespacesAndNewlines), kind: kind, value: storedValue)); dismiss() }.disabled(!canSave) } }
            .onAppear { if let shortcut { name = shortcut.name; kind = shortcut.kind; value = max(1, abs(shortcut.value)); if shortcut.kind == .setFixed { fixedDate = Date(timeIntervalSince1970: Double(shortcut.value)) } } else { name = model.localized("Sync from iPhone") } }
        }
    }
    private var canSave: Bool {
        let storedValue = kind == .setFixed ? Int(fixedDate.timeIntervalSince1970) : value
        let candidate = ClockShortcut(id: shortcut?.id ?? UUID(), name: name.trimmingCharacters(in: .whitespacesAndNewlines), kind: kind, value: storedValue)
        return ClockShortcut.isValid(candidate, timeZone: model.deviceTimeZone) && (shortcut != nil || model.shortcuts.count < ClockShortcut.maximumCount)
    }
}

private struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var host = ""
    @State private var port = "4370"
    @State private var zone = "Asia/Baghdad"
    @State private var networkName = ""
    @State private var secondaryNetworkName = ""
    @State private var m5Host = ""
    @State private var m5PreviousIP = ""
    @State private var m5Username = ""
    @State private var m5Password = ""
    @State private var m5Status = ""
    @State private var isReadingM5 = false
    @State private var communicationKey = ""
    @State private var selectedID: UUID?
    @State private var status = ""
    @State private var showArchiveImporter = false
    @State private var restoreBackupSelected = false
    @State private var showBackupExporter = false
    @State private var backupPassphrase = ""
    @State private var backupDocument = ArchiveBackupDocument(data: Data())
    var body: some View {
        NavigationStack {
            Form {
                Section("Device and network") {
                    Picker("Saved profile", selection: $selectedID) {
                        Text("New profile").tag(UUID?.none)
                        ForEach(model.profiles) { Text($0.name).tag(Optional($0.id)) }
                    }.onChange(of: selectedID) { _, id in loadProfile(id) }
                    TextField("Profile name", text: $name)
                    TextField("Device IP or host", text: $host).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.numbersAndPunctuation)
                    TextField("Port", text: $port).keyboardType(.numberPad)
                    TextField("Wi-Fi name (reference)", text: $networkName).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Secondary Wi-Fi (reference)", text: $secondaryNetworkName).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Optional M5 hostname", text: $m5Host).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Previous M5 IP (history only)", text: $m5PreviousIP).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.numbersAndPunctuation)
                    TextField(model.localized("M5 account username"), text: $m5Username).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField(model.localized("M5 account password"), text: $m5Password).textContentType(.password)
                    Button(model.localized("Save M5 account in Keychain")) { saveM5Credentials() }.disabled(selectedID == nil)
                    Button(model.localized("Read clock through M5 (read-only)")) { Task { await readM5Clock() } }.disabled(m5Host.isEmpty || selectedID == nil || model.isBusy || isReadingM5)
                    if !m5Status.isEmpty { Text(m5Status).font(.caption).textSelection(.enabled) }
                    Text(model.localized("M5 clock reading uses zkclock.local, a trusted HTTPS certificate and the saved M5 account. This action is read-only.")).font(.footnote).foregroundStyle(.secondary)
                    LabeledContent { SecureField(model.localized("Leave blank to use key 0"), text: $communicationKey).keyboardType(.numberPad).textContentType(.password).labelsHidden() } label: { Text(model.localized("Communication key")) }
                    Text(model.localized("Stored securely in this iPhone's Keychain. Blank means key 0." )).font(.footnote).foregroundStyle(.secondary)
                    Picker("Device time zone", selection: $zone) { Text("Asia/Baghdad").tag("Asia/Baghdad"); Text("Use iPhone time zone").tag(TimeZone.current.identifier) }
                    Button("Save profile") { saveProfile() }.disabled(host.isEmpty || UInt16(port) == nil)
                    if selectedID != nil { Button("Delete profile", role: .destructive) { if let selectedID { model.deleteProfile(selectedID) }; selectedID = nil; host = "" } }
                    Button("Check connection") { Task { await diagnose() } }.disabled(host.isEmpty)
                    if !status.isEmpty { Text(status).font(.caption) }
                }
                Section("Appearance and language") {
                    Picker("Language", selection: $model.language) { Text("English").tag(AppLanguage.english); Text("العربية").tag(AppLanguage.arabic) }
                    Picker("Appearance", selection: $model.appearance) { Text("System").tag(AppAppearance.system); Text("Light").tag(AppAppearance.light); Text("Dark").tag(AppAppearance.dark) }
                }
                Section("Attendance archive") {
                    Text("Imports a copy from the existing ZK Clock SQLite archive. The selected source is opened read-only; attendance events cannot be edited here.").font(.footnote).foregroundStyle(.secondary)
                    Button("Import SQLite archive") { restoreBackupSelected = false; showArchiveImporter = true }
                    SecureField("Backup passphrase (12+ characters)", text: $backupPassphrase).textContentType(.password).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Create encrypted backup") { Task { await makeBackup() } }.disabled(model.isBusy || backupPassphrase.count < ArchiveBackupCodec.minimumPassphraseLength)
                    Button("Restore encrypted backup") { restoreBackupSelected = true; showArchiveImporter = true }.disabled(model.isBusy || backupPassphrase.count < ArchiveBackupCodec.minimumPassphraseLength)
                    if model.archiveRecordCount > 0 || model.archiveEmployeeCount > 0 {
                        Text(String(format: model.localized("Local archive: %d records · %d employees"), locale: model.locale, model.archiveRecordCount, model.archiveEmployeeCount)).font(.caption)
                    }
                    if !model.archiveMessage.isEmpty { Text(model.archiveMessage).font(.caption).textSelection(.enabled) }
                }
                Section { Text("Local network access is needed for a direct device connection. iOS will ask the first time. Wi-Fi names are reminders only; iOS does not allow silent Wi-Fi switching. A previous M5 IP is historical and is never used as the current address.").font(.footnote).foregroundStyle(.secondary) }
            }
            .navigationTitle("Settings")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .fileImporter(isPresented: $showArchiveImporter, allowedContentTypes: [.database, .data], allowsMultipleSelection: false) { result in
                if case .success(let urls) = result, let url = urls.first {
                    let passphrase = backupPassphrase
                    Task { if restoreBackupSelected { await model.restoreArchiveBackup(from: url, passphrase: passphrase); backupPassphrase = "" } else { await model.importArchive(from: url) } }
                }
            }
            .fileExporter(isPresented: $showBackupExporter, document: backupDocument, contentType: ArchiveBackupDocument.contentType, defaultFilename: "ZKClock-backup.zkbackup") { result in
                switch result { case .success: model.archiveMessage = model.localized("Encrypted backup saved."); case .failure(let error): model.archiveMessage = error.localizedDescription }
            }
            .onAppear { loadProfile(model.activeProfileID); Task { await model.refreshArchiveSummary() } }
        }
    }
    private func loadProfile(_ id: UUID?) {
        selectedID = id
        guard let profile = model.profiles.first(where: { $0.id == id }) else { name = ""; host = ""; port = "4370"; networkName = ""; secondaryNetworkName = ""; m5Host = ""; m5PreviousIP = ""; m5Username = ""; m5Password = ""; m5Status = ""; zone = "Asia/Baghdad"; communicationKey = ""; return }
        name = profile.name; host = profile.host; port = String(profile.port); networkName = profile.networkName
        secondaryNetworkName = profile.secondaryNetworkName ?? ""; m5Host = profile.m5Host ?? ""; m5PreviousIP = profile.m5PreviousIP ?? ""
        let m5Credentials = try? KeychainStore.m5Credentials(for: profile.id)
        m5Username = m5Credentials?.username ?? ""; m5Password = m5Credentials?.password ?? ""; m5Status = ""
        zone = profile.timeZoneID
        do { communicationKey = String(try KeychainStore.password(for: profile.id)); status = "" }
        catch { communicationKey = ""; status = model.connectionDescription(error) }
    }
    private func saveProfile() {
        let id = selectedID ?? UUID()
        do {
            try model.saveProfile(ZKDeviceProfile(id: id, name: name.isEmpty ? host : name, host: host.trimmingCharacters(in: .whitespacesAndNewlines), port: UInt16(port) ?? 4370, timeZoneID: zone, networkName: networkName, secondaryNetworkName: secondaryNetworkName.isEmpty ? nil : secondaryNetworkName, m5Host: m5Host.isEmpty ? nil : m5Host, m5PreviousIP: m5PreviousIP.isEmpty ? nil : m5PreviousIP), password: communicationKey)
            do { try model.saveM5Credentials(username: m5Username, password: m5Password, for: id) }
            catch { m5Status = error.localizedDescription }
            selectedID = id; status = model.localized("Profile saved on this iPhone.")
        } catch { status = model.connectionDescription(error) }
    }
    private func saveM5Credentials() {
        guard let selectedID else { m5Status = model.localized("Save the device profile before saving M5 credentials."); return }
        do {
            try model.saveM5Credentials(username: m5Username, password: m5Password, for: selectedID)
            m5Status = model.localized("M5 account saved in this iPhone's Keychain.")
        } catch { m5Status = error.localizedDescription }
    }
    private func readM5Clock() async {
        guard let selectedID else { m5Status = model.localized("Save the device profile before reading through M5."); return }
        guard !isReadingM5 else { return }
        isReadingM5 = true
        defer { isReadingM5 = false }
        do {
            let receipt = try await model.readM5Clock(host: m5Host, profileID: selectedID)
            let duration = receipt.durationMilliseconds ?? 0
            m5Status = String(format: model.localized("M5 read-only result: %@ · %d ms"), locale: model.locale, receipt.clock.compact, duration)
        } catch {
            if let error = error as? M5ClockClientError, let description = error.errorDescription {
                m5Status = model.localized(description)
            } else { m5Status = error.localizedDescription }
        }
    }
    private func diagnose() async {
        guard let p = UInt16(port) else { status = model.localized("Invalid port."); return }
        let profile = ZKDeviceProfile(name: name, host: host, port: p, timeZoneID: zone, networkName: networkName, secondaryNetworkName: secondaryNetworkName.isEmpty ? nil : secondaryNetworkName, m5Host: m5Host.isEmpty ? nil : m5Host, m5PreviousIP: m5PreviousIP.isEmpty ? nil : m5PreviousIP)
        let start = Date()
        do {
            // Existing profiles are diagnosed with the value actually stored in Keychain.
            let key = try selectedID.map { try KeychainStore.password(for: $0) } ?? ZKCommunicationKey.parse(communicationKey)
            _ = try await ZKClient().readClock(profile: profile, password: key)
            status = String(format: model.localized("TCP, authentication, and clock read succeeded in %.2f sec."), locale: model.locale, Date().timeIntervalSince(start))
        }
        catch { status = model.connectionDescription(error) }
    }
    private func makeBackup() async {
        let passphrase = backupPassphrase
        do {
            let data = try await model.createArchiveBackup(passphrase: passphrase)
            backupDocument = ArchiveBackupDocument(data: data)
            backupPassphrase = ""
            showBackupExporter = true
        } catch { model.archiveMessage = error.localizedDescription }
    }
}

private struct AuditView: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        NavigationStack {
            List(model.audit) { item in
                VStack(alignment: .leading, spacing: 5) {
                    HStack { Text(auditStatus(item.result)).fontWeight(.semibold); Spacer(); Text(item.happenedAt.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary) }
                    Text(item.deviceName).font(.subheadline)
                    Text("\(item.before) → \(item.target)").font(.caption.monospaced())
                    Text(String(format: model.localized("Offset: %+d seconds"), locale: model.locale, item.offsetSeconds)).font(.caption)
                }.padding(.vertical, 4)
            }.overlay { if model.audit.isEmpty { ContentUnavailableView("No maintenance yet", systemImage: "checkmark.seal", description: Text("Clock changes will appear here.")) } }
                .navigationTitle("Maintenance history")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { } } }
        }
    }
    private func auditStatus(_ result: String) -> String {
        switch result { case "VERIFIED": model.localized("Verified"); case "CANCELLED": model.localized("Cancelled"); case "REJECTED": model.localized("Rejected"); default: model.localized("Unverified") }
    }
}

private extension View { func cardStyle() -> some View { background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous)) } }
