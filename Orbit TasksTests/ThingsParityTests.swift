import Foundation
import SwiftData
import Testing
@testable import Orbit_Tasks

struct CSVParserTests {
    @Test func readsQuotedFieldsCommasAndLineBreaks() {
        let text = "TYPE,CONTENT,DESCRIPTION\r\ntask,\"Buy milk, eggs\",\"Line one\nLine two\"\ntask,\"Say \"\"hi\"\"\",\n"
        let rows = CSVParser.parse(text)
        #expect(rows.count == 3)
        #expect(rows[1] == ["task", "Buy milk, eggs", "Line one\nLine two"])
        #expect(rows[2] == ["task", "Say \"hi\"", ""])
    }

    @Test func dropsByteOrderMark() {
        let rows = CSVParser.parse("\u{FEFF}TYPE,CONTENT\ntask,A\n")
        #expect(rows.first == ["TYPE", "CONTENT"])
    }
}

@MainActor
struct ImportMappingTests {
    @Test func todoistPriorityOneIsHighest() {
        #expect(TodoistImporter.priority(fromTodoist: "1") == .high)
        #expect(TodoistImporter.priority(fromTodoist: "2") == .medium)
        #expect(TodoistImporter.priority(fromTodoist: "3") == .low)
        #expect(TodoistImporter.priority(fromTodoist: "4") == .none)
        #expect(TodoistImporter.priority(fromTodoist: "") == .none)
    }

    @Test func todoistLabelsBecomeTags() {
        let (title, labels) = TodoistImporter.splitLabels("Buy milk @errands @home")
        #expect(title == "Buy milk")
        #expect(labels == ["errands", "home"])
    }

    @Test func todoistRecurringDates() {
        #expect(TodoistImporter.repeatFrequency(fromTodoistDate: "every day") == .daily)
        #expect(TodoistImporter.repeatFrequency(fromTodoistDate: "every monday") == .weekly)
        #expect(TodoistImporter.repeatFrequency(fromTodoistDate: "every month") == .monthly)
        #expect(TodoistImporter.repeatFrequency(fromTodoistDate: "Dec 5") == nil)
    }

    @Test func remindersPriorities() {
        #expect(RemindersImporter.priority(fromReminder: 1) == .high)
        #expect(RemindersImporter.priority(fromReminder: 5) == .medium)
        #expect(RemindersImporter.priority(fromReminder: 9) == .low)
        #expect(RemindersImporter.priority(fromReminder: 0) == .none)
    }
}

@MainActor
struct RepeatAndTrashTests {
    private func makeContext() throws -> ModelContext {
        let schema = Schema([
            OrbitArea.self, OrbitProject.self, OrbitTag.self,
            OrbitTask.self, OrbitAttachment.self, OrbitChecklistItem.self
        ])
        let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        return ModelContext(container)
    }

    private func openTasks(_ context: ModelContext) throws -> [OrbitTask] {
        try context.fetch(FetchDescriptor<OrbitTask>(predicate: #Predicate { $0.isCompleted == false }))
    }

    @Test func repeatFromCompletionCountsFromToday() throws {
        let context = try makeContext()
        let calendar = Calendar.current
        let tenDaysAgo = calendar.date(byAdding: .day, value: -10, to: Date())!
        let task = OrbitTask(title: "Water plants", scheduledAt: tenDaysAgo)
        task.repeatFrequency = .daily
        task.repeatInterval = 3
        task.repeatFromCompletion = true
        context.insert(task)

        TaskCompletionEngine.complete(task, in: context)

        let next = try #require(try openTasks(context).first)
        let expected = calendar.date(byAdding: .day, value: 3, to: Date())!
        #expect(calendar.isDate(try #require(next.scheduledAt), inSameDayAs: expected))
        #expect(next.repeatFromCompletion)
    }

    @Test func repeatFromScheduleCountsFromScheduledDate() throws {
        let context = try makeContext()
        let calendar = Calendar.current
        let tenDaysAgo = calendar.date(byAdding: .day, value: -10, to: Date())!
        let task = OrbitTask(title: "Pay rent", scheduledAt: tenDaysAgo)
        task.repeatFrequency = .daily
        task.repeatInterval = 3
        context.insert(task)

        TaskCompletionEngine.complete(task, in: context)

        let next = try #require(try openTasks(context).first)
        let expected = calendar.date(byAdding: .day, value: -7, to: Date())!
        #expect(calendar.isDate(try #require(next.scheduledAt), inSameDayAs: expected))
    }

    @Test func trashAndPutBack() throws {
        let context = try makeContext()
        let task = OrbitTask(title: "Draft")
        context.insert(task)

        TaskTrash.moveToTrash(task, in: context)
        #expect(task.isTrashed)

        TaskTrash.restore(task, in: context)
        #expect(!task.isTrashed)

        TaskTrash.moveToTrash(task, in: context)
        TaskTrash.emptyTrash([task], in: context)
        #expect(try context.fetchCount(FetchDescriptor<OrbitTask>()) == 0)
    }

    @Test func upcomingStartsTomorrow() {
        let calendar = Calendar.current
        let today = OrbitTask(title: "Today", scheduledAt: Date())
        let tomorrow = OrbitTask(title: "Tomorrow", scheduledAt: calendar.date(byAdding: .day, value: 1, to: Date()))
        let deadlineOnly = OrbitTask(title: "Due", deadlineAt: calendar.date(byAdding: .day, value: 5, to: Date()))
        #expect(!UpcomingView.isUpcoming(today))
        #expect(UpcomingView.isUpcoming(tomorrow))
        #expect(UpcomingView.isUpcoming(deadlineOnly))
    }
}
