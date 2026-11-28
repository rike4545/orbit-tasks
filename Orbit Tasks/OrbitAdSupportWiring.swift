//
//  OrbitAdSupportWiring.swift
//  Orbit Tasks
//
//  Connects the ad-support prompts (decline offer and 30-day reminder) to
//  OrbitPurchaseManager's existing Remove Ads purchase.
//

import SwiftUI

@MainActor
private struct OrbitAdSupportPrompts: ViewModifier {
    @EnvironmentObject private var purchases: OrbitPurchaseManager

    func body(content: Content) -> some View {
        content.adSupportPrompts(
            isAdFree: purchases.hasRemovedAds,
            price: purchases.removeAdsPriceText,
            isPurchasing: purchases.isPurchasing,
            purchase: { await purchases.purchaseRemoveAds() },
            restore: { await purchases.restorePurchases() }
        )
    }
}

@MainActor
extension View {
    func orbitAdSupportPrompts() -> some View {
        modifier(OrbitAdSupportPrompts())
    }
}
