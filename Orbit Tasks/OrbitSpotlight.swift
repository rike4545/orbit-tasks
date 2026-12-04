//
//  OrbitSpotlight.swift
//  Orbit Tasks
//
//  Puts open tasks in Spotlight so they can be found from system search.
//  Private tasks and tasks in the Trash are never indexed. Tapping a result
//  opens the task.
//

import CoreSpotlight
import Foundation
import SwiftData
import UniformTypeIdentifiers

@MainActor
enum OrbitSpotlight {
    static let activityType = "com.orbittasks.open-task"
    private static let domain = "orbit.tasks"
    /// Spotlight is a convenience; very large lists are capped.
    private static let maxIndexed = 1_000

    /// Replaces the index with the current open tasks.
    static func reindex(container: ModelContainer = OrbitModelContainer.shared) {
        let context = container.mainContext
        var descriptor = FetchDescriptor<OrbitTask>(
            predicate: OrbitTask.openPredicate,
            sortBy: [SortDescriptor(\OrbitTask.updatedAt, order: .reverse)]
        )
        descriptor.fetchLimit = maxIndexed
        let tasks = ((try? context.fetch(descriptor)) ?? []).filter { !$0.isPrivate }

        let items = tasks.map(searchableItem(for:))
        Task {
            let index = CSSearchableIndex.default()
            try? await index.deleteSearchableItems(withDomainIdentifiers: [domain])
            guard !items.isEmpty else { return }
            try? await index.indexSearchableItems(items)
        }
    }

    /// Removes everything Orbit put in Spotlight.
    static func removeAll() {
        Task { try? await CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [domain]) }
    }

    private static func searchableItem(for task: OrbitTask) -> CSSearchableItem {
        let attributes = CSSearchableItemAttributeSet(contentType: .text)
        attributes.title = task.title
        var details: [String] = []
        if let project = task.project?.name, !project.isEmpty { details.append(project) }
        if let date = task.scheduledAt ?? task.deadlineAt { details.append(DateHelpers.relativeDayString(date)) }
        let notes = task.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !notes.isEmpty { details.append(notes) }
        attributes.contentDescription = details.joined(separator: " · ")
        attributes.keywords = task.tags.map(\.name)
        if let due = task.deadlineAt { attributes.dueDate = due }

        let item = CSSearchableItem(
            uniqueIdentifier: task.id.uuidString,
            domainIdentifier: domain,
            attributeSet: attributes
        )
        return item
    }

    /// The task id carried by a Spotlight tap or a handed-off activity.
    static func taskID(from activity: NSUserActivity) -> UUID? {
        if let identifier = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String {
            return UUID(uuidString: identifier)
        }
        if let identifier = activity.userInfo?["taskID"] as? String {
            return UUID(uuidString: identifier)
        }
        return nil
    }
}
