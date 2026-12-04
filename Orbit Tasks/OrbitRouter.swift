//
//  OrbitRouter.swift
//  Orbit Tasks
//
//  Lets Siri, Shortcuts and Spotlight open a list or a task in the running app.
//

import SwiftUI
import SwiftData
import Combine

@MainActor
final class OrbitRouter: ObservableObject {
    static let shared = OrbitRouter()

    /// The tab or sidebar item to show next. RootView clears it once shown.
    @Published var requestedSection: OrbitRootSection?

    private init() {}

    func open(_ section: OrbitRootSection) {
        requestedSection = section
    }

    /// Opens a task's editor, looked up by id in the shared store.
    func openTask(id: UUID) {
        let context = OrbitModelContainer.shared.mainContext
        var descriptor = FetchDescriptor<OrbitTask>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        guard let task = try? context.fetch(descriptor).first, !task.isTrashed else { return }
        TaskEditorCoordinator.shared.present(task: task)
    }
}
