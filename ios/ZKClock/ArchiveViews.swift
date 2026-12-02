import SwiftUI
import UniformTypeIdentifiers

struct ArchiveBackupDocument: FileDocument {
    static let contentType = UTType(filenameExtension: "zkbackup") ?? .data
    static var readableContentTypes: [UTType] { [contentType] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct ArchiveBrowserView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var employees: [ArchiveEmployee] = []
    @State private var search = ""
    @State private var error = ""
    @State private var isLoading = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Search employee ID or name", text: $search)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit { Task { await load() } }
                    if isLoading { ProgressView() }
                    ForEach(employees) { employee in
                        NavigationLink {
                            ArchiveEmployeeView(employee: employee)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(employee.displayName.isEmpty ? model.localized("Employee") : employee.displayName).fontWeight(.medium)
                                Text("\(employee.userID) · \(employee.totalPunches) \(model.localized("punches"))").font(.caption).foregroundStyle(.secondary)
                                if let last = employee.lastPunch { Text(String(format: model.localized("Last event %@"), locale: model.locale, last)).font(.caption2).foregroundStyle(.secondary) }
                            }.padding(.vertical, 3)
                        }
                    }
                    if employees.isEmpty && !isLoading { ContentUnavailableView("No archived employees", systemImage: "person.crop.rectangle.stack", description: Text("Import an existing SQLite archive in Settings first.")) }
                } header: { Text("Employee directory") }
                if !error.isEmpty { Section { Text(error).foregroundStyle(.red) } }
                Section { Text("Offline, read-only attendance events. Empty days are review signals and do not establish absence. Administrative notes are stored separately from punches.").font(.footnote).foregroundStyle(.secondary) }
            }
            .navigationTitle("Attendance archive")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) { Button { Task { await load() } } label: { Image(systemName: "arrow.clockwise") }.accessibilityLabel("Refresh archive") }
            }
            .task { await load() }
        }
    }

    private func load() async {
        isLoading = true; defer { isLoading = false }
        let query = search
        do { employees = try await Task.detached(priority: .userInitiated) { try ArchiveStore().employees(search: query) }.value; error = "" }
        catch { self.error = error.localizedDescription }
    }
}

private struct ArchiveEmployeeView: View {
    @EnvironmentObject private var model: AppModel
    let employee: ArchiveEmployee
    @State private var month = ""
    @State private var report: ArchiveMonthReport?
    @State private var error = ""

    var body: some View {
        List {
            Section {
                HStack {
                    Button { shiftMonth(-1) } label: { Image(systemName: "chevron.left") }.accessibilityLabel("Previous month")
                    Spacer()
                    TextField("Month YYYY-MM", text: $month).multilineTextAlignment(.center).keyboardType(.numbersAndPunctuation).frame(maxWidth: 140).onSubmit { Task { await load() } }
                    Spacer()
                    Button { shiftMonth(1) } label: { Image(systemName: "chevron.right") }.accessibilityLabel("Next month")
                }
                if let report {
                    Text("\(employee.displayName.isEmpty ? model.localized("Employee") : employee.displayName) · \(employee.userID)").font(.headline)
                    Text(String(format: model.localized("%d recorded events in %@"), locale: model.locale, report.days.reduce(0) { $0 + $1.count }, report.month)).font(.caption).foregroundStyle(.secondary)
                }
            }
            if let report {
                Section("Daily observations") {
                    ForEach(report.days) { day in
                        NavigationLink {
                            ArchiveDayView(employee: employee, day: day)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack { Text(day.date).font(.subheadline.monospacedDigit()); Spacer(); Text(kindTitle(day.kind)).font(.caption.weight(.medium)).foregroundStyle(day.kind == .noEvents ? .orange : .secondary) }
                                HStack(spacing: 8) {
                                    if let first = day.first { Text("\(first) → \(day.last ?? first)").font(.caption.monospacedDigit()) }
                                    Text(String(format: model.localized("%d events"), locale: model.locale, day.count)).font(.caption).foregroundStyle(.secondary)
                                    if day.nearRepeats > 0 { Text(String(format: model.localized("%d near repeats"), locale: model.locale, day.nearRepeats)).font(.caption2).foregroundStyle(.secondary) }
                                }
                            }.padding(.vertical, 2)
                        }
                    }
                }
            }
            if !error.isEmpty { Section { Text(error).foregroundStyle(.red) } }
            Section { Text("No events is not proof of absence. Morning/evening labels describe times observed only; they do not infer IN or OUT.").font(.footnote).foregroundStyle(.secondary) }
        }
        .navigationTitle("Monthly review")
        .navigationBarTitleDisplayMode(.inline)
        .task { if month.isEmpty { month = Self.monthString(Date(), timeZone: model.deviceTimeZone) }; await load() }
        .onChange(of: month) { _, _ in Task { await load() } }
    }

    private func load() async {
        let userID = employee.userID, selectedMonth = month, timeZone = model.deviceTimeZone
        do { report = try await Task.detached(priority: .userInitiated) { try ArchiveStore().monthReport(userID: userID, month: selectedMonth, timeZone: timeZone) }.value; error = "" }
        catch { report = nil; self.error = error.localizedDescription }
    }
    private func shiftMonth(_ delta: Int) {
        guard let date = Self.monthDate(month, timeZone: model.deviceTimeZone) else { return }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = model.deviceTimeZone
        if let shifted = calendar.date(byAdding: .month, value: delta, to: date) { month = Self.monthString(shifted, timeZone: model.deviceTimeZone) }
    }
    private func kindTitle(_ kind: ArchiveDayKind) -> String {
        switch kind {
        case .weekendWithEvents: model.localized("Weekend · events")
        case .weekend: model.localized("Weekend")
        case .future: model.localized("Future")
        case .noEvents: model.localized("No events · review only")
        case .morningAndEvening: model.localized("Morning and evening events")
        case .morningOnly: model.localized("Morning events")
        case .eveningOnly: model.localized("Evening events")
        case .uncategorized: model.localized("Other event times")
        }
    }
    private static func monthString(_ date: Date, timeZone: TimeZone) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = timeZone; f.dateFormat = "yyyy-MM"; return f.string(from: date)
    }
    private static func monthDate(_ value: String, timeZone: TimeZone) -> Date? {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = timeZone; f.dateFormat = "yyyy-MM"; return f.date(from: value)
    }
}

private struct ArchiveDayView: View {
    @EnvironmentObject private var model: AppModel
    let employee: ArchiveEmployee
    let day: ArchiveDayReport
    @State private var notes: [ArchiveAnnotation] = []
    @State private var draft = ""
    @State private var error = ""

    var body: some View {
        List {
            Section("Device observations") {
                LabeledContent("Date", value: day.date)
                LabeledContent("Events", value: String(day.count))
                if let first = day.first { LabeledContent("First / last", value: "\(first) / \(day.last ?? first)") }
                LabeledContent("Review label", value: model.localized(kindTitle(day.kind)))
                if day.nearRepeats > 0 { LabeledContent("Near repeats", value: String(day.nearRepeats)) }
            }
            Section("Administrative annotations") {
                Text("Notes are stored separately and never change the terminal attendance events.").font(.footnote).foregroundStyle(.secondary)
                ForEach(notes) { note in
                    VStack(alignment: .leading, spacing: 4) { Text(note.note); Text(note.createdAt).font(.caption2).foregroundStyle(.secondary) }
                }.onDelete(perform: delete)
                TextField("Add a note", text: $draft, axis: .vertical).lineLimit(2...5)
                Button("Save administrative note", action: save).disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.count > 1_000)
            }
            if !error.isEmpty { Section { Text(error).foregroundStyle(.red) } }
        }
        .navigationTitle(day.date)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        do { notes = try await Task.detached(priority: .utility) { try ArchiveStore().annotations(userID: employee.userID, day: day.date) }.value }
        catch { self.error = error.localizedDescription }
    }
    private func save() {
        let note = draft
        Task { do { try await Task.detached(priority: .userInitiated) { try ArchiveStore().addAnnotation(userID: employee.userID, day: day.date, note: note) }.value; draft = ""; await load() } catch { self.error = error.localizedDescription } }
    }
    private func delete(at offsets: IndexSet) {
        let ids = offsets.map { notes[$0].id }
        Task {
            do {
                for id in ids {
                    try await Task.detached(priority: .userInitiated) { try ArchiveStore().deleteAnnotation(id: id) }.value
                }
                await load()
            } catch { self.error = error.localizedDescription }
        }
    }
    private func kindTitle(_ kind: ArchiveDayKind) -> String {
        switch kind {
        case .weekendWithEvents: "Weekend · events"
        case .weekend: "Weekend"
        case .future: "Future"
        case .noEvents: "No events · review only"
        case .morningAndEvening: "Morning and evening events"
        case .morningOnly: "Morning events"
        case .eveningOnly: "Evening events"
        case .uncategorized: "Other event times"
        }
    }
}
