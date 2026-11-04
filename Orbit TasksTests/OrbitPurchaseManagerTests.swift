import XCTest
@testable import Orbit_Tasks

final class OrbitPurchaseManagerTests: XCTestCase {
    @MainActor
    func testActiveRemoveAdsEntitlementIsAccepted() {
        XCTAssertTrue(
            OrbitMonetizationKeys.isActiveRemoveAdsEntitlement(
                productID: OrbitPurchaseManager.removeAdsProductID,
                revocationDate: nil
            )
        )
    }

    @MainActor
    func testUnrelatedProductDoesNotRemoveAds() {
        XCTAssertFalse(
            OrbitMonetizationKeys.isActiveRemoveAdsEntitlement(
                productID: "orbit.other_product",
                revocationDate: nil
            )
        )
    }

    @MainActor
    func testRevokedRemoveAdsEntitlementIsRejected() {
        XCTAssertFalse(
            OrbitMonetizationKeys.isActiveRemoveAdsEntitlement(
                productID: OrbitPurchaseManager.removeAdsProductID,
                revocationDate: Date()
            )
        )
    }
}
