//
//  CalendarAndImportSettings.swift
//  Orbit Tasks
//
//  Settings sections for showing calendar events and for importing tasks
//  from Reminders or Todoist.
//

import SwiftUI
import SwiftData
import UniformTypeIdentifiers

struct CalendarSettingsSection: View {
    @AppStorage(OrbitCalendar.enabledKey) private var showCalendarEvents = false
    @ObservedObject private var calendar = OrbitCalendar.shared
    @State private var message: String?

    var body: some View {
        Section {
            Toggle("Show calendar events", isOn: Binding(
                get: { showCalendarEvents && calendar.hasAccess },
                set: { newValue in
                    if newValue {
                        Task {
                            let granted = await calendar.requestAccess()
                            showCalendarEvents = granted
                            message = granted ? nil
                                : "Orbit Tasks doesn't have access to your calendars. Allow it in Settings › Privacy & Security › Calendars."
                        }
                    } else {
                        showCalendarEvents = false
                        message = nil
                    }
                }
            ))

            if let message {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Calendar")
        } footer: {
            Text("Shows your events in Today and Upcoming, next to your tasks. Orbit Tasks only reads your calendars and never changes them.")
        }
    }
}

struct ImportSettingsSection: View {
    @Environment(\.modelContext) private var modelContext
    @State private var isImporting = false
    @State private var showTodoistPicker = false
    @State private var message: String?

    var body: some View {
        Section {
            Button {
                Task { await importReminders() }
            } label: {
                Label("Import from Reminders", systemImage: "list.bullet.rectangle")
            }
            .disabled(isImporting)

            Button {
                showTodoistPicker = true
            } label: {
                Label("Import from Todoist (CSV)", systemImage: "square.and.arrow.down")
            }
            .disabled(isImporting)

            if isImporting {
                HStack {
                    ProgressView()
                    Text("Importing…").foregroundStyle(.secondary)
                }
            }

            if let message {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Import")
        } footer: {
            Text("Reminders: each list becomes a project, and reminders you've already imported are skipped. Todoist: export a project as CSV (project menu › Import & export › Export as CSV), then choose the file here.")
        }
        .fileImporter(
            isPresented: $showTodoistPicker,
            allowedContentTypes: [.commaSeparatedText, .plainText],
            allowsMultipleSelection: true
        ) { result in
            importTodoist(result)
        }
    }

    private func importReminders() async {
        isImporting = true
        defer { isImporting = false }
        do {
            let result = try await RemindersImporter.importIncomplete(into: modelContext)
            message = result.summary
            TaskHaptics.success()
        } catch {
            message = error.localizedDescription
        }
    }

    private func importTodoist(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, !urls.isEmpty else { return }
        isImporting = true
        defer { isImporting = false }

        var total = ImportResult()
        var failures: [String] = []
        for url in urls {
            do {
                let one = try TodoistImporter.importCSV(at: url, into: modelContext)
                total.tasks += one.tasks
                total.projects += one.projects
            } catch {
                failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        var text = total.tasks > 0 || failures.isEmpty ? total.summary : ""
        if !failures.isEmpty {
            text += (text.isEmpty ? "" : " ") + failures.joined(separator: " ")
        }
        message = text
        if total.tasks > 0 { TaskHaptics.success() }
    }
}
