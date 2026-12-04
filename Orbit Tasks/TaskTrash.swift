//
//  TaskTrash.swift
//  Orbit Tasks
//
//  Deleting a task moves it to the Trash, where it can be put back or
//  deleted for good. Callers save the context themselves, as before.
//

import Foundation
import SwiftData

@MainActor
enum TaskTrash {

    /// Moves a task to the Trash and cancels its reminder.
    static func moveToTrash(_ task: OrbitTask, in modelContext: ModelContext) {
        NotificationManager.shared.cancelReminder(for: task.id)
        task.stopTimerIfNeeded()
        task.trashedAt = Date()
        task.touch()
    }

    /// Puts a task back where it was and restores a future reminder.
    static func restore(_ task: OrbitTask, in modelContext: ModelContext) {
        task.trashedAt = nil
        task.touch()
        try? modelContext.save()

        if !task.isCompleted, let when = task.deadlineAt ?? task.scheduledAt, when > Date() {
            let id = task.id
            let title = task.title
            Task { await NotificationManager.shared.scheduleReminder(for: id, title: title, at: when) }
        }
    }

    /// Deletes one task from the Trash permanently.
    static func deletePermanently(_ task: OrbitTask, in modelContext: ModelContext) {
        NotificationManager.shared.cancelReminder(for: task.id)
        modelContext.delete(task)
        try? modelContext.save()
    }

    /// Deletes everything in the Trash permanently.
    static func emptyTrash(_ tasks: [OrbitTask], in modelContext: ModelContext) {
        for task in tasks where task.isTrashed {
            NotificationManager.shared.cancelReminder(for: task.id)
            modelContext.delete(task)
        }
        try? modelContext.save()
    }
}
