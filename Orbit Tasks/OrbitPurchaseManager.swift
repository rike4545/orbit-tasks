import Foundation
import StoreKit
import Combine

@MainActor
enum OrbitMonetizationKeys {
    static let adsRemovedEntitlement = "orbit.adsRemovedEntitlement"
    static var entitlementResolved = false

    static func isActiveRemoveAdsEntitlement(productID: String, revocationDate: Date?) -> Bool {
        productID == OrbitPurchaseManager.removeAdsProductID && revocationDate == nil
    }
}

/// Orbit Tasks no longer sells anything: the app is free and shows ads.
///
/// People who bought the old one-time Remove Ads purchase keep what they paid
/// for. This only reads their existing App Store entitlement (which follows
/// their Apple Account to new devices on its own); it never offers, loads or
/// sells a product.
@MainActor
final class OrbitPurchaseManager: ObservableObject {
    nonisolated static let removeAdsProductID = "orbit.remove_ads"

    @Published private(set) var hasRemovedAds: Bool
    @Published private(set) var isEntitlementCheckComplete = false

    private var updatesTask: Task<Void, Never>?

    init() {
        hasRemovedAds = UserDefaults.standard.bool(forKey: OrbitMonetizationKeys.adsRemovedEntitlement)
        OrbitInterstitialAdManager.shared.setAdsRemoved(hasRemovedAds)
        OrbitAppOpenAdManager.shared.setAdsRemoved(hasRemovedAds)
        updatesTask = observeTransactionUpdates()

        Task {
            await refreshEntitlements()
        }
    }

    deinit {
        updatesTask?.cancel()
    }

    func refreshEntitlements() async {
        var entitled = false

        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result else { continue }
            guard OrbitMonetizationKeys.isActiveRemoveAdsEntitlement(
                productID: transaction.productID,
                revocationDate: transaction.revocationDate
            ) else { continue }
            entitled = true
        }

        hasRemovedAds = entitled
        UserDefaults.standard.set(entitled, forKey: OrbitMonetizationKeys.adsRemovedEntitlement)
        isEntitlementCheckComplete = true
        OrbitMonetizationKeys.entitlementResolved = true
        OrbitInterstitialAdManager.shared.setAdsRemoved(entitled)
        OrbitAppOpenAdManager.shared.setAdsRemoved(entitled)
        OrbitAds.entitlementDidResolve()
    }

    /// Picks up refunds and family-sharing changes to an earlier purchase.
    private func observeTransactionUpdates() -> Task<Void, Never> {
        Task.detached { [weak self] in
            for await result in Transaction.updates {
                guard case .verified(let transaction) = result else { continue }
                await transaction.finish()
                await self?.refreshEntitlements()
            }
        }
    }
}
