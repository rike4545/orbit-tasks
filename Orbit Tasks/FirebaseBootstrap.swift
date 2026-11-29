import FirebaseCore
import Foundation

/// Starts Firebase as early as possible in launch.
///
/// Firebase needs this app's own GoogleService-Info.plist (downloaded from the
/// Firebase console for this bundle ID) in the app target. Until that file is
/// added, this leaves Firebase off rather than crashing at launch, the way an
/// unguarded `FirebaseApp.configure()` would.
///
/// Analytics follows the choice made in Google's consent form: UMP stores it
/// as an IAB TCF string, which Firebase reads on its own.
enum FirebaseBootstrap {
    static func configureIfAvailable() {
        guard FirebaseApp.app() == nil else { return }
        guard Bundle.main.path(forResource: "GoogleService-Info", ofType: "plist") != nil else {
            #if DEBUG
            print("Firebase is off: add GoogleService-Info.plist for \(Bundle.main.bundleIdentifier ?? "this app").")
            #endif
            return
        }
        FirebaseApp.configure()
    }
}
