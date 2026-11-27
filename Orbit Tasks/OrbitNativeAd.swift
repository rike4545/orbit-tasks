import Combine
import SwiftUI
import UIKit
import GoogleMobileAds

/// Bottom-of-screen slot. Shows a native ad when a native ad unit is configured,
/// otherwise the adaptive banner so release builds keep their current ad behavior.
@MainActor
struct OrbitAdSlotView: View {
    var body: some View {
        if OrbitAds.nativeAdUnitID != nil {
            OrbitNativeAdSlot()
        } else {
            OrbitBannerAd()
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial)
        }
    }
}

/// Native ad drawn with the app's own card style (OrbitUI card, rounded system font,
/// inherited accent tint), labelled "Ad", and sized to its content.
struct OrbitNativeAdSlot: View {
    @StateObject private var loader = OrbitNativeAdLoader()

    var body: some View {
        Group {
            if let nativeAd = loader.nativeAd {
                OrbitNativeAdCardRepresentable(nativeAd: nativeAd)
                    .orbitCardStyle()
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.25), value: loader.nativeAd != nil)
        .onAppear { loader.loadIfNeeded() }
        .onReceive(NotificationCenter.default.publisher(for: OrbitAds.readyNotification)) { _ in
            loader.loadIfNeeded()
        }
    }
}

@MainActor
final class OrbitNativeAdLoader: NSObject, ObservableObject, NativeAdLoaderDelegate {
    @Published private(set) var nativeAd: NativeAd?

    private var nativeAdLoader: AdLoader?
    private var isLoading = false
    private var retryTask: Task<Void, Never>?

    func loadIfNeeded() {
        guard nativeAd == nil, !isLoading else { return }
        guard OrbitAds.isSDKStarted, OrbitAds.canLoadAds else { return }
        guard let adUnitID = OrbitAds.nativeAdUnitID else { return }

        isLoading = true
        let loader = AdLoader(
            adUnitID: adUnitID,
            rootViewController: UIApplication.shared.adPresentationHostViewController,
            adTypes: [.native],
            options: nil
        )
        loader.delegate = self
        nativeAdLoader = loader
        loader.load(Request())
    }

    func adLoader(_ adLoader: AdLoader, didReceive nativeAd: NativeAd) {
        isLoading = false
        self.nativeAd = nativeAd
        #if DEBUG
        print("OrbitAds: native ad loaded")
        #endif
    }

    func adLoader(_ adLoader: AdLoader, didFailToReceiveAdWithError error: any Error) {
        isLoading = false
        nativeAdLoader = nil
        #if DEBUG
        print("OrbitAds: native ad failed: \(error.localizedDescription)")
        #endif

        // Back off before retrying so a no-fill does not trigger repeated requests.
        retryTask?.cancel()
        retryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(60))
            guard !Task.isCancelled else { return }
            self?.loadIfNeeded()
        }
    }
}

private struct OrbitNativeAdCardRepresentable: UIViewRepresentable {
    let nativeAd: NativeAd

    func makeUIView(context: Context) -> OrbitNativeAdUIView {
        OrbitNativeAdUIView()
    }

    func updateUIView(_ uiView: OrbitNativeAdUIView, context: Context) {
        uiView.render(nativeAd)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: OrbitNativeAdUIView, context: Context) -> CGSize? {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 320
        return uiView.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
    }
}

/// Registered with GADNativeAdView so impressions and clicks are tracked.
final class OrbitNativeAdUIView: NativeAdView {
    private let headlineLabel = UILabel()
    private let bodyLabel = UILabel()
    private let iconImageView = UIImageView()
    private let mediaContainer = MediaView()
    private let badgeLabel = OrbitAdBadgeLabel()
    private let ctaButton = UIButton(configuration: .tinted())

    override init(frame: CGRect) {
        super.init(frame: frame)
        buildLayout()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        buildLayout()
    }

    func render(_ ad: NativeAd) {
        guard nativeAd !== ad else { return }

        headlineLabel.text = ad.headline
        bodyLabel.text = ad.body
        bodyLabel.isHidden = ad.body == nil
        iconImageView.image = ad.icon?.image
        iconImageView.isHidden = ad.icon?.image == nil
        mediaContainer.mediaContent = ad.mediaContent
        mediaContainer.isHidden = !ad.mediaContent.hasVideoContent && ad.mediaContent.mainImage == nil

        var configuration = ctaButton.configuration ?? .tinted()
        configuration.title = ad.callToAction
        ctaButton.configuration = configuration
        ctaButton.isHidden = ad.callToAction == nil

        // Assign last so the SDK sees fully populated assets.
        nativeAd = ad
    }

    private func buildLayout() {
        headlineLabel.font = Self.rounded(.headline, weight: .semibold)
        headlineLabel.textColor = .label
        headlineLabel.numberOfLines = 2
        headlineLabel.adjustsFontForContentSizeCategory = true

        bodyLabel.font = Self.rounded(.subheadline, weight: .regular)
        bodyLabel.textColor = .secondaryLabel
        bodyLabel.numberOfLines = 2
        bodyLabel.adjustsFontForContentSizeCategory = true

        iconImageView.contentMode = .scaleAspectFit
        iconImageView.layer.cornerRadius = 10
        iconImageView.layer.cornerCurve = .continuous
        iconImageView.clipsToBounds = true
        iconImageView.translatesAutoresizingMaskIntoConstraints = false

        mediaContainer.layer.cornerRadius = 10
        mediaContainer.layer.cornerCurve = .continuous
        mediaContainer.clipsToBounds = true

        badgeLabel.text = L10n.string("ads.label")
        badgeLabel.font = Self.rounded(.caption2, weight: .semibold)
        badgeLabel.textColor = .secondaryLabel
        badgeLabel.backgroundColor = .quaternarySystemFill
        badgeLabel.layer.cornerRadius = 5
        badgeLabel.layer.masksToBounds = true
        badgeLabel.setContentHuggingPriority(.required, for: .horizontal)
        badgeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        var configuration = UIButton.Configuration.tinted()
        configuration.cornerStyle = .capsule
        configuration.buttonSize = .medium
        ctaButton.configuration = configuration
        // Google's guidance: the SDK handles taps on the whole native ad view.
        ctaButton.isUserInteractionEnabled = false

        // Register the assets the SDK must know about.
        headlineView = headlineLabel
        bodyView = bodyLabel
        iconView = iconImageView
        mediaView = mediaContainer
        callToActionView = ctaButton

        let textStack = UIStackView(arrangedSubviews: [headlineLabel, bodyLabel])
        textStack.axis = .vertical
        textStack.spacing = 2

        let topRow = UIStackView(arrangedSubviews: [iconImageView, textStack, badgeLabel])
        topRow.axis = .horizontal
        topRow.alignment = .top
        topRow.spacing = 12

        let stack = UIStackView(arrangedSubviews: [topRow, mediaContainer, ctaButton])
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            iconImageView.widthAnchor.constraint(equalToConstant: 44),
            iconImageView.heightAnchor.constraint(equalToConstant: 44),
            mediaContainer.heightAnchor.constraint(equalTo: mediaContainer.widthAnchor, multiplier: 9.0 / 16.0)
        ])
    }

    private static func rounded(_ style: UIFont.TextStyle, weight: UIFont.Weight) -> UIFont {
        let base = UIFont.preferredFont(forTextStyle: style)
        let descriptor = base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor
        let weighted = descriptor.addingAttributes([
            .traits: [UIFontDescriptor.TraitKey.weight: weight.rawValue]
        ])
        return UIFont(descriptor: weighted, size: base.pointSize)
    }
}

/// Small "Ad" label with padding, so the disclosure is always visible and legible.
private final class OrbitAdBadgeLabel: UILabel {
    override func drawText(in rect: CGRect) {
        super.drawText(in: rect.insetBy(dx: 5, dy: 1))
    }

    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: size.width + 10, height: size.height + 2)
    }
}
