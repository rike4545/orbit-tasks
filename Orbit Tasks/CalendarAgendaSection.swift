import EventKit
import Combine
import SwiftUI
import UIKit

private struct OrbitCalendarEvent: Identifiable {
    let id: String
    let title: String
    let startDate: Date
    let endDate: Date
    let isAllDay: Bool
    let calendarTitle: String

    init(_ event: EKEvent) {
        id = event.eventIdentifier ?? UUID().uuidString
        title = event.title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? (event.title ?? "Untitled Event")
            : "Untitled Event"
        startDate = event.startDate
        endDate = event.endDate
        isAllDay = event.isAllDay
        calendarTitle = event.calendar.title
    }
}

@MainActor
private final class OrbitCalendarAccess: ObservableObject {
    @Published private(set) var events: [OrbitCalendarEvent] = []
    @Published private(set) var calendars: [EKCalendar] = []
    @Published private(set) var authorizationStatus = EKEventStore.authorizationStatus(for: .event)
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?

    private let store = EKEventStore()
    private let defaultsKey = "orbit.calendar.selectedCalendarIdentifiers"

    var selectedCalendarIdentifiers: Set<String> {
        get {
            Set(UserDefaults.standard.stringArray(forKey: defaultsKey) ?? [])
        }
        set {
            UserDefaults.standard.set(Array(newValue), forKey: defaultsKey)
            loadEvents()
        }
    }

    var canReadEvents: Bool {
        authorizationStatus == .fullAccess || authorizationStatus == .authorized
    }

    func requestAccess() {
        guard authorizationStatus == .notDetermined else {
            if canReadEvents { loadEvents() }
            return
        }

        isLoading = true
        store.requestFullAccessToEvents { [weak self] granted, error in
            Task { @MainActor in
                guard let self else { return }
                self.isLoading = false
                self.authorizationStatus = EKEventStore.authorizationStatus(for: .event)
                if let error {
                    self.errorMessage = error.localizedDescription
                } else if granted {
                    self.loadEvents()
                }
            }
        }
    }

    func loadEvents() {
        authorizationStatus = EKEventStore.authorizationStatus(for: .event)
        guard canReadEvents else { return }

        let now = Date()
        let start = Calendar.current.startOfDay(for: now)
        let end = Calendar.current.date(byAdding: .day, value: 15, to: start) ?? now.addingTimeInterval(15 * 86_400)
        calendars = store.calendars(for: .event).sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }

        let selected = selectedCalendarIdentifiers
        let chosenCalendars = selected.isEmpty ? calendars : calendars.filter { selected.contains($0.calendarIdentifier) }
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: chosenCalendars)
        events = store.events(matching: predicate)
            .sorted { $0.startDate < $1.startDate }
            .map(OrbitCalendarEvent.init)
        errorMessage = nil
    }

    func toggleCalendar(_ calendar: EKCalendar) {
        var selected = selectedCalendarIdentifiers
        if selected.isEmpty {
            selected = Set(calendars.map(\.calendarIdentifier))
        }
        if selected.contains(calendar.calendarIdentifier) {
            guard selected.count > 1 else { return }
            selected.remove(calendar.calendarIdentifier)
        } else {
            selected.insert(calendar.calendarIdentifier)
        }
        selectedCalendarIdentifiers = selected.count == calendars.count ? [] : selected
    }

    func isCalendarSelected(_ calendar: EKCalendar) -> Bool {
        let selected = selectedCalendarIdentifiers
        return selected.isEmpty || selected.contains(calendar.calendarIdentifier)
    }
}

struct CalendarAgendaSection: View {
    enum Range: Equatable {
        case today
        case upcoming

        var title: String {
            switch self {
            case .today: "Calendar"
            case .upcoming: "Calendar · Next 14 Days"
            }
        }
    }

    let range: Range
    @StateObject private var access = OrbitCalendarAccess()
    @Environment(\.openURL) private var openURL

    private var visibleEvents: [OrbitCalendarEvent] {
        switch range {
        case .today:
            let start = Calendar.current.startOfDay(for: Date())
            let end = Calendar.current.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
            access.events.filter { $0.startDate < end && $0.endDate > start }
        case .upcoming:
            access.events
        }
    }

    var body: some View {
        Section {
            if access.canReadEvents {
                if access.calendars.isEmpty {
                    Text("No calendars are available.")
                        .foregroundStyle(.secondary)
                } else if visibleEvents.isEmpty {
                    Text(range == .today ? "No calendar events today." : "No upcoming calendar events.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(visibleEvents) { event in
                        HStack(alignment: .top, spacing: 12) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(Color.accentColor)
                                .frame(width: 3, height: 34)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(event.title)
                                    .font(.body.weight(.medium))
                                Text(event.isAllDay ? "All day" : event.startDate.formatted(date: .omitted, time: .shortened) + " – " + event.endDate.formatted(date: .omitted, time: .shortened))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(event.calendarTitle)
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            Spacer(minLength: 0)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }

                Menu {
                    ForEach(access.calendars, id: \.calendarIdentifier) { calendar in
                        Button {
                            access.toggleCalendar(calendar)
                        } label: {
                            if access.isCalendarSelected(calendar) {
                                Label(calendar.title, systemImage: "checkmark")
                            } else {
                                Text(calendar.title)
                            }
                        }
                    }
                    Button("Show All Calendars") {
                        access.selectedCalendarIdentifiers = []
                    }
                } label: {
                    Label("Choose Calendars", systemImage: "calendar.badge.gearshape")
                        .font(.caption)
                }
                .foregroundStyle(.secondary)
            } else if access.authorizationStatus == .denied || access.authorizationStatus == .restricted {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Calendar access is off.")
                        .foregroundStyle(.secondary)
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            openURL(url)
                        }
                    }
                    .font(.subheadline)
                }
            } else {
                Button {
                    access.requestAccess()
                } label: {
                    Label("Connect Calendar", systemImage: "calendar.badge.plus")
                }
                .disabled(access.isLoading)
            }

            if let errorMessage = access.errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text(range.title)
        }
        .task {
            if access.canReadEvents {
                access.loadEvents()
            }
        }
    }
}
