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
    static let disableInterstitialsKey = "orbit.ads.disableInterstitials"
    static let disableAppOpenAdsKey = "orbit.ads.disableAppOpen"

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

    static var disableInterstitialsForDebug: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: disableInterstitialsKey)
        #else
        false
        #endif
    }

    static func setDisableInterstitialsForDebug(_ disabled: Bool) {
        UserDefaults.standard.set(disabled, forKey: disableInterstitialsKey)
    }

    static var disableAppOpenAdsForDebug: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: disableAppOpenAdsKey)
        #else
        false
        #endif
    }

    static func setDisableAppOpenAdsForDebug(_ disabled: Bool) {
        UserDefaults.standard.set(disabled, forKey: disableAppOpenAdsKey)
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
    static let productionInterstitialAdUnitID = "ca-app-pub-9917450718827221/5631676873"
#if DEBUG
    static let testInterstitialAdUnitID = "ca-app-pub-3940256099942544/4411468910"
#endif
    static let productionAppOpenAdUnitID = "ca-app-pub-9917450718827221/1884003552"
#if DEBUG
    static let testAppOpenAdUnitID = "ca-app-pub-3940256099942544/5575463023"
#endif

    /// AdMob "Native1345" (Native advanced). While this is nil, release builds keep the banner.
    static let productionNativeAdUnitID: String? = "ca-app-pub-9917450718827221/1757178955"
#if DEBUG
    static let testNativeAdUnitID = "ca-app-pub-3940256099942544/3986624511"
#endif

    static var nativeAdUnitID: String? {
        #if DEBUG
        OrbitAdRuntimeOptions.useTestAds ? testNativeAdUnitID : productionNativeAdUnitID
        #else
        productionNativeAdUnitID
        #endif
    }

    static var bannerAdUnitID: String {
        #if DEBUG
        OrbitAdRuntimeOptions.useTestAds ? testBannerAdUnitID : productionBannerAdUnitID
        #else
        productionBannerAdUnitID
        #endif
    }

    static var interstitialAdUnitID: String {
        #if DEBUG
        OrbitAdRuntimeOptions.useTestAds ? testInterstitialAdUnitID : productionInterstitialAdUnitID
        #else
        productionInterstitialAdUnitID
        #endif
    }

    static var appOpenAdUnitID: String {
        #if DEBUG
        OrbitAdRuntimeOptions.useTestAds ? testAppOpenAdUnitID : productionAppOpenAdUnitID
        #else
        productionAppOpenAdUnitID
        #endif
    }
}

enum OrbitAds {
    @MainActor private static var hasStartedMonetization = false
    @MainActor private static var isStartingMonetization = false
    @MainActor private static var isResolvingConsent = false

    /// Posted when ad requests become possible (consent resolved, SDK started).
    static let readyNotification = Notification.Name("OrbitAds.readyForLoads")

    /// Set once UMP consent and the ATT prompt have been resolved for this launch.
    @MainActor
    private(set) static var hasResolvedConsent = false

    /// Ads may be requested only after consent is resolved and the consent SDK allows it.
    @MainActor
    static var canLoadAds: Bool {
        guard hasResolvedConsent else { return false }
        #if canImport(UserMessagingPlatform)
        return ConsentInformation.shared.canRequestAds
        #else
        return true
        #endif
    }

    @MainActor
    static var nativeAdUnitID: String? { OrbitAdConfig.nativeAdUnitID }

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
        ConsentForm.presentPrivacyOptionsForm(from: root) { _ in }
        #endif
    }

    /// Gathers consent (UMP), then asks for tracking permission (ATT), then starts the ad managers.
    /// Runs only after onboarding so system prompts never cover the first-run experience.
    @MainActor
    static func resolveConsentAndTrackingIfNeeded() async {
        guard !hasResolvedConsent, !isResolvingConsent else { return }
        guard OrbitExperience.shared.hasCompletedOnboarding else { return }
        isResolvingConsent = true
        defer { isResolvingConsent = false }

        await gatherConsentIfRequired()
        await requestTrackingAuthorizationIfNeeded()

        hasResolvedConsent = true
        startAdManagersIfAllowed()
        // Consent is settled: the Remove Ads offer and 30-day reminder may run.
        AdSupportCenter.shared.consentFlowDidFinish()
    }

    @MainActor
    private static func gatherConsentIfRequired() async {
        #if canImport(UserMessagingPlatform)
        let parameters = RequestParameters()
        parameters.isTaggedForUnderAgeOfConsent = false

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
    static var interstitialAdUnitID: String { OrbitAdConfig.interstitialAdUnitID }
    static var appOpenAdUnitID: String { OrbitAdConfig.appOpenAdUnitID }
    #endif

    static func configureSDKForLaunch() {
        #if DEBUG
        if OrbitAdRuntimeOptions.useTestAds {
            MobileAds.shared.requestConfiguration.testDeviceIdentifiers = ["SIMULATOR"]
        }
        print("OrbitAds: launch mode = \(OrbitAdRuntimeOptions.useTestAds ? "test" : "production")")
        #endif
    }

    @MainActor
    static func startMonetizationAfterLaunchIfNeeded() async {
        guard !hasStartedMonetization, !isStartingMonetization else { return }
        isStartingMonetization = true

        try? await Task.sleep(for: .milliseconds(600))
        guard !Task.isCancelled else {
            isStartingMonetization = false
            return
        }

        _ = await MobileAds.shared.start()
        isStartingMonetization = false
        hasStartedMonetization = true
        startAdManagersIfAllowed()
    }

    @MainActor
    static func entitlementDidResolve() {
        // Entitlements may finish loading before or after the Mobile Ads SDK starts.
        // Re-attempt startup so a late StoreKit response cannot leave ads permanently idle.
        if hasStartedMonetization {
            startAdManagersIfAllowed()
        } else {
            Task { @MainActor in
                await startMonetizationAfterLaunchIfNeeded()
            }
        }
    }

    @MainActor
    private static func startAdManagersIfAllowed() {
        guard hasResolvedConsent else {
            Task { @MainActor in await resolveConsentAndTrackingIfNeeded() }
            return
        }
        OrbitInterstitialAdManager.shared.start()
        OrbitAppOpenAdManager.shared.start()
        NotificationCenter.default.post(name: readyNotification, object: nil)
    }

    @MainActor
    static func onboardingDidComplete() {
        // Consent and tracking prompts run now that onboarding is finished, then ads start.
        Task { @MainActor in
            await resolveConsentAndTrackingIfNeeded()
            startAdManagersIfAllowed()
        }
    }

    #if DEBUG
    @MainActor
    static func setUseTestAds(_ enabled: Bool) {
        OrbitAdRuntimeOptions.setUseTestAds(enabled)
        OrbitInterstitialAdManager.shared.adConfigurationDidChange()
        OrbitAppOpenAdManager.shared.adConfigurationDidChange()
    }

    @MainActor
    static var disableInterstitialsForDebug: Bool {
        OrbitAdRuntimeOptions.disableInterstitialsForDebug
    }

    @MainActor
    static func setDisableInterstitialsForDebug(_ disabled: Bool) {
        OrbitAdRuntimeOptions.setDisableInterstitialsForDebug(disabled)
        OrbitInterstitialAdManager.shared.adConfigurationDidChange()
    }

    @MainActor
    static var disableAppOpenAdsForDebug: Bool {
        OrbitAdRuntimeOptions.disableAppOpenAdsForDebug
    }

    @MainActor
    static func setDisableAppOpenAdsForDebug(_ disabled: Bool) {
        OrbitAdRuntimeOptions.setDisableAppOpenAdsForDebug(disabled)
        OrbitAppOpenAdManager.shared.adConfigurationDidChange()
    }

    @MainActor
    static func preloadInterstitialForDebug() -> String {
        OrbitInterstitialAdManager.shared.preloadForTesting()
        return "Requested interstitial preload."
    }

    @MainActor
    static func presentInterstitialForDebug() -> String {
        OrbitInterstitialAdManager.shared.presentForTesting()
    }

    @MainActor
    static func preloadAppOpenForDebug() -> String {
        OrbitAppOpenAdManager.shared.preloadForTesting()
        return "Requested app open preload."
    }

    @MainActor
    static func presentAppOpenForDebug() -> String {
        OrbitAppOpenAdManager.shared.presentForTesting()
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

struct OrbitBannerAd: View {
    @State private var availableWidth: CGFloat = 0

    var body: some View {
        GeometryReader { proxy in
            Color.clear
                .onAppear { availableWidth = proxy.size.width }
                .onChange(of: proxy.size.width) { _, newWidth in
                    availableWidth = newWidth
                }
        }
        .frame(height: bannerHeight)
        .overlay {
            if availableWidth >= 320 {
                OrbitBannerAdRepresentable(
                    adUnitID: OrbitAdConfig.bannerAdUnitID,
                    adSize: currentOrientationAnchoredAdaptiveBanner(width: availableWidth)
                )
                .frame(width: availableWidth, height: bannerHeight)
            }
        }
    }

    private var bannerHeight: CGFloat {
        max(currentOrientationAnchoredAdaptiveBanner(width: max(availableWidth, 320)).size.height, 50)
    }
}

private struct OrbitBannerAdRepresentable: UIViewRepresentable {
    let adUnitID: String
    let adSize: AdSize

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> BannerView {
        let bannerView = BannerView(adSize: adSize)
        bannerView.adUnitID = adUnitID
        bannerView.rootViewController = UIApplication.shared.adPresentationHostViewController
        bannerView.delegate = context.coordinator
        context.coordinator.load(bannerView, force: true)
        return bannerView
    }

    func updateUIView(_ bannerView: BannerView, context: Context) {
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

    final class Coordinator: NSObject, BannerViewDelegate {
        private var lastRequestedSignature: String = ""
        private var lastLoadAt = Date.distantPast

        func load(_ bannerView: BannerView, force: Bool) {
            let signature = "\(bannerView.adUnitID ?? "")|\(bannerView.adSize.size.width)x\(bannerView.adSize.size.height)"
            let now = Date()

            // Guard against repetitive load thrash from rapid SwiftUI updates.
            if !force && signature == lastRequestedSignature {
                return
            }

            lastRequestedSignature = signature
            lastLoadAt = now
            bannerView.load(Request())
        }

        func bannerViewDidReceiveAd(_ bannerView: BannerView) {
            #if DEBUG
            print("OrbitAds: banner loaded (\(bannerView.adUnitID ?? "unknown"))")
            #endif
        }

        func bannerView(_ bannerView: BannerView, didFailToReceiveAdWithError error: any Error) {
            #if DEBUG
            print("OrbitAds: banner failed (\(bannerView.adUnitID ?? "unknown")): \(error.localizedDescription)")
            #endif

            lastRequestedSignature = ""
            Task { @MainActor [weak self, weak bannerView] in
                try? await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled, let self, let bannerView else { return }
                self.load(bannerView, force: false)
            }
        }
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

@MainActor
final class OrbitInterstitialAdManager: NSObject, FullScreenContentDelegate {
    static let shared = OrbitInterstitialAdManager()

    private var interstitialAd: InterstitialAd?
    private var isLoadingInterstitial = false
    private var isPresentingInterstitial = false
    private var taskCompletionsSinceLastInterstitial = 0
    private var lastInterstitialShownAt: Date?
    private var adsRemoved = UserDefaults.standard.bool(forKey: OrbitMonetizationKeys.adsRemovedEntitlement)

    private var sessionInterstitialImpressions = 0
    private let sessionInterstitialImpressionCap = 6

    private var consecutiveLoadFailures = 0
    private var nextLoadAllowedAt = Date.distantPast
    private var retryLoadTask: Task<Void, Never>?

    private let minCompletionsBeforeShow = 6
    private let minTimeAfterLaunch: TimeInterval = 90
    private let minIntervalBetweenShows: TimeInterval = 150
    private let maxLoadRetryDelay: TimeInterval = 180

    private override init() {
        super.init()
    }

    var isPresentingAd: Bool {
        isPresentingInterstitial
    }

    func start() {
        guard OrbitAds.isSDKStarted, OrbitMonetizationKeys.entitlementResolved, !adsRemoved else { return }
        loadInterstitialIfNeeded()
    }

    func recordTaskCompletionEvent() {
        guard OrbitMonetizationKeys.entitlementResolved, !adsRemoved else { return }
        taskCompletionsSinceLastInterstitial += 1
        presentIfEligible()
    }

    func setAdsRemoved(_ removed: Bool) {
        adsRemoved = removed
        if removed {
            clearInterstitialState(resetPacing: true)
        } else if OrbitMonetizationKeys.entitlementResolved {
            loadInterstitialIfNeeded(force: true)
        }
    }

    func adConfigurationDidChange() {
        clearInterstitialState(resetPacing: false)
        if OrbitMonetizationKeys.entitlementResolved && !adsRemoved {
            loadInterstitialIfNeeded(force: true)
        }
    }

    #if DEBUG
    func preloadForTesting() {
        guard OrbitMonetizationKeys.entitlementResolved, !adsRemoved else { return }
        loadInterstitialIfNeeded(force: true)
    }
    #endif

    #if DEBUG
    func presentForTesting() -> String {
        guard OrbitMonetizationKeys.entitlementResolved else {
            return "Purchase status is still being checked."
        }
        guard !adsRemoved else {
            return "Ads are removed for this account."
        }

        #if DEBUG
        if OrbitAdRuntimeOptions.disableInterstitialsForDebug {
            return "Interstitials are disabled in debug controls."
        }
        #endif

        guard UIApplication.shared.applicationState == .active else {
            return "App must be active to present an interstitial."
        }

        guard let presenter = UIApplication.shared.adPresentationHostViewController else {
            return "No presenter available right now."
        }

        guard let interstitialAd else {
            loadInterstitialIfNeeded(force: true)
            return "Interstitial not ready yet. Triggered preload."
        }

        interstitialAd.present(from: presenter)
        return "Presented interstitial."
    }
    #endif

    private func presentIfEligible() {
        guard OrbitMonetizationKeys.entitlementResolved, !adsRemoved else { return }

        #if DEBUG
        if OrbitAdRuntimeOptions.disableInterstitialsForDebug {
            return
        }
        #endif

        guard UIApplication.shared.applicationState == .active else {
            loadInterstitialIfNeeded()
            return
        }

        guard !isPresentingInterstitial else {
            return
        }

        guard sessionInterstitialImpressions < sessionInterstitialImpressionCap else {
            return
        }

        let now = Date()
        let experience = OrbitExperience.shared

        guard experience.canShowAds else {
            loadInterstitialIfNeeded()
            return
        }

        guard experience.secondsSinceLaunch >= minTimeAfterLaunch else {
            loadInterstitialIfNeeded()
            return
        }

        guard taskCompletionsSinceLastInterstitial >= minCompletionsBeforeShow else {
            loadInterstitialIfNeeded()
            return
        }

        if let lastInterstitialShownAt,
           now.timeIntervalSince(lastInterstitialShownAt) < minIntervalBetweenShows {
            loadInterstitialIfNeeded()
            return
        }

        guard let interstitialAd else {
            loadInterstitialIfNeeded()
            return
        }

        guard let presenter = UIApplication.shared.adPresentationHostViewController else {
            loadInterstitialIfNeeded()
            return
        }

        interstitialAd.present(from: presenter)
    }

    private func loadInterstitialIfNeeded(force: Bool = false) {
        guard OrbitAds.isSDKStarted, OrbitMonetizationKeys.entitlementResolved, !adsRemoved else { return }
        guard OrbitAds.canLoadAds else { return }
        guard OrbitExperience.shared.hasCompletedOnboarding else { return }
        guard !isLoadingInterstitial else { return }
        guard interstitialAd == nil else { return }

        let now = Date()
        if !force && now < nextLoadAllowedAt {
            scheduleRetryLoad(after: nextLoadAllowedAt.timeIntervalSince(now))
            return
        }

        isLoadingInterstitial = true

        Task { @MainActor [weak self] in
            guard let self else { return }

            do {
                let ad = try await InterstitialAd.load(
                    with: OrbitAdConfig.interstitialAdUnitID,
                    request: Request()
                )

                self.isLoadingInterstitial = false
                self.retryLoadTask?.cancel()
                self.retryLoadTask = nil
                self.consecutiveLoadFailures = 0
                self.nextLoadAllowedAt = .distantPast

                self.interstitialAd = ad
                self.interstitialAd?.fullScreenContentDelegate = self

                #if DEBUG
                print("OrbitAds: interstitial loaded (\(OrbitAdConfig.interstitialAdUnitID))")
                #endif
            } catch {
                self.isLoadingInterstitial = false
                self.consecutiveLoadFailures += 1
                let delay = min(pow(2, Double(self.consecutiveLoadFailures)) * 2, self.maxLoadRetryDelay)
                self.nextLoadAllowedAt = Date().addingTimeInterval(delay)
                self.scheduleRetryLoad(after: delay)

                #if DEBUG
                print("OrbitAds: interstitial failed (attempt \(self.consecutiveLoadFailures)): \(error.localizedDescription)")
                #endif
            }
        }
    }

    private func scheduleRetryLoad(after delay: TimeInterval) {
        retryLoadTask?.cancel()

        let safeDelay = max(1, delay)
        retryLoadTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(safeDelay))
            guard !Task.isCancelled else { return }
            self.loadInterstitialIfNeeded()
        }
    }

    private func clearInterstitialState(resetPacing: Bool) {
        retryLoadTask?.cancel()
        retryLoadTask = nil

        interstitialAd = nil
        isLoadingInterstitial = false
        isPresentingInterstitial = false
        consecutiveLoadFailures = 0
        nextLoadAllowedAt = .distantPast

        if resetPacing {
            taskCompletionsSinceLastInterstitial = 0
            lastInterstitialShownAt = nil
            sessionInterstitialImpressions = 0
        }
    }

    // MARK: - FullScreenContentDelegate

    func adWillPresentFullScreenContent(_ ad: any FullScreenPresentingAd) {
        isPresentingInterstitial = true
        lastInterstitialShownAt = Date()
    }

    func adDidRecordImpression(_ ad: any FullScreenPresentingAd) {
        sessionInterstitialImpressions += 1
        taskCompletionsSinceLastInterstitial = 0
    }

    func ad(_ ad: any FullScreenPresentingAd, didFailToPresentFullScreenContentWithError error: any Error) {
        #if DEBUG
        print("OrbitAds: interstitial failed to present: \(error.localizedDescription)")
        #endif

        isPresentingInterstitial = false
        interstitialAd = nil
        loadInterstitialIfNeeded(force: true)
    }

    func adDidDismissFullScreenContent(_ ad: any FullScreenPresentingAd) {
        isPresentingInterstitial = false
        interstitialAd = nil
        loadInterstitialIfNeeded()
    }
}

@MainActor
final class OrbitAppOpenAdManager: NSObject, FullScreenContentDelegate {
    static let shared = OrbitAppOpenAdManager()

    private var appOpenAd: AppOpenAd?
    private var isLoadingAppOpen = false
    private var isPresentingAppOpen = false
    private var adsRemoved = UserDefaults.standard.bool(forKey: OrbitMonetizationKeys.adsRemovedEntitlement)
    private var loadDate: Date?
    private var lastShownAt: Date?
    private var didEnterBackgroundAt: Date?
    private var hasBackgroundedOnce = false

    private let adMaxAge: TimeInterval = 4 * 60 * 60
    private let minIntervalBetweenShows: TimeInterval = 180

    private override init() {
        super.init()
    }

    func start() {
        guard OrbitAds.isSDKStarted, OrbitMonetizationKeys.entitlementResolved, !adsRemoved else { return }
        loadAppOpenIfNeeded(force: true)
    }

    func setAdsRemoved(_ removed: Bool) {
        adsRemoved = removed
        if removed {
            clearState()
        } else if OrbitMonetizationKeys.entitlementResolved {
            loadAppOpenIfNeeded(force: true)
        }
    }

    func adConfigurationDidChange() {
        clearState()
        if OrbitMonetizationKeys.entitlementResolved && !adsRemoved {
            loadAppOpenIfNeeded(force: true)
        }
    }

    func sceneDidEnterBackground() {
        hasBackgroundedOnce = true
        didEnterBackgroundAt = Date()
    }

    func sceneDidBecomeActive() {
        guard OrbitMonetizationKeys.entitlementResolved, !adsRemoved else { return }
        guard hasBackgroundedOnce else {
            loadAppOpenIfNeeded()
            return
        }
        presentIfEligible()
    }

    #if DEBUG
    func preloadForTesting() {
        guard OrbitMonetizationKeys.entitlementResolved, !adsRemoved else { return }
        loadAppOpenIfNeeded(force: true)
    }
    #endif

    #if DEBUG
    func presentForTesting() -> String {
        guard OrbitMonetizationKeys.entitlementResolved else {
            return "Purchase status is still being checked."
        }
        guard !adsRemoved else {
            return "Ads are removed for this account."
        }

        #if DEBUG
        if OrbitAdRuntimeOptions.disableAppOpenAdsForDebug {
            return "App open ads are disabled in debug controls."
        }
        #endif

        guard UIApplication.shared.applicationState == .active else {
            return "App must be active to present an app open ad."
        }

        guard !OrbitInterstitialAdManager.shared.isPresentingAd else {
            return "Interstitial currently active; try again shortly."
        }

        guard let presenter = UIApplication.shared.adPresentationHostViewController else {
            return "No presenter available right now."
        }

        guard let appOpenAd else {
            loadAppOpenIfNeeded(force: true)
            return "App open ad not ready yet. Triggered preload."
        }

        appOpenAd.present(from: presenter)
        return "Presented app open ad."
    }
    #endif

    private func presentIfEligible() {
        guard OrbitMonetizationKeys.entitlementResolved, !adsRemoved else { return }

        #if DEBUG
        if OrbitAdRuntimeOptions.disableAppOpenAdsForDebug {
            return
        }
        #endif

        let experience = OrbitExperience.shared

        guard UIApplication.shared.applicationState == .active else {
            loadAppOpenIfNeeded()
            return
        }

        guard experience.canShowAppOpenAds else {
            loadAppOpenIfNeeded()
            return
        }

        guard !isPresentingAppOpen else { return }
        guard !OrbitInterstitialAdManager.shared.isPresentingAd else { return }

        if let backgroundedAt = didEnterBackgroundAt,
           Date().timeIntervalSince(backgroundedAt) < 5 {
            // Skip noisy foreground flaps.
            loadAppOpenIfNeeded()
            return
        }

        if let lastShownAt,
           Date().timeIntervalSince(lastShownAt) < minIntervalBetweenShows {
            loadAppOpenIfNeeded()
            return
        }

        guard let presenter = UIApplication.shared.adPresentationHostViewController else {
            loadAppOpenIfNeeded()
            return
        }

        guard let appOpenAd else {
            loadAppOpenIfNeeded()
            return
        }

        if isAppOpenExpired {
            self.appOpenAd = nil
            loadAppOpenIfNeeded(force: true)
            return
        }

        appOpenAd.present(from: presenter)
    }

    private var isAppOpenExpired: Bool {
        guard let loadDate else { return true }
        return Date().timeIntervalSince(loadDate) >= adMaxAge
    }

    private func loadAppOpenIfNeeded(force: Bool = false) {
        guard OrbitAds.isSDKStarted, OrbitMonetizationKeys.entitlementResolved, !adsRemoved else { return }
        guard OrbitAds.canLoadAds else { return }
        guard OrbitExperience.shared.hasCompletedOnboarding else { return }
        guard !isLoadingAppOpen else { return }
        if !force, appOpenAd != nil, !isAppOpenExpired { return }

        if isAppOpenExpired {
            appOpenAd = nil
        }

        isLoadingAppOpen = true
        Task { @MainActor [weak self] in
            guard let self else { return }

            do {
                let ad = try await AppOpenAd.load(
                    with: OrbitAdConfig.appOpenAdUnitID,
                    request: Request()
                )

                self.isLoadingAppOpen = false
                self.appOpenAd = ad
                self.loadDate = Date()
                self.appOpenAd?.fullScreenContentDelegate = self

                #if DEBUG
                print("OrbitAds: app open loaded (\(OrbitAdConfig.appOpenAdUnitID))")
                #endif
            } catch {
                self.isLoadingAppOpen = false

                #if DEBUG
                print("OrbitAds: app open failed: \(error.localizedDescription)")
                #endif
            }
        }
    }

    private func clearState() {
        appOpenAd = nil
        isLoadingAppOpen = false
        isPresentingAppOpen = false
        loadDate = nil
        lastShownAt = nil
    }

    func adWillPresentFullScreenContent(_ ad: any FullScreenPresentingAd) {
        isPresentingAppOpen = true
        lastShownAt = Date()
    }

    func ad(_ ad: any FullScreenPresentingAd, didFailToPresentFullScreenContentWithError error: any Error) {
        #if DEBUG
        print("OrbitAds: app open failed to present: \(error.localizedDescription)")
        #endif
        isPresentingAppOpen = false
        appOpenAd = nil
        loadDate = nil
        loadAppOpenIfNeeded(force: true)
    }

    func adDidDismissFullScreenContent(_ ad: any FullScreenPresentingAd) {
        isPresentingAppOpen = false
        appOpenAd = nil
        loadDate = nil
        loadAppOpenIfNeeded(force: true)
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
