//
//  TaskImporter.swift
//  Orbit Tasks
//
//  Brings tasks in from Apple Reminders and from a Todoist project exported
//  as CSV. Both create a project per source list and never change the source.
//

import EventKit
import Foundation
import SwiftData

struct ImportResult: Equatable {
    var tasks = 0
    var projects = 0
    var skipped = 0

    var summary: String {
        var parts: [String] = []
        parts.append(tasks == 1 ? "Imported 1 task" : "Imported \(tasks) tasks")
        if projects > 0 { parts.append(projects == 1 ? "into 1 new project" : "into \(projects) new projects") }
        var text = parts.joined(separator: " ") + "."
        if skipped > 0 {
            text += skipped == 1 ? " Skipped 1 already imported." : " Skipped \(skipped) already imported."
        }
        return text
    }
}

enum ImportError: LocalizedError {
    case remindersAccessDenied
    case unreadableFile
    case notTodoistCSV

    var errorDescription: String? {
        switch self {
        case .remindersAccessDenied:
            return "Orbit Tasks doesn't have access to Reminders. Allow it in Settings › Privacy & Security › Reminders, then try again."
        case .unreadableFile:
            return "That file couldn't be read. Export the project from Todoist again as CSV and choose that file."
        case .notTodoistCSV:
            return "That file isn't a Todoist CSV export. It needs TYPE and CONTENT columns."
        }
    }
}

// MARK: - Reminders

/// A reminder copied out of EventKit so it can cross threads.
private struct ReminderSnapshot: Sendable {
    let id: String
    let title: String
    let notes: String
    let listName: String
    let due: Date?
    let priority: Int
}

@MainActor
enum RemindersImporter {
    private static let importedIDsKey = "orbit.import.reminderIDs"

    /// Imports every incomplete reminder. Each Reminders list becomes a
    /// project of the same name; reminders already imported are skipped.
    static func importIncomplete(into modelContext: ModelContext) async throws -> ImportResult {
        let store = EKEventStore()
        let granted = (try? await store.requestFullAccessToReminders()) ?? false
        guard granted else { throw ImportError.remindersAccessDenied }

        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
        let reminders: [ReminderSnapshot] = await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { found in
                let calendar = Calendar.current
                let snapshots = (found ?? []).map { reminder in
                    ReminderSnapshot(
                        id: reminder.calendarItemIdentifier,
                        title: reminder.title ?? "",
                        notes: reminder.notes ?? "",
                        listName: reminder.calendar?.title ?? "Reminders",
                        due: reminder.dueDateComponents.flatMap { calendar.date(from: $0) },
                        priority: reminder.priority
                    )
                }
                continuation.resume(returning: snapshots)
            }
        }

        var imported = Set(UserDefaults.standard.stringArray(forKey: importedIDsKey) ?? [])
        var result = ImportResult()
        var projects = ProjectLookup(modelContext: modelContext)

        for reminder in reminders {
            guard !imported.contains(reminder.id) else {
                result.skipped += 1
                continue
            }
            let title = reminder.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }

            let task = OrbitTask(
                title: title,
                notes: reminder.notes,
                project: projects.project(named: reminder.listName, result: &result),
                scheduledAt: reminder.due,
                priority: priority(fromReminder: reminder.priority)
            )
            modelContext.insert(task)
            imported.insert(reminder.id)
            result.tasks += 1
        }

        try? modelContext.save()
        UserDefaults.standard.set(Array(imported), forKey: importedIDsKey)
        return result
    }

    /// EventKit priorities: 1–4 high, 5 medium, 6–9 low, 0 none.
    static func priority(fromReminder value: Int) -> OrbitPriority {
        switch value {
        case 1...4: return .high
        case 5: return .medium
        case 6...9: return .low
        default: return .none
        }
    }
}

// MARK: - Todoist CSV

@MainActor
enum TodoistImporter {

    /// Imports one Todoist project exported as CSV. The project takes the
    /// file's name. Sections become headings, sub-tasks become checklist
    /// steps, notes are added to their task, and @labels become tags.
    static func importCSV(at url: URL, into modelContext: ModelContext) throws -> ImportResult {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }

        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw ImportError.unreadableFile
        }

        let rows = CSVParser.parse(text)
        guard let header = rows.first?.map({ $0.trimmingCharacters(in: .whitespaces).uppercased() }),
              let typeColumn = header.firstIndex(of: "TYPE"),
              let contentColumn = header.firstIndex(of: "CONTENT") else {
            throw ImportError.notTodoistCSV
        }
        let descriptionColumn = header.firstIndex(of: "DESCRIPTION")
        let priorityColumn = header.firstIndex(of: "PRIORITY")
        let indentColumn = header.firstIndex(of: "INDENT")
        let dateColumn = header.firstIndex(of: "DATE")

        func value(_ row: [String], _ column: Int?) -> String {
            guard let column, column < row.count else { return "" }
            return row[column].trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var result = ImportResult()
        var projects = ProjectLookup(modelContext: modelContext)
        let projectName = url.deletingPathExtension().lastPathComponent
        let project = projects.project(named: projectName, result: &result)
        var tags = TagLookup(modelContext: modelContext)

        var heading: String?
        var lastTask: OrbitTask?

        for row in rows.dropFirst() {
            let type = value(row, typeColumn).lowercased()
            let content = value(row, contentColumn)
            guard !content.isEmpty else { continue }

            switch type {
            case "section":
                heading = content
                lastTask = nil

            case "note":
                if let task = lastTask {
                    task.notes = task.notes.isEmpty ? content : task.notes + "\n\n" + content
                }

            case "task":
                let indent = Int(value(row, indentColumn)) ?? 1
                let (title, labels) = splitLabels(content)

                if indent > 1, let parent = lastTask {
                    let step = OrbitChecklistItem(
                        title: title,
                        sortOrder: parent.checklistItems.count,
                        task: parent
                    )
                    parent.checklistItems.append(step)
                    continue
                }

                let dateText = value(row, dateColumn)
                let parsedDate = dateText.isEmpty ? nil : NaturalLanguageDateParser.extractDate(from: dateText).date
                let task = OrbitTask(
                    title: title,
                    notes: value(row, descriptionColumn),
                    project: project,
                    projectHeading: heading,
                    scheduledAt: parsedDate,
                    priority: priority(fromTodoist: value(row, priorityColumn))
                )
                if let frequency = repeatFrequency(fromTodoistDate: dateText) {
                    task.repeatFrequency = frequency
                    if task.scheduledAt == nil { task.scheduledAt = Calendar.current.startOfDay(for: Date()) }
                }
                for label in labels {
                    task.tags.append(tags.tag(named: label))
                }
                modelContext.insert(task)
                lastTask = task
                result.tasks += 1

            default:
                continue
            }
        }

        try? modelContext.save()
        return result
    }

    /// Todoist: 1 is p1 (highest) and 4 is p4 (no priority).
    static func priority(fromTodoist value: String) -> OrbitPriority {
        switch Int(value) {
        case 1: return .high
        case 2: return .medium
        case 3: return .low
        default: return .none
        }
    }

    /// Reads simple recurring dates such as "every day" or "every week".
    static func repeatFrequency(fromTodoistDate text: String) -> OrbitRepeatFrequency? {
        let lower = text.lowercased()
        guard lower.hasPrefix("every") else { return nil }
        // Check named weekdays before "day": "every monday" contains "day".
        let weekdays = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]
        if weekdays.contains(where: { lower.contains($0) }) || lower.contains("week") && !lower.contains("weekday") {
            return .weekly
        }
        if lower.contains("month") { return .monthly }
        if lower.contains("year") { return .yearly }
        if lower.contains("day") { return .daily }
        return nil
    }

    /// Splits "Buy milk @errands @home" into ("Buy milk", ["errands", "home"]).
    static func splitLabels(_ content: String) -> (String, [String]) {
        var words: [Substring] = []
        var labels: [String] = []
        for word in content.split(separator: " ", omittingEmptySubsequences: true) {
            if word.hasPrefix("@"), word.count > 1 {
                labels.append(String(word.dropFirst()))
            } else {
                words.append(word)
            }
        }
        let title = words.joined(separator: " ")
        return (title.isEmpty ? content : title, labels)
    }
}

// MARK: - Helpers

/// Finds a project by name (case-insensitive) or creates it.
@MainActor
private struct ProjectLookup {
    let modelContext: ModelContext
    private var cache: [String: OrbitProject] = [:]

    init(modelContext: ModelContext) {
        self.modelContext = modelContext
        let existing = (try? modelContext.fetch(FetchDescriptor<OrbitProject>())) ?? []
        for project in existing {
            cache[project.name.lowercased()] = project
        }
    }

    mutating func project(named rawName: String, result: inout ImportResult) -> OrbitProject {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = name.lowercased()
        if let found = cache[key] { return found }
        let project = OrbitProject(name: name.isEmpty ? "Imported" : name)
        modelContext.insert(project)
        cache[key] = project
        result.projects += 1
        return project
    }
}

/// Finds a tag by name (case-insensitive) or creates it.
@MainActor
private struct TagLookup {
    let modelContext: ModelContext
    private var cache: [String: OrbitTag] = [:]

    init(modelContext: ModelContext) {
        self.modelContext = modelContext
        let existing = (try? modelContext.fetch(FetchDescriptor<OrbitTag>())) ?? []
        for tag in existing {
            cache[tag.name.lowercased()] = tag
        }
    }

    mutating func tag(named name: String) -> OrbitTag {
        let key = name.lowercased()
        if let found = cache[key] { return found }
        let tag = OrbitTag(name: name)
        modelContext.insert(tag)
        cache[key] = tag
        return tag
    }
}

/// A small RFC 4180 CSV reader: quoted fields, doubled quotes, and line
/// breaks inside quotes.
nonisolated enum CSVParser {
    static func parse(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        var iterator = text.makeIterator()
        var pending: Character? = nil

        func nextChar() -> Character? {
            if let p = pending { pending = nil; return p }
            return iterator.next()
        }

        while let char = nextChar() {
            if inQuotes {
                if char == "\"" {
                    if let following = nextChar() {
                        if following == "\"" {
                            field.append("\"")
                        } else {
                            inQuotes = false
                            pending = following
                        }
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.append(char)
                }
                continue
            }

            switch char {
            case "\"":
                inQuotes = true
            case ",":
                row.append(field)
                field = ""
            case "\n", "\r\n", "\r":
                row.append(field)
                field = ""
                if !(row.count == 1 && row[0].isEmpty) { rows.append(row) }
                row = []
            default:
                field.append(char)
            }
        }

        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            rows.append(row)
        }

        // Drop a UTF-8 byte-order mark from the first cell.
        if var first = rows.first, let cell = first.first, cell.hasPrefix("\u{FEFF}") {
            first[0] = String(cell.dropFirst())
            rows[0] = first
        }
        return rows
    }
}
