import GoogleMobileAds
import Observation
import SwiftUI
import UIKit

/// The app's native ad unit and the rules for using it.
enum NativeAdConfig {
    static let liveUnitID = "ca-app-pub-9917450718827221/3957388738"

    /// Google's sample native unit. Debug builds always use it, so development
    /// never requests a live ad.
    static let testUnitID = "ca-app-pub-3940256099942544/3986624511"

    static var unitID: String {
        #if DEBUG
        testUnitID
        #else
        liveUnitID
        #endif
    }

    /// How many places in the app show a native ad. One ad is loaded ahead
    /// only while some of them have not been filled, so few loads go unused.
    static let slotCount = 1

    /// Whether ads may be requested and shown right now.
    @MainActor static var adsAllowed: Bool {
        OrbitAds.isSDKStarted && OrbitAds.canLoadAds
            && !UserDefaults.standard.bool(forKey: OrbitMonetizationKeys.adsRemovedEntitlement)
    }
}

/// Timing and counting rules, kept free of the ad SDK so tests can check them.
nonisolated enum NativeAdPolicy {
    /// Google expires a native ad after one hour. Ads are replaced a little sooner.
    static let maxAge: TimeInterval = 55 * 60

    static func isFresh(loadedAt: Date, now: Date = Date()) -> Bool {
        let age = now.timeIntervalSince(loadedAt)
        return age >= 0 && age < maxAge
    }

    /// Seconds to wait after consecutive failed loads: 30, 60, 120, 240, then 300.
    static func retryDelay(afterFailures failures: Int) -> TimeInterval {
        min(30 * pow(2, Double(min(max(failures - 1, 0), 4))), 300)
    }

    /// Request when a place on screen is waiting, or when no ad is held in
    /// reserve and some places have not been filled yet.
    static func shouldRequest(waiting: Int, hasReserve: Bool, filled: Int, slotCount: Int) -> Bool {
        waiting > 0 || (!hasReserve && filled < slotCount)
    }
}

/// Loads native ads before the screens that show them open.
///
/// `preload()` runs as soon as consent allows ads. A screen then calls
/// `claim(_:)` when it appears and gets the ad that is already loaded. A place
/// with no ad takes no space, so nobody sees a gap or a loading box.
@MainActor
@Observable
final class NativeAdStore: NSObject, NativeAdLoaderDelegate {
    static let shared = NativeAdStore()

    private struct LoadedAd {
        let ad: NativeAd
        let loadedAt: Date
        var isFresh: Bool { NativeAdPolicy.isFresh(loadedAt: loadedAt) }
    }

    /// Ads in use, by place. The SDK reports impressions and taps through the
    /// ad object, so it is kept here for as long as its card can show.
    private var filled: [String: LoadedAd] = [:]
    /// Changes when consent or a purchase may have changed `adsAllowed`.
    private var revision = 0

    @ObservationIgnored private var reserve: LoadedAd?
    @ObservationIgnored private var waiting: [String] = []
    @ObservationIgnored private var loader: AdLoader?
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private var expiryTask: Task<Void, Never>?
    /// Set by `preload()`, so nothing is requested before the SDK has started.
    @ObservationIgnored private var hasStarted = false

    private override init() {
        super.init()
    }

    /// Call once consent allows ads and the SDK has started. Later calls are harmless.
    func preload() {
        revision += 1
        if !hasStarted {
            hasStarted = true
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(appDidBecomeActive),
                name: UIApplication.didBecomeActiveNotification,
                object: nil
            )
        }
        update()
    }

    /// Checks `adsAllowed` again, so cards leave the screen when consent is
    /// withdrawn or ads are removed.
    func accessChanged() {
        revision += 1
        update()
    }

    /// Asks for an ad in this place. Safe to call each time a screen appears.
    func claim(_ slot: String) {
        if let current = filled[slot] {
            guard !current.isFresh else { return }
            filled[slot] = nil
        }
        if !waiting.contains(slot) { waiting.append(slot) }
        update()
    }

    /// Check this before showing a card.
    func isReady(_ slot: String) -> Bool {
        ad(for: slot) != nil
    }

    fileprivate func ad(for slot: String) -> NativeAd? {
        _ = revision
        guard NativeAdConfig.adsAllowed else { return nil }
        return filled[slot]?.ad
    }

    @objc private func appDidBecomeActive() {
        update()
    }

    /// Hands out the ad in reserve, then requests another if one is needed.
    private func update() {
        guard hasStarted, NativeAdConfig.adsAllowed else { return }
        if let held = reserve {
            if !held.isFresh {
                reserve = nil
            } else if !waiting.isEmpty {
                filled[waiting.removeFirst()] = held
                reserve = nil
            }
        }
        guard loader == nil, retryTask == nil,
              UIApplication.shared.applicationState != .background,
              NativeAdPolicy.shouldRequest(
                  waiting: waiting.count,
                  hasReserve: reserve != nil,
                  filled: filled.count,
                  slotCount: NativeAdConfig.slotCount
              ) else { return }
        load()
    }

    private func load() {
        let choices = NativeAdViewAdOptions()
        choices.preferredAdChoicesPosition = .topRightCorner
        // No view controller: the SDK presents from the ad view's own window.
        let loader = AdLoader(
            adUnitID: NativeAdConfig.unitID,
            rootViewController: nil,
            adTypes: [.native],
            options: [choices]
        )
        loader.delegate = self
        self.loader = loader
        loader.load(Request())
    }

    func adLoader(_ adLoader: AdLoader, didReceive nativeAd: NativeAd) {
        loader = nil
        failures = 0
        reserve = LoadedAd(ad: nativeAd, loadedAt: Date())
        expiryTask?.cancel()
        expiryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(NativeAdPolicy.maxAge))
            guard !Task.isCancelled else { return }
            self?.update()
        }
        update()
    }

    func adLoader(_ adLoader: AdLoader, didFailToReceiveAdWithError error: any Error) {
        #if DEBUG
        print("Native ad failed to load: \(error.localizedDescription)")
        #endif
        loader = nil
        failures += 1
        let delay = NativeAdPolicy.retryDelay(afterFailures: failures)
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            self?.retryTask = nil
            self?.update()
        }
    }
}

extension View {
    /// Claims a native ad for `slot` when this screen appears. Put it on the
    /// screen, not on the card: a card with no ad is not in the view tree.
    func claimsNativeAd(_ slot: String, when isWanted: Bool = true) -> some View {
        onAppear {
            if isWanted { NativeAdStore.shared.claim(slot) }
        }
        .onChange(of: isWanted) { _, nowWanted in
            if nowWanted { NativeAdStore.shared.claim(slot) }
        }
    }
}

/// A native ad drawn as a card. Shows nothing until its ad has loaded.
struct NativeAdCard: View {
    let slot: String
    /// False when the caller already draws a card around the ad.
    var drawsBackground = true

    var body: some View {
        if let ad = NativeAdStore.shared.ad(for: slot) {
            NativeAdRepresentable(nativeAd: ad)
                .frame(maxWidth: .infinity)
                .padding(drawsBackground ? 16 : 0)
                .background {
                    if drawsBackground {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color(.secondarySystemGroupedBackground))
                            .strokeBorder(Color(.separator), lineWidth: 0.5)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(L10n.string("ads.label"))
        }
    }
}

/// The UIKit view the SDK needs. It measures impressions and handles taps
/// through the views registered here, so the ad cannot be drawn in SwiftUI.
private struct NativeAdRepresentable: UIViewRepresentable {
    let nativeAd: NativeAd

    func makeUIView(context: Context) -> NativeAdView {
        let adView = NativeAdView()

        // AdMob requires the badge. It sits top left, clear of AdChoices top right.
        let badge = NativeAdBadge()
        badge.text = "Ad"
        badge.font = .preferredFont(forTextStyle: .caption2)
        badge.adjustsFontForContentSizeCategory = true
        badge.textColor = .label
        badge.backgroundColor = .tertiarySystemFill
        badge.layer.cornerRadius = 4
        badge.layer.masksToBounds = true
        badge.setContentHuggingPriority(.required, for: .horizontal)
        badge.setContentCompressionResistancePriority(.required, for: .horizontal)

        let advertiser = UILabel()
        advertiser.font = .preferredFont(forTextStyle: .caption1)
        advertiser.adjustsFontForContentSizeCategory = true
        advertiser.textColor = .secondaryLabel

        // The trailing space keeps text out from under the AdChoices icon.
        let choicesSpace = UIView()
        choicesSpace.widthAnchor.constraint(equalToConstant: 24).isActive = true
        let labelRow = UIStackView(arrangedSubviews: [badge, advertiser, UIView(), choicesSpace])
        labelRow.spacing = 8
        labelRow.alignment = .center

        let icon = UIImageView()
        icon.contentMode = .scaleAspectFit
        icon.clipsToBounds = true
        icon.layer.cornerRadius = 8
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 40),
            icon.heightAnchor.constraint(equalToConstant: 40)
        ])

        let headline = UILabel()
        headline.font = .preferredFont(forTextStyle: .headline)
        headline.adjustsFontForContentSizeCategory = true
        headline.numberOfLines = 2

        let titleRow = UIStackView(arrangedSubviews: [icon, headline])
        titleRow.spacing = 10
        titleRow.alignment = .center

        // At least 120 points, the smallest size AdMob allows for video, and at
        // most 200, so a tall picture cannot fill the screen.
        let media = MediaView()
        media.contentMode = .scaleAspectFit
        media.clipsToBounds = true
        media.layer.cornerRadius = 10
        NSLayoutConstraint.activate([
            media.heightAnchor.constraint(greaterThanOrEqualToConstant: 120),
            media.heightAnchor.constraint(lessThanOrEqualToConstant: 200)
        ])

        let body = UILabel()
        body.font = .preferredFont(forTextStyle: .subheadline)
        body.adjustsFontForContentSizeCategory = true
        body.textColor = .secondaryLabel
        body.numberOfLines = 3

        var buttonStyle = UIButton.Configuration.filled()
        buttonStyle.baseBackgroundColor = .label
        buttonStyle.baseForegroundColor = .systemBackground
        buttonStyle.cornerStyle = .medium
        buttonStyle.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16)
        buttonStyle.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = UIFont.preferredFont(forTextStyle: .headline)
            return outgoing
        }
        let callToAction = UIButton(configuration: buttonStyle)
        // The SDK handles the tap. A button that also took it would lose the click.
        callToAction.isUserInteractionEnabled = false

        let stack = UIStackView(arrangedSubviews: [labelRow, titleRow, media, body, callToAction])
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        adView.addSubview(stack)
        // One point clear of the edges. The SDK checks that every part lies inside
        // the ad view, and rounding can put a part on the edge just outside it.
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: adView.topAnchor, constant: 1),
            stack.leadingAnchor.constraint(equalTo: adView.leadingAnchor, constant: 1),
            stack.trailingAnchor.constraint(equalTo: adView.trailingAnchor, constant: -1),
            stack.bottomAnchor.constraint(equalTo: adView.bottomAnchor, constant: -1)
        ])

        adView.headlineView = headline
        adView.advertiserView = advertiser
        adView.iconView = icon
        adView.mediaView = media
        adView.bodyView = body
        adView.callToActionView = callToAction
        return adView
    }

    func updateUIView(_ adView: NativeAdView, context: Context) {
        guard adView.nativeAd !== nativeAd else { return }

        // Only the headline and media are certain to be there.
        (adView.headlineView as? UILabel)?.text = nativeAd.headline

        (adView.advertiserView as? UILabel)?.text = nativeAd.advertiser
        adView.advertiserView?.isHidden = nativeAd.advertiser?.isEmpty ?? true

        (adView.bodyView as? UILabel)?.text = nativeAd.body
        adView.bodyView?.isHidden = nativeAd.body?.isEmpty ?? true

        (adView.iconView as? UIImageView)?.image = nativeAd.icon?.image
        adView.iconView?.isHidden = nativeAd.icon?.image == nil

        (adView.callToActionView as? UIButton)?.configuration?.title = nativeAd.callToAction
        adView.callToActionView?.isHidden = nativeAd.callToAction?.isEmpty ?? true

        if let media = adView.mediaView {
            media.mediaContent = nativeAd.mediaContent
            context.coordinator.mediaRatio?.isActive = false
            let ratio = nativeAd.mediaContent.aspectRatio
            let constraint = media.heightAnchor.constraint(
                equalTo: media.widthAnchor,
                multiplier: ratio > 0 ? 1 / ratio : 9.0 / 16.0
            )
            // Gives way to the 120 and 200 point limits.
            constraint.priority = .defaultHigh
            constraint.isActive = true
            context.coordinator.mediaRatio = constraint
        }

        // Last: the SDK reads the registered views when the ad is set.
        adView.nativeAd = nativeAd
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: NativeAdView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width.isFinite else { return nil }
        let fitted = uiView.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        return CGSize(width: width, height: fitted.height)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    final class Coordinator {
        var mediaRatio: NSLayoutConstraint?
    }
}

/// A label with space around its text.
private final class NativeAdBadge: UILabel {
    private let insets = UIEdgeInsets(top: 2, left: 6, bottom: 2, right: 6)

    override func drawText(in rect: CGRect) {
        super.drawText(in: rect.inset(by: insets))
    }

    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(
            width: size.width + insets.left + insets.right,
            height: size.height + insets.top + insets.bottom
        )
    }
}
