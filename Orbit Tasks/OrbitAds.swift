import SwiftUI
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
    static let testBannerAdUnitID = "ca-app-pub-3940256099942544/2934735716"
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
    /// to 30 seconds for a slow adapter; one that finishes late joins later requests.
    private static let adapterStartTimeout: Duration = .seconds(4)

    @MainActor private static var isPreparing = false
    @MainActor private static var hasStartedMonetization = false

    /// Posted when ad requests become possible, or when the privacy choice changes.
    static let readyNotification = Notification.Name("OrbitAds.readyForLoads")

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
                // The new choice can allow or stop ad requests, so re-check both ways.
                NotificationCenter.default.post(name: readyNotification, object: nil)
                NativeAdStore.shared.accessChanged()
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
        guard isEligible, !hasStartedMonetization, !isPreparing else { return }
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
    @MainActor
    private static func prepare() async {
        // Lets the first screen settle before any system prompt.
        try? await Task.sleep(for: .milliseconds(600))
        // Prompts need an active app; becoming active calls prepareIfNeeded() again.
        guard UIApplication.shared.applicationState == .active else { return }

        await gatherConsentIfRequired()
        await requestTrackingAuthorizationIfNeeded()

        guard canLoadAds else { return }
        await startSDK()
        hasStartedMonetization = true
        NativeAdStore.shared.preload()
        NotificationCenter.default.post(name: readyNotification, object: nil)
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

    @MainActor
    private static func gatherConsentIfRequired() async {
        #if canImport(UserMessagingPlatform)
        let parameters = RequestParameters()
        parameters.isTaggedForUnderAgeOfConsent = false

        // On failure `canRequestAds` still reflects the choice saved by an earlier launch.
        await withCheckedContinuation { continuation in
            ConsentInformation.shared.requestConsentInfoUpdate(with: parameters) { _ in
                continuation.resume()
            }
        }

        guard let root = UIApplication.shared.adPresentationHostViewController else { return }
        await withCheckedContinuation { continuation in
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

    @MainActor
    static var isSDKStarted: Bool { hasStartedMonetization }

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

struct OrbitBannerAd: View {
    /// Reports `true` once an ad has filled and `false` when a load fails.
    var onFillChange: (Bool) -> Void = { _ in }

    @State private var availableWidth: CGFloat = 0

    var body: some View {
        GeometryReader { proxy in
            Color.clear
                .onAppear { availableWidth = proxy.size.width }
                .onChange(of: proxy.size.width) { _, newWidth in
                    availableWidth = newWidth
                }
        }
        .frame(height: OrbitBannerAd.height)
        .overlay {
            if availableWidth >= AdSizeBanner.size.width {
                OrbitBannerAdRepresentable(
                    adUnitID: OrbitAdConfig.bannerAdUnitID,
                    adSize: AdSizeBanner,
                    onFillChange: onFillChange
                )
                .frame(width: AdSizeBanner.size.width, height: OrbitBannerAd.height)
            }
        }
    }

    /// The fixed standard banner height (320x50).
    static let height: CGFloat = AdSizeBanner.size.height
}

private struct OrbitBannerAdRepresentable: UIViewRepresentable {
    let adUnitID: String
    let adSize: AdSize
    let onFillChange: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> BannerView {
        let bannerView = BannerView(adSize: adSize)
        bannerView.adUnitID = adUnitID
        bannerView.rootViewController = UIApplication.shared.adPresentationHostViewController
        bannerView.delegate = context.coordinator
        context.coordinator.onFillChange = onFillChange
        context.coordinator.load(bannerView, force: true)
        return bannerView
    }

    func updateUIView(_ bannerView: BannerView, context: Context) {
        context.coordinator.onFillChange = onFillChange

        var shouldForceLoad = false

        if bannerView.adUnitID != adUnitID {
            bannerView.adUnitID = adUnitID
            shouldForceLoad = true
        }

        if bannerView.adSize.size != adSize.size {
            bannerView.adSize = adSize
            shouldForceLoad = true
        }

        if bannerView.rootViewController == nil {
            bannerView.rootViewController = UIApplication.shared.adPresentationHostViewController
        }

        context.coordinator.load(bannerView, force: shouldForceLoad)
    }

    static func dismantleUIView(_ bannerView: BannerView, coordinator: Coordinator) {
        coordinator.cancelRetry()
    }

    final class Coordinator: NSObject, BannerViewDelegate {
        var onFillChange: (Bool) -> Void = { _ in }

        private var lastRequestedSignature: String = ""
        private var retryDelaySeconds = OrbitBannerRetryPolicy.initialDelaySeconds
        private var retryTask: Task<Void, Never>?

        func load(_ bannerView: BannerView, force: Bool) {
            let signature = "\(bannerView.adUnitID ?? "")|\(bannerView.adSize.size.width)x\(bannerView.adSize.size.height)"

            // Guard against repetitive load thrash from rapid SwiftUI updates.
            if !force && signature == lastRequestedSignature {
                return
            }

            lastRequestedSignature = signature
            bannerView.load(Request())
        }

        func cancelRetry() {
            retryTask?.cancel()
            retryTask = nil
        }

        func bannerViewDidReceiveAd(_ bannerView: BannerView) {
            #if DEBUG
            print("OrbitAds: banner loaded (\(bannerView.adUnitID ?? "unknown"))")
            #endif

            cancelRetry()
            retryDelaySeconds = OrbitBannerRetryPolicy.initialDelaySeconds
            reportFill(true)
        }

        func bannerView(_ bannerView: BannerView, didFailToReceiveAdWithError error: any Error) {
            #if DEBUG
            print("OrbitAds: banner failed (\(bannerView.adUnitID ?? "unknown")): \(error.localizedDescription)")
            #endif

            // Keeps `lastRequestedSignature`, so the view update this triggers cannot
            // request again before the retry delay has passed.
            reportFill(false)

            let delay = retryDelaySeconds
            retryDelaySeconds = OrbitBannerRetryPolicy.nextDelaySeconds(after: delay)

            cancelRetry()
            retryTask = Task { @MainActor [weak self, weak bannerView] in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, let self, let bannerView else { return }
                self.load(bannerView, force: true)
            }
        }

        private func reportFill(_ filled: Bool) {
            Task { @MainActor [weak self] in
                self?.onFillChange(filled)
            }
        }
    }
}

/// Bottom-of-screen slot: the fixed 320x50 banner, shown once consent allows ad requests
/// and only while an ad is actually filled, so a no-fill never leaves an empty bar.
@MainActor
struct OrbitAdSlotView: View {
    @State private var isReady = false
    @State private var hasFilled = false

    var body: some View {
        ZStack {
            // A real, zero-height view, so `.onAppear` and `.onReceive` always run.
            Color.clear.frame(height: 0)
            if isReady {
                // Stays in the hierarchy while collapsed, so the banner can still load.
                VStack(spacing: 4) {
                    Text(L10n.string("ads.label"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    OrbitBannerAd(onFillChange: { filled in hasFilled = filled })
                }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial)
                    .frame(height: hasFilled ? nil : 0)
                    .clipped()
                    .accessibilityHidden(!hasFilled)
            }
        }
        .animation(.easeOut(duration: 0.2), value: hasFilled)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.string("ads.label"))
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: OrbitAds.readyNotification)) { _ in
            refresh()
        }
    }

    private func refresh() {
        isReady = OrbitAds.isSDKStarted && OrbitAds.canLoadAds
    }
}

private struct OrbitBannerPlacementModifier: ViewModifier {
    @EnvironmentObject private var purchases: OrbitPurchaseManager
    @StateObject private var experience = OrbitExperience.shared

    func body(content: Content) -> some View {
        if !purchases.isEntitlementCheckComplete || purchases.hasRemovedAds || !experience.canShowAds {
            content
        } else {
            content.safeAreaInset(edge: .bottom) {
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
