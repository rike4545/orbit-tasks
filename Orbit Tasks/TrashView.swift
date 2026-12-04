//
//  TrashView.swift
//  Orbit Tasks
//
//  Deleted tasks wait here until they are put back or the Trash is emptied.
//

import SwiftUI
import SwiftData

struct TrashView: View {
    @Environment(\.modelContext) private var modelContext

    @Query(
        filter: #Predicate<OrbitTask> { t in t.trashedAt != nil },
        sort: [SortDescriptor(\OrbitTask.trashedAt, order: .reverse)]
    )
    private var trashedTasks: [OrbitTask]

    @State private var confirmEmpty = false

    var body: some View {
        List {
            if trashedTasks.isEmpty {
                EmptyStateView(
                    systemImage: "trash",
                    title: "Trash is empty",
                    subtitle: "Deleted tasks wait here until you empty the Trash."
                )
                .listRowSeparator(.hidden)
            } else {
                Section {
                    ForEach(trashedTasks) { task in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(task.title.isEmpty ? "Untitled task" : task.title)
                                .strikethrough(task.isCompleted)
                            if let trashedAt = task.trashedAt {
                                Text("Deleted \(trashedAt.formatted(.relative(presentation: .named)))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .swipeActions(edge: .leading) {
                            Button { TaskTrash.restore(task, in: modelContext) } label: {
                                Label("Put Back", systemImage: "arrow.uturn.backward")
                            }
                            .tint(.blue)
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                TaskTrash.deletePermanently(task, in: modelContext)
                            } label: {
                                Label("Delete Now", systemImage: "trash.slash")
                            }
                        }
                        .contextMenu {
                            Button { TaskTrash.restore(task, in: modelContext) } label: {
                                Label("Put Back", systemImage: "arrow.uturn.backward")
                            }
                            Button(role: .destructive) {
                                TaskTrash.deletePermanently(task, in: modelContext)
                            } label: {
                                Label("Delete Now", systemImage: "trash.slash")
                            }
                        }
                    }
                } footer: {
                    Text("Swipe right to put a task back. Swipe left to delete it for good.")
                }
            }
        }
        .navigationTitle("Trash")
        .orbitAdPlacement()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Empty Trash", role: .destructive) { confirmEmpty = true }
                    .disabled(trashedTasks.isEmpty)
            }
        }
        .confirmationDialog(
            "Delete \(trashedTasks.count) \(trashedTasks.count == 1 ? "task" : "tasks") for good?",
            isPresented: $confirmEmpty,
            titleVisibility: .visible
        ) {
            Button("Empty Trash", role: .destructive) {
                TaskTrash.emptyTrash(trashedTasks, in: modelContext)
            }
        } message: {
            Text("This can't be undone.")
        }
    }
}
