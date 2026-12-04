import SwiftUI
import CoreSpotlight

enum OrbitRootSection: String, CaseIterable, Identifiable {
    case inbox, today, plan, review, browse, search, settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .inbox: L10n.string("tab.inbox")
        case .today: L10n.string("tab.today")
        case .plan: L10n.string("tab.plan")
        case .review: L10n.string("tab.review")
        case .browse: L10n.string("tab.browse")
        case .search: L10n.string("tab.search")
        case .settings: L10n.string("tab.settings")
        }
    }

    var symbol: String {
        switch self {
        case .inbox: "tray.full"
        case .today: "sun.max"
        case .plan: "calendar"
        case .review: "checkmark.seal"
        case .browse: "square.grid.2x2"
        case .search: "magnifyingglass"
        case .settings: "gearshape"
        }
    }

    @ViewBuilder
    var destination: some View {
        switch self {
        case .inbox: InboxView()
        case .today: TodayView()
        case .plan: PlanView()
        case .review: ReviewFlowView()
        case .browse: BrowseView()
        case .search: SearchView()
        case .settings: SettingsView()
        }
    }
}

struct RootView: View {
    @StateObject private var undoCenter = OrbitUndoCenter()
    @StateObject private var experience = OrbitExperience.shared
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var selectedSection: OrbitRootSection = .inbox
    @ObservedObject private var router = OrbitRouter.shared

    var body: some View {
        Group {
            if horizontalSizeClass == .regular {
                NavigationSplitView {
                    List {
                        ForEach(OrbitRootSection.allCases) { section in
                            Button {
                                selectedSection = section
                            } label: {
                                Label(section.title, systemImage: section.symbol)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .listRowBackground(selectedSection == section ? Color.accentColor.opacity(0.14) : Color.clear)
                        }
                    }
                    .navigationTitle("Orbit Tasks")
                    .listStyle(.sidebar)
                } detail: {
                    NavigationStack {
                        selectedSection.destination
                    }
                }
            } else {
                TabView(selection: $selectedSection) {
                    ForEach(OrbitRootSection.allCases) { section in
                        NavigationStack { section.destination }
                            .tabItem { Label(section.title, systemImage: section.symbol) }
                            .tag(section)
                    }
                }
                .toolbarBackground(.visible, for: .tabBar)
                .toolbarBackground(.ultraThinMaterial, for: .tabBar)
                .toolbarColorScheme(settings.preferredColorScheme ?? .dark, for: .tabBar)
            }
        }
        .environmentObject(undoCenter)
        .orbitUndoToast(center: undoCenter)
        .overlay(TaskEditorCoordinator.shared.sheetPresenter())
        .fullScreenCover(isPresented: onboardingBinding) {
            OrbitOnboardingView {
                experience.completeOnboarding()
                Task { @MainActor in OrbitAds.onboardingDidComplete() }
            }
        }
        .task {
            await OrbitAds.startMonetizationAfterLaunchIfNeeded()
        }
        .onChange(of: router.requestedSection) { _, section in
            guard let section else { return }
            selectedSection = section
            router.requestedSection = nil
        }
        .onAppear {
            if let section = router.requestedSection {
                selectedSection = section
                router.requestedSection = nil
            }
        }
        .onContinueUserActivity(OrbitSpotlight.activityType) { activity in
            if let id = OrbitSpotlight.taskID(from: activity) { router.openTask(id: id) }
        }
        .onContinueUserActivity(CSSearchableItemActionType) { activity in
            if let id = OrbitSpotlight.taskID(from: activity) { router.openTask(id: id) }
        }
    }

    private var onboardingBinding: Binding<Bool> {
        Binding(
            get: { experience.shouldShowOnboarding },
            set: { presented in
                if presented == false, experience.shouldShowOnboarding {
                    experience.completeOnboarding()
                    Task { @MainActor in OrbitAds.onboardingDidComplete() }
                }
            }
        )
    }
}
