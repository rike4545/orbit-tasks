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

@MainActor
final class OrbitPurchaseManager: ObservableObject {
    nonisolated static let removeAdsProductID = "orbit.remove_ads"

    @Published private(set) var removeAdsProduct: Product?
    @Published private(set) var hasRemovedAds: Bool
    @Published private(set) var isLoadingProducts = false
    @Published private(set) var isPurchasing = false
    @Published private(set) var isRestoringPurchases = false
    @Published private(set) var isEntitlementCheckComplete = false
    @Published var statusMessage: String?

    private var updatesTask: Task<Void, Never>?

    init() {
        hasRemovedAds = UserDefaults.standard.bool(forKey: OrbitMonetizationKeys.adsRemovedEntitlement)
        OrbitInterstitialAdManager.shared.setAdsRemoved(hasRemovedAds)
        OrbitAppOpenAdManager.shared.setAdsRemoved(hasRemovedAds)
        updatesTask = observeTransactionUpdates()

        Task {
            await refreshEntitlements()
            await loadProducts()
        }
    }

    deinit {
        updatesTask?.cancel()
    }

    var removeAdsPriceText: String? {
        removeAdsProduct?.displayPrice
    }

    func loadProducts() async {
        guard !isLoadingProducts else { return }
        isLoadingProducts = true
        defer { isLoadingProducts = false }

        do {
            let products = try await Product.products(for: [Self.removeAdsProductID])
            guard let product = products.first(where: { $0.id == Self.removeAdsProductID }),
                  product.type == .nonConsumable else {
                removeAdsProduct = nil
                statusMessage = "Remove Ads is temporarily unavailable. Please try again later."
                return
            }
            removeAdsProduct = product
            statusMessage = nil
        } catch {
            removeAdsProduct = nil
            statusMessage = L10n.string("purchases.status.load_failed")
        }
    }

    func purchaseRemoveAds() async {
        guard !isPurchasing, !isRestoringPurchases else { return }
        isPurchasing = true
        defer { isPurchasing = false }

        if removeAdsProduct == nil {
            await loadProducts()
        }

        guard let product = removeAdsProduct else {
            statusMessage = L10n.string("purchases.status.unavailable")
            return
        }

        do {
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                let transaction = try Self.checkVerified(verification)
                guard transaction.productID == Self.removeAdsProductID,
                      transaction.revocationDate == nil else {
                    statusMessage = L10n.string("purchases.status.verify_failed")
                    return
                }
                await transaction.finish()
                await refreshEntitlements()
                statusMessage = hasRemovedAds
                    ? L10n.string("purchases.status.success")
                    : L10n.string("purchases.status.completed")

            case .userCancelled:
                statusMessage = L10n.string("purchases.status.cancelled")

            case .pending:
                statusMessage = L10n.string("purchases.status.pending")

            @unknown default:
                statusMessage = L10n.string("purchases.status.unknown")
            }
        } catch {
            statusMessage = L10n.string("purchases.status.failed")
        }
    }

    func restorePurchases() async {
        guard !isPurchasing, !isRestoringPurchases else { return }
        isRestoringPurchases = true
        defer { isRestoringPurchases = false }

        do {
            try await AppStore.sync()
            await refreshEntitlements()
            statusMessage = hasRemovedAds
                ? L10n.string("purchases.status.restored")
                : L10n.string("purchases.status.none_to_restore")
        } catch {
            statusMessage = L10n.string("purchases.status.restore_failed")
        }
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

    private func observeTransactionUpdates() -> Task<Void, Never> {
        let removeAdsProductID = Self.removeAdsProductID

        return Task.detached { [weak self, removeAdsProductID] in
            guard let self else { return }
            for await result in Transaction.updates {
                do {
                    let transaction = try Self.checkVerified(result)
                    guard transaction.productID == removeAdsProductID else {
                        await transaction.finish()
                        continue
                    }
                    await transaction.finish()
                    await self.refreshEntitlements()
                } catch {
                    await MainActor.run {
                        self.statusMessage = L10n.string("purchases.status.verify_failed")
                    }
                }
            }
        }
    }

    nonisolated private static func checkVerified<T>(_ result: VerificationResult<T>) throws -> T {
        switch result {
        case .verified(let safe):
            return safe
        case .unverified:
            throw PurchaseError.failedVerification
        }
    }
}

private enum PurchaseError: Error {
    case failedVerification
}
