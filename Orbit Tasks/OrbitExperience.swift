import SwiftUI
import Combine

@MainActor
final class OrbitExperience: ObservableObject {
    static let shared = OrbitExperience()

    private enum Keys {
        static let hasCompletedOnboarding = "orbit.experience.hasCompletedOnboarding"
    }

    @Published private(set) var hasCompletedOnboarding: Bool

    private let defaults: UserDefaults

    private init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.hasCompletedOnboarding = defaults.bool(forKey: Keys.hasCompletedOnboarding)
    }

    var shouldShowOnboarding: Bool {
        !hasCompletedOnboarding
    }

    func completeOnboarding() {
        hasCompletedOnboarding = true
        defaults.set(true, forKey: Keys.hasCompletedOnboarding)
    }
}
