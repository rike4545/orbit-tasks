import SwiftUI
import EventKit
import UserNotifications
import UIKit

@MainActor
struct PermissionCenterView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined
    @State private var calendarStatus = EKEventStore.authorizationStatus(for: .event)
    @State private var remindersStatus = EKEventStore.authorizationStatus(for: .reminder)
    @State private var isRequestingNotifications = false
    @State private var isRequestingCalendar = false
    @State private var isRequestingReminders = false
    @State private var message: String?

    private let eventStore = EKEventStore()

    var body: some View {
        Form {
            Section {
                permissionRow(
                    title: "Notifications",
                    detail: "Alerts and sounds for task reminders.",
                    status: notificationLabel,
                    symbol: "bell.badge",
                    actionTitle: notificationActionTitle,
                    isLoading: isRequestingNotifications,
                    action: requestNotifications
                )

                permissionRow(
                    title: "Calendar",
                    detail: "Show read-only calendar events in Today and Upcoming.",
                    status: eventStatusLabel(calendarStatus),
                    symbol: "calendar",
                    actionTitle: eventActionTitle(calendarStatus),
                    isLoading: isRequestingCalendar,
                    action: requestCalendar
                )

                permissionRow(
                    title: "Reminders",
                    detail: "Allow an optional Apple Reminders import workflow.",
                    status: eventStatusLabel(remindersStatus),
                    symbol: "checklist",
                    actionTitle: reminderActionTitle,
                    isLoading: isRequestingReminders,
                    action: requestReminders
                )
            } footer: {
                Text("Orbit Tasks asks only when you choose a feature that needs access. You can change permissions at any time in iOS Settings.")
            }

            Section("Not required") {
                Label("Photos and videos", systemImage: "photo")
                Text("Use the system photo picker to select individual items without granting full library access.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Label("Files", systemImage: "folder")
                Text("Use the document picker to choose files. Orbit Tasks does not need broad file-system access.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Label("Location, contacts, and microphone", systemImage: "hand.raised")
                Text("These permissions are not needed for the current task-management feature set.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let message {
                Section {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                Button {
                    openAppSettings()
                } label: {
                    Label("Open iOS Settings", systemImage: "arrow.up.forward.app")
                }
            }
        }
        .navigationTitle("Permissions")
        .navigationBarTitleDisplayMode(.inline)
        .task { await refreshStatuses() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await refreshStatuses() }
            }
        }
    }

    @ViewBuilder
    private func permissionRow(
        title: String,
        detail: String,
        status: String,
        symbol: String,
        actionTitle: String,
        isLoading: Bool,
        action: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: symbol)
                    .font(.title3)
                    .foregroundStyle(.tint)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.body.weight(.semibold))
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(status)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(status == "Allowed" || status == "Provisional" ? .green : .secondary)
                }
                Spacer(minLength: 0)
            }

            if actionTitle != "Granted" {
                Button(actionTitle, action: action)
                    .disabled(isLoading)
                    .font(.subheadline.weight(.semibold))
            }
        }
        .padding(.vertical, 4)
    }

    private var notificationLabel: String {
        switch notificationStatus {
        case .authorized: "Allowed"
        case .provisional: "Provisional"
        case .ephemeral: "Temporary"
        case .denied: "Denied"
        case .notDetermined: "Not requested"
        @unknown default: "Unknown"
        }
    }

    private var notificationActionTitle: String {
        switch notificationStatus {
        case .authorized, .provisional, .ephemeral: "Granted"
        case .denied: "Open Settings"
        default: "Enable Notifications"
        }
    }

    private func eventStatusLabel(_ status: EKAuthorizationStatus) -> String {
        switch status {
        case .fullAccess, .authorized: "Allowed"
        case .writeOnly: "Write-only access"
        case .denied: "Denied"
        case .restricted: "Restricted"
        case .notDetermined: "Not requested"
        @unknown default: "Unknown"
        }
    }

    private func eventActionTitle(_ status: EKAuthorizationStatus) -> String {
        switch status {
        case .fullAccess, .authorized: "Granted"
        case .denied, .restricted: "Open Settings"
        default: "Enable Calendar Access"
        }
    }

    private var reminderActionTitle: String {
        switch remindersStatus {
        case .fullAccess, .authorized: "Granted"
        case .denied, .restricted: "Open Settings"
        default: "Enable Reminders Access"
        }
    }

    private func refreshStatuses() async {
        notificationStatus = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        calendarStatus = EKEventStore.authorizationStatus(for: .event)
        remindersStatus = EKEventStore.authorizationStatus(for: .reminder)
    }

    private func requestNotifications() {
        if notificationStatus == .denied {
            openAppSettings()
            return
        }
        isRequestingNotifications = true
        Task {
            do {
                _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound])
                message = "Notification permission response received."
            } catch {
                message = "Could not request notifications: \(error.localizedDescription)"
            }
            await refreshStatuses()
            isRequestingNotifications = false
        }
    }

    private func requestCalendar() {
        if calendarStatus == .denied || calendarStatus == .restricted {
            openAppSettings()
            return
        }
        isRequestingCalendar = true
        eventStore.requestFullAccessToEvents { granted, error in
            Task { @MainActor in
                calendarStatus = EKEventStore.authorizationStatus(for: .event)
                message = error.map { "Calendar access request failed: \($0.localizedDescription)" }
                    ?? (granted ? "Calendar access granted." : "Calendar access was not granted.")
                isRequestingCalendar = false
            }
        }
    }

    private func requestReminders() {
        if remindersStatus == .denied || remindersStatus == .restricted {
            openAppSettings()
            return
        }
        isRequestingReminders = true
        eventStore.requestFullAccessToReminders { granted, error in
            Task { @MainActor in
                remindersStatus = EKEventStore.authorizationStatus(for: .reminder)
                message = error.map { "Reminders access request failed: \($0.localizedDescription)" }
                    ?? (granted ? "Reminders access granted." : "Reminders access was not granted.")
                isRequestingReminders = false
            }
        }
    }

    private func openAppSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}
