//
//  OrbitAppIntents.swift
//  Orbit Tasks
//
//  Siri and Shortcuts: add a task, complete a task, hear what's on Today,
//  and open a list or a task. Private tasks are never listed or read aloud.
//

import AppIntents
import Foundation
import SwiftData

// MARK: - Task entity

nonisolated struct OrbitTaskEntity: AppEntity, Identifiable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Task"
    static let defaultQuery = OrbitTaskQuery()

    let id: UUID
    let title: String
    let detail: String

    var displayRepresentation: DisplayRepresentation {
        if detail.isEmpty {
            return DisplayRepresentation(title: "\(title)")
        }
        return DisplayRepresentation(title: "\(title)", subtitle: "\(detail)")
    }
}

nonisolated struct OrbitTaskQuery: EntityStringQuery {
    func entities(for identifiers: [UUID]) async throws -> [OrbitTaskEntity] {
        await MainActor.run { OrbitIntentStore.entities(ids: identifiers) }
    }

    func entities(matching string: String) async throws -> [OrbitTaskEntity] {
        await MainActor.run { OrbitIntentStore.openEntities(matching: string) }
    }

    func suggestedEntities() async throws -> [OrbitTaskEntity] {
        await MainActor.run { OrbitIntentStore.openEntities(matching: nil) }
    }
}

/// Store access for intents, always on the main actor and the shared container.
@MainActor
enum OrbitIntentStore {
    static var context: ModelContext { OrbitModelContainer.shared.mainContext }

    static func entity(for task: OrbitTask) -> OrbitTaskEntity {
        var parts: [String] = []
        if let project = task.project?.name, !project.isEmpty { parts.append(project) }
        if let date = task.scheduledAt ?? task.deadlineAt { parts.append(DateHelpers.relativeDayString(date)) }
        return OrbitTaskEntity(id: task.id, title: task.title, detail: parts.joined(separator: " · "))
    }

    static func tasks(ids: [UUID]) -> [OrbitTask] {
        let descriptor = FetchDescriptor<OrbitTask>(predicate: #Predicate { ids.contains($0.id) })
        return ((try? context.fetch(descriptor)) ?? []).filter { !$0.isTrashed && !$0.isPrivate }
    }

    static func entities(ids: [UUID]) -> [OrbitTaskEntity] {
        tasks(ids: ids).map(entity(for:))
    }

    /// Open, non-private tasks: Today's first, then the rest by recent change.
    static func openTasks() -> [OrbitTask] {
        let descriptor = FetchDescriptor<OrbitTask>(
            predicate: OrbitTask.openPredicate,
            sortBy: [SortDescriptor(\OrbitTask.updatedAt, order: .reverse)]
        )
        return ((try? context.fetch(descriptor)) ?? []).filter { !$0.isPrivate }
    }

    static func openEntities(matching text: String?) -> [OrbitTaskEntity] {
        var tasks = openTasks()
        if let text, !text.trimmingCharacters(in: .whitespaces).isEmpty {
            tasks = tasks.filter { $0.title.localizedStandardContains(text) }
        }
        let today = tasks.filter(isOnToday)
        let rest = tasks.filter { !isOnToday($0) }
        return (today + rest).prefix(50).map(entity(for:))
    }

    static func isOnToday(_ task: OrbitTask) -> Bool {
        guard let scheduled = task.scheduledAt else { return false }
        return scheduled < Calendar.current.startOfDay(for: Date()).addingTimeInterval(86_400)
    }
}

// MARK: - Lists

nonisolated enum OrbitIntentList: String, AppEnum {
    case inbox, today, evening, someday

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "List"
    static let caseDisplayRepresentations: [OrbitIntentList: DisplayRepresentation] = [
        .inbox: DisplayRepresentation(title: "Inbox", image: .init(systemName: "tray.full")),
        .today: DisplayRepresentation(title: "Today", image: .init(systemName: "sun.max")),
        .evening: DisplayRepresentation(title: "This Evening", image: .init(systemName: "moon.stars")),
        .someday: DisplayRepresentation(title: "Someday", image: .init(systemName: "archivebox"))
    ]
}

nonisolated enum OrbitIntentSection: String, AppEnum {
    case inbox, today, plan, review, browse, search

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Section"
    static let caseDisplayRepresentations: [OrbitIntentSection: DisplayRepresentation] = [
        .inbox: "Inbox",
        .today: "Today",
        .plan: "Plan",
        .review: "Review",
        .browse: "Browse",
        .search: "Search"
    ]
}

// MARK: - Add a task

nonisolated struct AddTaskIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Task"
    static let description = IntentDescription("Adds a task to Orbit Tasks. Dates in the title, like “tomorrow 9am”, are picked up.")

    @Parameter(title: "Title", requestValueDialog: "What's the task?")
    var taskTitle: String

    @Parameter(title: "List", default: .inbox)
    var list: OrbitIntentList

    @Parameter(title: "Notes")
    var notes: String?

    @Parameter(title: "Deadline")
    var deadline: Date?

    static var parameterSummary: some ParameterSummary {
        Summary("Add \(\.$taskTitle) to \(\.$list)") {
            \.$notes
            \.$deadline
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let raw = taskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            throw $taskTitle.needsValueError("What's the task?")
        }

        let parsed = NaturalLanguageDateParser.extractDate(from: raw)
        let title = parsed.date == nil ? raw : parsed.cleanTitle
        let startOfToday = Calendar.current.startOfDay(for: Date())

        let task = OrbitTask(title: title.isEmpty ? raw : title, notes: notes ?? "", deadlineAt: deadline)
        switch list {
        case .inbox:
            if let date = parsed.date {
                task.scheduledAt = date
                task.isEvening = parsed.isEveningHint
            }
        case .today:
            task.scheduledAt = parsed.date ?? startOfToday
        case .evening:
            task.scheduledAt = parsed.date ?? startOfToday
            task.isEvening = true
        case .someday:
            task.listOverride = .someday
        }

        let context = OrbitIntentStore.context
        context.insert(task)
        try context.save()

        if let when = task.deadlineAt ?? (parsed.hadTime ? task.scheduledAt : nil), when > Date() {
            await NotificationManager.shared.scheduleReminder(for: task.id, title: task.title, at: when)
        }

        let where_: String
        switch list {
        case .inbox: where_ = task.scheduledAt.map { "for \(DateHelpers.relativeDayString($0))" } ?? "to your Inbox"
        case .today: where_ = "to Today"
        case .evening: where_ = "to This Evening"
        case .someday: where_ = "to Someday"
        }
        return .result(dialog: "Added “\(task.title)” \(where_).")
    }
}

// MARK: - Complete a task

nonisolated struct CompleteTaskIntent: AppIntent {
    static let title: LocalizedStringResource = "Complete Task"
    static let description = IntentDescription("Marks a task as done. A repeating task schedules its next one.")

    @Parameter(title: "Task", requestValueDialog: "Which task?")
    var task: OrbitTaskEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Complete \(\.$task)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let found = OrbitIntentStore.tasks(ids: [task.id]).first else {
            return .result(dialog: "That task isn't in Orbit Tasks anymore.")
        }
        guard !found.isCompleted else {
            return .result(dialog: "“\(found.title)” is already done.")
        }
        TaskCompletionEngine.complete(found, in: OrbitIntentStore.context)
        return .result(dialog: "Done: “\(found.title)”.")
    }
}

// MARK: - What's on Today

nonisolated struct TodayTasksIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Today's Tasks"
    static let description = IntentDescription("Lists the open tasks scheduled for today, including overdue ones.")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[OrbitTaskEntity]> & ProvidesDialog {
        let tasks = OrbitIntentStore.openTasks().filter(OrbitIntentStore.isOnToday)
        let entities = tasks.map(OrbitIntentStore.entity(for:))

        let dialog: IntentDialog
        switch tasks.count {
        case 0:
            dialog = "Nothing on Today."
        case 1:
            dialog = "One task today: \(tasks[0].title)."
        default:
            let names = tasks.prefix(5).map(\.title).joined(separator: ", ")
            let more = tasks.count > 5 ? ", and \(tasks.count - 5) more" : ""
            dialog = "\(tasks.count) tasks today: \(names)\(more)."
        }
        return .result(value: entities, dialog: dialog)
    }
}

// MARK: - Open a list or a task

nonisolated struct OpenSectionIntent: AppIntent {
    static let title: LocalizedStringResource = "Open List"
    static let description = IntentDescription("Opens Orbit Tasks to Inbox, Today, Plan, Review, Browse or Search.")
    static let openAppWhenRun = true

    @Parameter(title: "List", default: .today)
    var section: OrbitIntentSection

    static var parameterSummary: some ParameterSummary {
        Summary("Open \(\.$section)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let target: OrbitRootSection
        switch section {
        case .inbox: target = .inbox
        case .today: target = .today
        case .plan: target = .plan
        case .review: target = .review
        case .browse: target = .browse
        case .search: target = .search
        }
        OrbitRouter.shared.open(target)
        return .result()
    }
}

nonisolated struct OpenTaskIntent: OpenIntent {
    static let title: LocalizedStringResource = "Open Task"

    @Parameter(title: "Task")
    var target: OrbitTaskEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        OrbitRouter.shared.openTask(id: target.id)
        return .result()
    }
}

// MARK: - Siri phrases

nonisolated struct OrbitShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AddTaskIntent(),
            phrases: [
                "Add a task in \(.applicationName)",
                "Add a task to \(\.$list) in \(.applicationName)",
                "New \(.applicationName) task"
            ],
            shortTitle: "Add Task",
            systemImageName: "plus.circle"
        )
        AppShortcut(
            intent: TodayTasksIntent(),
            phrases: [
                "What's on Today in \(.applicationName)",
                "What are my tasks in \(.applicationName)"
            ],
            shortTitle: "Today's Tasks",
            systemImageName: "sun.max"
        )
        AppShortcut(
            intent: CompleteTaskIntent(),
            phrases: [
                "Complete a task in \(.applicationName)",
                "Mark a task done in \(.applicationName)"
            ],
            shortTitle: "Complete Task",
            systemImageName: "checkmark.circle"
        )
        AppShortcut(
            intent: OpenSectionIntent(),
            phrases: [
                "Open \(\.$section) in \(.applicationName)",
                "Show \(\.$section) in \(.applicationName)"
            ],
            shortTitle: "Open List",
            systemImageName: "list.bullet"
        )
    }
}
