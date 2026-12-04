//
//  OrbitCalendar.swift
//  Orbit Tasks
//
//  Reads (never writes) the person's calendar events so Today and Upcoming
//  can show them beside tasks. Off until turned on in Settings.
//

import EventKit
import SwiftUI
import Combine

/// A calendar event, copied out of EventKit so views don't hold EKEvent.
struct OrbitCalendarEvent: Identifiable, Hashable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let isAllDay: Bool
    let calendarTitle: String
    let color: Color
}

@MainActor
final class OrbitCalendar: ObservableObject {
    static let shared = OrbitCalendar()

    /// The Settings switch. Stored so Today and Upcoming agree.
    static let enabledKey = "orbit.showCalendarEvents"

    @Published private(set) var hasAccess: Bool
    /// Bumped whenever the calendar database changes, so views reload.
    @Published private(set) var revision = 0

    private let store = EKEventStore()
    private var changeObserver: NSObjectProtocol?

    private init() {
        hasAccess = EKEventStore.authorizationStatus(for: .event) == .fullAccess
        changeObserver = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged,
            object: store,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.revision += 1 }
        }
    }

    var authorizationDenied: Bool {
        let status = EKEventStore.authorizationStatus(for: .event)
        return status == .denied || status == .restricted
    }

    /// Asks for calendar access. Returns true when granted.
    @discardableResult
    func requestAccess() async -> Bool {
        do {
            let granted = try await store.requestFullAccessToEvents()
            hasAccess = granted
            return granted
        } catch {
            hasAccess = false
            return false
        }
    }

    /// Events that overlap the given range, earliest first, all-day events first.
    func events(from start: Date, to end: Date) -> [OrbitCalendarEvent] {
        guard hasAccess, start < end else { return [] }
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        return store.events(matching: predicate)
            .map { event in
                OrbitCalendarEvent(
                    id: (event.eventIdentifier ?? UUID().uuidString) + "\(event.startDate.timeIntervalSince1970)",
                    title: event.title ?? "Untitled event",
                    start: event.startDate,
                    end: event.endDate,
                    isAllDay: event.isAllDay,
                    calendarTitle: event.calendar?.title ?? "",
                    color: event.calendar.map { Color(cgColor: $0.cgColor) } ?? .secondary
                )
            }
            .sorted {
                if $0.isAllDay != $1.isAllDay { return $0.isAllDay }
                return $0.start < $1.start
            }
    }

    /// Events on one calendar day.
    func events(on day: Date) -> [OrbitCalendarEvent] {
        let calendar = DateHelpers.calendar
        let start = calendar.startOfDay(for: day)
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return [] }
        return events(from: start, to: end)
    }
}

/// One read-only row for a calendar event.
struct CalendarEventRow: View {
    let event: OrbitCalendarEvent

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 2)
                .fill(event.color)
                .frame(width: 4)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(event.title)
                Text(timeText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var timeText: String {
        if event.isAllDay { return "All day" }
        return "\(DateHelpers.timeString(event.start)) – \(DateHelpers.timeString(event.end))"
    }
}
