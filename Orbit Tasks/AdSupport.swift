import AppTrackingTransparency
import SwiftUI

// MARK: - Configuration

/// Per-app values for the support prompts. `removeAdsProductID` must match the
/// non-consumable product created in App Store Connect.
enum AdSupportConfig {
    static let appName = "Orbit Tasks"
    static let removeAdsProductID = "orbit.remove_ads"
    /// True when ad removal is a subscription rather than a one-time purchase.
    static let removalIsSubscription = false
}

// MARK: - Policy

/// Decides when to offer the one-time Remove Ads purchase:
/// - once, right after someone declines ad consent (Google's consent form or
///   Apple's tracking prompt), and
/// - after that, a gentle reminder at most once every 30 days for anyone who
///   still sees ads.
/// Declining never blocks the app: it keeps working with limited,
/// non-personalized ads, and every prompt can be dismissed.
enum AdSupportPolicy {
    static let reminderInterval: TimeInterval = 30 * 24 * 60 * 60

    enum Prompt: String, Identifiable, Sendable {
        case declinedConsent
        case monthlyReminder
        var id: String { rawValue }
    }

    struct State: Equatable, Sendable {
        var installDate: Date
        var lastPromptDate: Date?
        var declineOfferShown: Bool
    }

    /// True when the person said no to ads: they turned down Apple's tracking
    /// prompt, or refused consent in Google's consent form.
    static func userDeclinedAdConsent(
        defaults: UserDefaults = .standard,
        trackingStatus: ATTrackingManager.AuthorizationStatus = ATTrackingManager.trackingAuthorizationStatus
    ) -> Bool {
        trackingStatus == .denied || declinedInConsentForm(defaults: defaults)
    }

    /// Reads the IAB TCF v2.2 values the User Messaging Platform stores in
    /// UserDefaults. Purpose 1 ("store and/or access information on a device")
    /// is the first character of `IABTCF_PurposeConsents`. When GDPR applies and
    /// the form has been answered (a TC string exists) but purpose 1 is not "1",
    /// the person declined.
    static func declinedInConsentForm(defaults: UserDefaults) -> Bool {
        guard defaults.integer(forKey: "IABTCF_gdprApplies") == 1 else { return false }
        guard let tcString = defaults.string(forKey: "IABTCF_TCString"), !tcString.isEmpty else {
            return false
        }
        let purposes = defaults.string(forKey: "IABTCF_PurposeConsents") ?? ""
        return purposes.first != "1"
    }

    /// The prompt to show now, if any.
    static func nextPrompt(
        isAdFree: Bool,
        productAvailable: Bool,
        declined: Bool,
        now: Date,
        state: State
    ) -> Prompt? {
        guard !isAdFree, productAvailable else { return nil }
        if declined && !state.declineOfferShown { return .declinedConsent }
        let anchor = state.lastPromptDate ?? state.installDate
        if now.timeIntervalSince(anchor) >= reminderInterval { return .monthlyReminder }
        return nil
    }
}

// MARK: - Coordinator

/// Holds the prompt state for the running app. Call `consentFlowDidFinish()`
/// once the consent form and tracking prompt are done; the
/// `.adSupportPrompts(...)` modifier does the rest.
@MainActor
@Observable
final class AdSupportCenter {
    static let shared = AdSupportCenter()

    var activePrompt: AdSupportPolicy.Prompt?

    private var consentResolved = false
    private var isAdFree = false
    private var productAvailable = false
    private let defaults: UserDefaults

    private enum Key {
        static let installDate = "adSupport.installDate.v1"
        static let lastPromptDate = "adSupport.lastPromptDate.v1"
        static let declineOfferShown = "adSupport.declineOfferShown.v1"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if defaults.object(forKey: Key.installDate) == nil {
            defaults.set(Date(), forKey: Key.installDate)
        }
    }

    /// Call when the consent form and tracking prompt have finished (or were
    /// not needed). Prompts never appear before this, so they cannot stack on
    /// top of a system permission dialog.
    func consentFlowDidFinish() {
        consentResolved = true
        evaluate()
    }

    /// Updated by the view modifier whenever the purchase state changes.
    func update(isAdFree: Bool, productAvailable: Bool) {
        self.isAdFree = isAdFree
        self.productAvailable = productAvailable
        if isAdFree { activePrompt = nil }
        evaluate()
    }

    /// Checks whether a prompt is due. Called on launch, on return to the
    /// foreground, and after consent changes.
    func evaluate(now: Date = .now) {
        guard consentResolved, activePrompt == nil else { return }
        let prompt = AdSupportPolicy.nextPrompt(
            isAdFree: isAdFree,
            productAvailable: productAvailable,
            declined: AdSupportPolicy.userDeclinedAdConsent(defaults: defaults),
            now: now,
            state: state
        )
        guard let prompt else { return }
        defaults.set(now, forKey: Key.lastPromptDate)
        if prompt == .declinedConsent {
            defaults.set(true, forKey: Key.declineOfferShown)
        }
        activePrompt = prompt
    }

    func dismiss() {
        activePrompt = nil
    }

    private var state: AdSupportPolicy.State {
        AdSupportPolicy.State(
            installDate: defaults.object(forKey: Key.installDate) as? Date ?? Date(),
            lastPromptDate: defaults.object(forKey: Key.lastPromptDate) as? Date,
            declineOfferShown: defaults.bool(forKey: Key.declineOfferShown)
        )
    }
}

// MARK: - Sheet

/// The dismissible "Remove Ads / support development" sheet.
struct SupportDevelopmentSheet: View {
    let prompt: AdSupportPolicy.Prompt
    let price: String?
    let isPurchasing: Bool
    let purchase: @MainActor () async -> Void
    let restore: @MainActor () async -> Void
    let dismiss: @MainActor () -> Void

    private var title: String {
        switch prompt {
        case .declinedConsent: "Prefer no ads at all?"
        case .monthlyReminder: "Enjoying \(AdSupportConfig.appName)?"
        }
    }

    private var message: String {
        let app = AdSupportConfig.appName
        let subscription = AdSupportConfig.removalIsSubscription
        switch prompt {
        case .declinedConsent:
            return subscription
                ? "No problem. \(app) stays free with basic, non-personalized ads. If you'd rather see none, an ad-free subscription removes them and helps keep the app going."
                : "No problem. \(app) stays free with basic, non-personalized ads. If you'd rather see none, a one-time purchase removes them for good and helps keep the app going."
        case .monthlyReminder:
            return subscription
                ? "\(app) is built and maintained by an independent developer. Supporting development pays for updates and new features. An ad-free subscription removes every ad."
                : "\(app) is built and maintained by an independent developer. Supporting development pays for updates and new features. A one-time purchase removes every ad."
        }
    }

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: prompt == .declinedConsent ? "hand.raised.fill" : "heart.fill")
                .font(.system(size: 44))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)

            VStack(spacing: 8) {
                Text(title)
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                Text(message)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(spacing: 12) {
                Button {
                    Task { await purchase() }
                } label: {
                    Group {
                        if isPurchasing {
                            ProgressView()
                        } else if let price {
                            Text("Remove Ads – \(price)")
                        } else {
                            Text("Remove Ads")
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(isPurchasing || price == nil)

                Button("Restore Purchase") {
                    Task { await restore() }
                }
                .disabled(isPurchasing)

                Button("Not Now", role: .cancel) {
                    dismiss()
                }
                .foregroundStyle(.secondary)
            }
        }
        .padding(24)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - Modifier

@MainActor
private struct AdSupportPromptsModifier: ViewModifier {
    let isAdFree: Bool
    let price: String?
    let isPurchasing: Bool
    let purchase: @MainActor () async -> Void
    let restore: @MainActor () async -> Void

    @Bindable private var center = AdSupportCenter.shared
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .onAppear {
                center.update(isAdFree: isAdFree, productAvailable: price != nil)
            }
            .onChange(of: isAdFree) { _, newValue in
                center.update(isAdFree: newValue, productAvailable: price != nil)
            }
            .onChange(of: price) { _, newValue in
                center.update(isAdFree: isAdFree, productAvailable: newValue != nil)
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { center.evaluate() }
            }
            .sheet(item: $center.activePrompt) { prompt in
                SupportDevelopmentSheet(
                    prompt: prompt,
                    price: price,
                    isPurchasing: isPurchasing,
                    purchase: purchase,
                    restore: restore,
                    dismiss: { center.dismiss() }
                )
            }
    }
}

@MainActor
extension View {
    /// Shows the Remove Ads offer after someone declines ad consent, then a
    /// support reminder at most every 30 days, until ads are removed.
    func adSupportPrompts(
        isAdFree: Bool,
        price: String?,
        isPurchasing: Bool = false,
        purchase: @escaping @MainActor () async -> Void,
        restore: @escaping @MainActor () async -> Void
    ) -> some View {
        modifier(AdSupportPromptsModifier(
            isAdFree: isAdFree,
            price: price,
            isPurchasing: isPurchasing,
            purchase: purchase,
            restore: restore
        ))
    }
}
