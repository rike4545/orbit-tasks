import SwiftUI
import Combine
import GoogleMobileAds
import UIKit
import AppTrackingTransparency
#if canImport(UserMessagingPlatform)
import UserMessagingPlatform
#endif

#if DEBUG
private enum OrbitAdRuntimeOptions {
    static let useTestAdsKey = "orbit.ads.useTestAds"

    static var useTestAds: Bool {
        if let override = ProcessInfo.processInfo.environment["ORBIT_ADS_USE_TEST_UNITS"] {
            let normalized = override.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return normalized == "1" || normalized == "true" || normalized == "yes"
        }

        if let idx = ProcessInfo.processInfo.arguments.firstIndex(of: "-OrbitUseTestAds"),
           ProcessInfo.processInfo.arguments.indices.contains(idx + 1) {
            let raw = ProcessInfo.processInfo.arguments[idx + 1].lowercased()
            return raw == "1" || raw == "true" || raw == "yes"
        }

        if UserDefaults.standard.object(forKey: useTestAdsKey) != nil {
            return UserDefaults.standard.bool(forKey: useTestAdsKey)
        }

        #if DEBUG
        return true
        #else
        return false
        #endif
    }

    static func setUseTestAds(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: useTestAdsKey)
    }
}
#else
private enum OrbitAdRuntimeOptions {
    static var useTestAds: Bool { false }
}
#endif

private enum OrbitAdConfig {
    static let productionBannerAdUnitID = "ca-app-pub-9917450718827221/5504772107"
#if DEBUG
    static let testBannerAdUnitID = "ca-app-pub-3940256099942544/2435281174"
#endif

    static var bannerAdUnitID: String {
        #if DEBUG
        OrbitAdRuntimeOptions.useTestAds ? testBannerAdUnitID : productionBannerAdUnitID
        #else
        productionBannerAdUnitID
        #endif
    }
}

/// Decides whether ad setup may run at all.
enum OrbitAdEligibility {
    /// Setup shows consent and tracking prompts, so it must wait until onboarding is finished
    /// and the App Store entitlement is known, and must never run for someone who bought
    /// Remove Ads.
    static func shouldPrepareAds(
        hasCompletedOnboarding: Bool,
        isEntitlementResolved: Bool,
        hasRemovedAds: Bool
    ) -> Bool {
        hasCompletedOnboarding && isEntitlementResolved && !hasRemovedAds
    }
}

/// Resumes a continuation once, for whichever of several callers gets there first.
@MainActor
private final class OrbitResumeOnce {
    private var continuation: CheckedContinuation<Void, Never>?

    init(_ continuation: CheckedContinuation<Void, Never>) {
        self.continuation = continuation
    }

    func resume() {
        continuation?.resume()
        continuation = nil
    }
}

enum OrbitAds {
    /// Longest wait for mediation adapters before the banner may load. The SDK itself waits up
    /// to 30 seconds for a slow adapter; one that finishes late joins later requests. Kept short
    /// so the first banner appears promptly.
    private static let adapterStartTimeout: Duration = .seconds(1)

    @MainActor private static var isPreparing = false
    @MainActor private static var hasStartedMonetization = false
    @MainActor private static var sdkStartTask: Task<Void, Never>?

    /// Ads may be requested only while the consent SDK allows it.
    @MainActor
    static var canLoadAds: Bool {
        #if canImport(UserMessagingPlatform)
        return ConsentInformation.shared.canRequestAds
        #else
        return true
        #endif
    }

    @MainActor
    static var privacyOptionsRequired: Bool {
        #if canImport(UserMessagingPlatform)
        return ConsentInformation.shared.privacyOptionsRequirementStatus == .required
        #else
        return false
        #endif
    }

    @MainActor
    static func presentPrivacyOptions() {
        #if canImport(UserMessagingPlatform)
        guard let root = UIApplication.shared.adPresentationHostViewController else { return }
        ConsentForm.presentPrivacyOptionsForm(from: root) { _ in
            Task { @MainActor in
                // Drop the ad requested under the old choice, then load again if still allowed.
                OrbitBannerController.shared.stop()
                prepareIfNeeded()
            }
        }
        #endif
    }

    /// Safe to call at any time and as often as needed: at launch, when the entitlement check or
    /// onboarding finishes, and whenever the app becomes active. The last one is the retry path
    /// when consent could not be gathered, for example because the device was offline.
    @MainActor
    static func prepareIfNeeded() {
        guard isEligible else {
            OrbitBannerController.shared.stop()
            return
        }
        guard !hasStartedMonetization else {
            OrbitBannerController.shared.start()
            return
        }
        guard !isPreparing else { return }
        isPreparing = true
        Task { @MainActor in
            await prepare()
            isPreparing = false
        }
    }

    @MainActor
    private static var isEligible: Bool {
        OrbitAdEligibility.shouldPrepareAds(
            hasCompletedOnboarding: OrbitExperience.shared.hasCompletedOnboarding,
            isEntitlementResolved: OrbitMonetizationKeys.entitlementResolved,
            hasRemovedAds: UserDefaults.standard.bool(forKey: OrbitMonetizationKeys.adsRemovedEntitlement)
        )
    }

    /// Order matters: consent (UMP), then tracking permission (ATT), then the SDK. Mediation
    /// adapters read the consent state when they start, so they must not start before it is known.
    /// When both were settled on an earlier launch there is nothing to ask, so ads start at once
    /// while the consent information refreshes in the background.
    @MainActor
    private static func prepare() async {
        await refreshConsentInformation {
            guard canLoadAds, ATTrackingManager.trackingAuthorizationStatus != .notDetermined else { return }
            Task { @MainActor in await startAds() }
        }

        // Lets the first screen settle before any system prompt.
        try? await Task.sleep(for: .milliseconds(600))
        // Prompts need an active app; becoming active calls prepareIfNeeded() again.
        guard UIApplication.shared.applicationState == .active else { return }

        await presentConsentFormIfRequired()
        await requestTrackingAuthorizationIfNeeded()

        guard canLoadAds else {
            OrbitBannerController.shared.stop()
            return
        }
        await startAds()
    }

    /// Starts the SDK once, however many callers arrive, then loads the banner.
    @MainActor
    private static func startAds() async {
        let task = sdkStartTask ?? Task { @MainActor in
            await startSDK()
            hasStartedMonetization = true
        }
        sdkStartTask = task
        await task.value

        // The entitlement or consent may have changed while the SDK was starting.
        guard isEligible else { return }
        OrbitBannerController.shared.start()
    }

    /// Returns when every adapter has started or `adapterStartTimeout` passes, whichever is first.
    @MainActor
    private static func startSDK() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let once = OrbitResumeOnce(continuation)
            Task { @MainActor in
                _ = await MobileAds.shared.start()
                once.resume()
            }
            Task { @MainActor in
                try? await Task.sleep(for: adapterStartTimeout)
                once.resume()
            }
        }
    }

    /// `onRequested` runs as soon as the refresh has been requested, without waiting for the
    /// network: from then on `canLoadAds` reflects the choice saved by an earlier launch.
    @MainActor
    private static func refreshConsentInformation(onRequested: @MainActor () -> Void) async {
        #if canImport(UserMessagingPlatform)
        let parameters = RequestParameters()
        parameters.isTaggedForUnderAgeOfConsent = false

        // On failure `canRequestAds` still reflects the choice saved by an earlier launch.
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            ConsentInformation.shared.requestConsentInfoUpdate(with: parameters) { _ in
                continuation.resume()
            }
            onRequested()
        }
        #else
        onRequested()
        #endif
    }

    @MainActor
    private static func presentConsentFormIfRequired() async {
        #if canImport(UserMessagingPlatform)
        guard let root = UIApplication.shared.adPresentationHostViewController else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            ConsentForm.loadAndPresentIfRequired(from: root) { _ in
                continuation.resume()
            }
        }
        #endif
    }

    @MainActor
    private static func requestTrackingAuthorizationIfNeeded() async {
        guard ATTrackingManager.trackingAuthorizationStatus == .notDetermined else { return }
        // The prompt is only shown while the app is active; otherwise it is asked on a later launch.
        guard UIApplication.shared.applicationState == .active else { return }
        _ = await ATTrackingManager.requestTrackingAuthorization()
    }

    #if DEBUG
    static var isUsingTestAds: Bool {
        OrbitAdRuntimeOptions.useTestAds
    }

    static var bannerAdUnitID: String { OrbitAdConfig.bannerAdUnitID }
    #endif

    static func configureSDKForLaunch() {
        #if DEBUG
        if OrbitAdRuntimeOptions.useTestAds {
            MobileAds.shared.requestConfiguration.testDeviceIdentifiers = ["SIMULATOR"]
        }
        print("OrbitAds: launch mode = \(OrbitAdRuntimeOptions.useTestAds ? "test" : "production")")
        #endif
    }

    #if DEBUG
    @MainActor
    static func setUseTestAds(_ enabled: Bool) {
        OrbitAdRuntimeOptions.setUseTestAds(enabled)
        // The ad unit changed, so replace the loaded banner.
        OrbitBannerController.shared.stop()
        prepareIfNeeded()
    }

    @MainActor
    static func openAdInspectorForDebug() async -> String {
        guard let root = UIApplication.shared.adPresentationHostViewController else {
            return "No active view controller available for Ad Inspector."
        }

        return await withCheckedContinuation { continuation in
            MobileAds.shared.presentAdInspector(from: root) { error in
                if let error {
                    continuation.resume(returning: "Ad Inspector error: \(error.localizedDescription)")
                } else {
                    continuation.resume(returning: "Ad Inspector closed.")
                }
            }
        }
    }
    #endif
}

/// Retry schedule for banners that fail to fill: 8s, then doubling, capped at 5 minutes.
/// Repeated no-fill responses should back off rather than re-request every few seconds.
enum OrbitBannerRetryPolicy {
    static let initialDelaySeconds: Double = 8
    static let maxDelaySeconds: Double = 300

    static func nextDelaySeconds(after delaySeconds: Double) -> Double {
        min(max(delaySeconds * 2, initialDelaySeconds), maxDelaySeconds)
    }
}

/// Shows one shared view inside whichever registered container is on screen.
///
/// Containers come and go as screens switch; the shared view outlives all of them. When two are
/// on screen at once (a push, or a back swipe that may be cancelled) the latest to appear wins,
/// and the view returns to the other one if that container goes away.
@MainActor
final class OrbitSharedViewHost {
    private struct WeakContainer {
        weak var view: UIView?
    }

    private var containers: [WeakContainer] = []
    private var isPlacementScheduled = false

    /// Called after the shared view moves into a container.
    var onPlaced: (UIWindow) -> Void = { _ in }

    var sharedView: UIView? {
        didSet {
            guard oldValue !== sharedView else { return }
            oldValue?.removeFromSuperview()
            schedulePlacement()
        }
    }

    func containerWindowDidChange(_ container: UIView) {
        if container.window != nil {
            containers.removeAll { $0.view === container }
            containers.append(WeakContainer(view: container))
        }
        schedulePlacement()
    }

    /// Placement waits for the next main-actor turn: UIKit is still walking the view tree when a
    /// container changes window, and moving a subview then is unsafe. It also collapses a burst
    /// of fast screen switches into one move.
    private func schedulePlacement() {
        guard !isPlacementScheduled else { return }
        isPlacementScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isPlacementScheduled = false
            self.placeSharedView()
        }
    }

    func placeSharedView() {
        containers.removeAll { $0.view == nil }
        guard let sharedView,
              let container = containers.last(where: { $0.view?.window != nil })?.view,
              let window = container.window,
              sharedView.superview !== container
        else { return }

        container.addSubview(sharedView)
        sharedView.frame = CGRect(origin: .zero, size: sharedView.bounds.size)
        onPlaced(window)
    }
}

/// Owns the app's only banner. It loads as soon as ads are allowed, before any screen asks for
/// it, and is never destroyed by navigation, so switching screens neither interrupts a load in
/// progress nor waits for a new one.
@MainActor
final class OrbitBannerController: NSObject, ObservableObject, BannerViewDelegate {
    static let shared = OrbitBannerController()

    /// `true` from the first filled ad until `stop()`.
    @Published private(set) var hasFilled = false

    let host = OrbitSharedViewHost()

    private var bannerView: BannerView?
    private var retryDelaySeconds = OrbitBannerRetryPolicy.initialDelaySeconds
    private var retryTask: Task<Void, Never>?

    private override init() {
        super.init()
        host.onPlaced = { [weak self] window in
            self?.bannerView?.rootViewController = window.rootViewController
        }
    }

    /// Loads the banner if there is none yet. Safe to call repeatedly.
    func start() {
        guard bannerView == nil,
              OrbitAds.canLoadAds,
              let root = UIApplication.shared.adWindowRootViewController
        else { return }

        let banner = BannerView(adSize: AdSizeBanner)
        banner.adUnitID = OrbitAdConfig.bannerAdUnitID
        // The window's root, not a sheet that may be gone by the time the ad is tapped.
        banner.rootViewController = root
        banner.delegate = self
        bannerView = banner
        host.sharedView = banner
        banner.load(Request())
    }

    /// Removes the banner and forgets any pending retry.
    func stop() {
        retryTask?.cancel()
        retryTask = nil
        retryDelaySeconds = OrbitBannerRetryPolicy.initialDelaySeconds
        bannerView?.delegate = nil
        bannerView = nil
        host.sharedView = nil
        if hasFilled { hasFilled = false }
    }

    func bannerViewDidReceiveAd(_ bannerView: BannerView) {
        guard bannerView === self.bannerView else { return }
        #if DEBUG
        print("OrbitAds: banner loaded (\(bannerView.adUnitID ?? "unknown"))")
        #endif

        retryTask?.cancel()
        retryTask = nil
        retryDelaySeconds = OrbitBannerRetryPolicy.initialDelaySeconds
        if !hasFilled { hasFilled = true }
    }

    func bannerView(_ bannerView: BannerView, didFailToReceiveAdWithError error: any Error) {
        guard bannerView === self.bannerView else { return }
        #if DEBUG
        print("OrbitAds: banner failed (\(bannerView.adUnitID ?? "unknown")): \(error.localizedDescription)")
        #endif

        // A failed refresh leaves the previous ad on screen, and the SDK keeps refreshing it.
        guard !hasFilled else { return }

        let delay = retryDelaySeconds
        retryDelaySeconds = OrbitBannerRetryPolicy.nextDelaySeconds(after: delay)

        retryTask?.cancel()
        retryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.bannerView?.load(Request())
        }
    }
}

/// An empty view that borrows the shared banner while it is on screen.
private final class OrbitBannerContainerView: UIView {
    override func didMoveToWindow() {
        super.didMoveToWindow()
        OrbitBannerController.shared.host.containerWindowDidChange(self)
    }
}

private struct OrbitBannerContainer: UIViewRepresentable {
    func makeUIView(context: Context) -> OrbitBannerContainerView {
        OrbitBannerContainerView()
    }

    func updateUIView(_ uiView: OrbitBannerContainerView, context: Context) {}
}

/// Bottom-of-screen slot: the fixed 320x50 banner.
private struct OrbitAdSlotView: View {
    var body: some View {
        OrbitBannerContainer()
            .frame(width: AdSizeBanner.size.width, height: AdSizeBanner.size.height)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(L10n.string("ads.label"))
            .accessibilityIdentifier("orbit.adBanner")
    }
}

private struct OrbitBannerPlacementModifier: ViewModifier {
    @EnvironmentObject private var purchases: OrbitPurchaseManager
    @ObservedObject private var experience = OrbitExperience.shared
    @ObservedObject private var banner = OrbitBannerController.shared

    /// Only while an ad is filled, so a no-fill never leaves an empty bar.
    private var isBannerVisible: Bool {
        purchases.isEntitlementCheckComplete
            && !purchases.hasRemovedAds
            && experience.hasCompletedOnboarding
            && banner.hasFilled
    }

    func body(content: Content) -> some View {
        // The condition stays inside the inset. Branching around `content` would give the screen
        // a new identity when the ad appears, rebuilding it and losing its state mid-use.
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            if isBannerVisible {
                OrbitAdSlotView()
            }
        }
    }
}

extension View {
    func orbitAdPlacement() -> some View {
        modifier(OrbitBannerPlacementModifier())
    }
}

extension UIApplication {
    /// The root controller of the app's main window, whatever is presented on top of it.
    var adWindowRootViewController: UIViewController? {
        let scenes = connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        let window = scene?.windows.first(where: { $0.isKeyWindow }) ?? scene?.windows.first
        return window?.rootViewController
    }

    var adPresentationHostViewController: UIViewController? {
        let activeWindowScene = connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }

        let root = activeWindowScene?
            .windows
            .first(where: { $0.isKeyWindow })?
            .rootViewController

        var current = root
        while let presented = current?.presentedViewController {
            current = presented
        }

        if current is UIAlertController {
            return nil
        }

        return current
    }
}
