//
//  UpcomingView.swift
//  Orbit Tasks
//
//  Tasks with a date after today, a day at a time for the next week and then
//  a month at a time. With calendar events turned on, each of the next seven
//  days also lists its events.
//

import SwiftUI
import SwiftData

struct UpcomingView: View {
    private struct DayGroup: Identifiable {
        let id: Date
        let title: String
        let isSingleDay: Bool
        let tasks: [OrbitTask]
        let events: [OrbitCalendarEvent]
    }

    @Environment(\.modelContext) private var modelContext
    @AppStorage(OrbitCalendar.enabledKey) private var showCalendarEvents = false
    @ObservedObject private var calendarStore = OrbitCalendar.shared
    @State private var addDate: AddDate?

    private struct AddDate: Identifiable {
        let id: Date
    }

    @Query(
        filter: #Predicate<OrbitTask> { t in t.isCompleted == false && t.trashedAt == nil },
        sort: [SortDescriptor(\OrbitTask.updatedAt, order: .reverse)]
    )
    private var openTasks: [OrbitTask]

    /// The date a task appears under in Upcoming: its scheduled date, or its
    /// deadline when it has no scheduled date.
    static func upcomingDate(for task: OrbitTask) -> Date? {
        task.scheduledAt ?? task.deadlineAt
    }

    /// True for open tasks dated tomorrow or later.
    static func isUpcoming(_ task: OrbitTask, now: Date = Date()) -> Bool {
        guard !task.isCompleted, !task.isTrashed, let date = upcomingDate(for: task) else { return false }
        let calendar = DateHelpers.calendar
        let startOfToday = calendar.startOfDay(for: now)
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: startOfToday) else { return false }
        return date >= tomorrow
    }

    private var groups: [DayGroup] {
        _ = calendarStore.revision
        let calendar = DateHelpers.calendar
        let now = Date()
        let today = calendar.startOfDay(for: now)
        let upcoming = openTasks
            .filter { Self.isUpcoming($0, now: now) }
            .sorted { (Self.upcomingDate(for: $0) ?? .distantFuture) < (Self.upcomingDate(for: $1) ?? .distantFuture) }

        var result: [DayGroup] = []

        // The next seven days, one section each (shown even when empty if
        // there are events that day).
        for offset in 1...7 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today) else { continue }
            let tasks = upcoming.filter { calendar.isDate(Self.upcomingDate(for: $0) ?? .distantPast, inSameDayAs: day) }
            let events = showCalendarEvents ? calendarStore.events(on: day) : []
            guard !tasks.isEmpty || !events.isEmpty else { continue }
            result.append(DayGroup(
                id: day,
                title: offset == 1 ? "Tomorrow" : day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()),
                isSingleDay: true,
                tasks: tasks,
                events: events
            ))
        }

        // After that, one section per month.
        guard let afterWeek = calendar.date(byAdding: .day, value: 8, to: today) else { return result }
        let later = upcoming.filter { (Self.upcomingDate(for: $0) ?? .distantPast) >= afterWeek }
        let byMonth = Dictionary(grouping: later) { task -> Date in
            let date = Self.upcomingDate(for: task) ?? afterWeek
            return calendar.date(from: calendar.dateComponents([.year, .month], from: date)) ?? date
        }
        for month in byMonth.keys.sorted() {
            let sameYear = calendar.component(.year, from: month) == calendar.component(.year, from: now)
            result.append(DayGroup(
                id: month,
                title: sameYear
                    ? month.formatted(.dateTime.month(.wide))
                    : month.formatted(.dateTime.month(.wide).year()),
                isSingleDay: false,
                tasks: byMonth[month] ?? [],
                events: []
            ))
        }
        return result
    }

    var body: some View {
        List {
            if groups.isEmpty {
                EmptyStateView(
                    systemImage: "calendar",
                    title: "Nothing upcoming",
                    subtitle: "Tasks you schedule for tomorrow or later show up here."
                )
                .listRowSeparator(.hidden)
            } else {
                ForEach(groups) { group in
                    Section {
                        ForEach(group.events) { event in
                            CalendarEventRow(event: event)
                        }
                        ForEach(group.tasks) { task in
                            TaskRowView(task: task, onToggleDone: { complete(task) }, onOpen: {
                                TaskEditorCoordinator.shared.present(task: task)
                            })
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) { delete(task) } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                        }
                    } header: {
                        HStack {
                            Text(group.title)
                            Spacer()
                            if group.isSingleDay {
                                Button {
                                    addDate = AddDate(id: group.id)
                                } label: {
                                    Image(systemName: "plus")
                                }
                                .accessibilityLabel("Add a task for \(group.title)")
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Upcoming")
        .sheet(item: $addDate) { day in
            TaskEditorSheet(mode: .create(initialBucket: .scheduled(day.id)))
        }
        .orbitAdPlacement()
    }

    private func complete(_ task: OrbitTask) {
        TaskCompletionEngine.complete(task, in: modelContext)
    }

    private func delete(_ task: OrbitTask) {
        TaskTrash.moveToTrash(task, in: modelContext)
        try? modelContext.save()
    }
}
