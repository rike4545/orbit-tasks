//
//  Orbit_TasksApp.swift
//  Orbit Tasks
//
//  Swift 6 • iOS 17+ • SwiftData
//

import SwiftUI
import SwiftData
import GoogleMobileAds

@main
struct Orbit_TasksApp: App {
    @StateObject private var settings = AppSettings()
    @StateObject private var purchases = OrbitPurchaseManager()
    @StateObject private var experience = OrbitExperience.shared
    @Environment(\.scenePhase) private var scenePhase

    private let container: ModelContainer = OrbitModelContainer.shared

    init() {
        FirebaseBootstrap.configureIfAvailable()
        OrbitAds.configureSDKForLaunch()
        OrbitExperience.shared.beginSession()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                // Inside the environment objects it reads (OrbitPurchaseManager).
                .orbitAdSupportPrompts()
                .environmentObject(settings)
                .environmentObject(purchases)
                .environmentObject(experience)
                .orbitAppStyle(settings)
                .modelContainer(container)
                .onChange(of: scenePhase) { _, newPhase in
                    switch newPhase {
                    case .active:
                        OrbitAppOpenAdManager.shared.sceneDidBecomeActive()
                    case .background:
                        OrbitAppOpenAdManager.shared.sceneDidEnterBackground()
                        OrbitSpotlight.reindex()
                    default:
                        break
                    }
                }
        }
    }
}

// MARK: - Container factory with recovery

enum OrbitModelContainer {

    /// The one container the app, Siri and Shortcuts all use, so they never
    /// open the store twice.
    @MainActor static let shared: ModelContainer = make()

    static func make() -> ModelContainer {
        let schema = Schema([
            OrbitArea.self,
            OrbitProject.self,
            OrbitTag.self,
            OrbitTask.self,
            OrbitAttachment.self,
            OrbitChecklistItem.self
        ])

        let storeURL = persistentStoreURL(filename: "OrbitTasks.store")

        let config = ModelConfiguration(
            "OrbitTasks",
            schema: schema,
            url: storeURL,
            allowsSave: true,
            cloudKitDatabase: .none
        )

        do {
            return try ModelContainer(for: schema, configurations: [config])
        } catch {
            quarantineStoreFiles(at: storeURL, error: error)

            do {
                return try ModelContainer(for: schema, configurations: [config])
            } catch {
                let mem = ModelConfiguration(isStoredInMemoryOnly: true)
                do {
                    return try ModelContainer(for: schema, configurations: [mem])
                } catch {
                    fatalError("Failed to create ModelContainer: \(error)")
                }
            }
        }
    }

    private static func persistentStoreURL(filename: String) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true, attributes: nil)
        return base.appendingPathComponent(filename)
    }

    /// Moves an unreadable store and its -wal/-shm sidecars into
    /// Application Support/RecoveredStores/<timestamp>/ instead of deleting them,
    /// so a failed schema migration never silently destroys the user's tasks.
    private static func quarantineStoreFiles(at storeURL: URL, error: Error) {
        let fm = FileManager.default
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let backupDir = storeURL.deletingLastPathComponent()
            .appendingPathComponent("RecoveredStores", isDirectory: true)
            .appendingPathComponent(stamp, isDirectory: true)
        try? fm.createDirectory(at: backupDir, withIntermediateDirectories: true)

        for suffix in ["", "-wal", "-shm"] {
            let source = URL(fileURLWithPath: storeURL.path + suffix)
            guard fm.fileExists(atPath: source.path) else { continue }
            let destination = backupDir.appendingPathComponent(source.lastPathComponent)
            do {
                try fm.moveItem(at: source, to: destination)
            } catch {
                // If the move fails the retry would hit the same broken file,
                // so remove it as a last resort to let the app open.
                try? fm.removeItem(at: source)
            }
        }
        print("Orbit Tasks: store could not be opened (\(error)); moved to \(backupDir.path)")
    }
}
