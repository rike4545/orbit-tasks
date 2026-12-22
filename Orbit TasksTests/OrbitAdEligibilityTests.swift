import XCTest
@testable import Orbit_Tasks

@MainActor
final class OrbitAdEligibilityTests: XCTestCase {
    private func shouldPrepare(onboarded: Bool = true, resolved: Bool = true, removed: Bool = false) -> Bool {
        OrbitAdEligibility.shouldPrepareAds(
            hasCompletedOnboarding: onboarded,
            isEntitlementResolved: resolved,
            hasRemovedAds: removed
        )
    }

    func testAdsPrepareOnceOnboardedAndEntitlementIsKnown() {
        XCTAssertTrue(shouldPrepare())
    }

    func testPromptsWaitForOnboarding() {
        XCTAssertFalse(shouldPrepare(onboarded: false))
    }

    func testPromptsWaitForEntitlementCheck() {
        XCTAssertFalse(shouldPrepare(resolved: false))
    }

    func testRemoveAdsBuyersAreNeverPrompted() {
        XCTAssertFalse(shouldPrepare(removed: true))
    }

    /// Each mediation partner's own identifier, plus Google's. Without them those networks
    /// cannot attribute installs, which lowers or removes their bids.
    func testInfoPlistListsEveryMediationPartnerOnce() throws {
        let items = try XCTUnwrap(
            Bundle.main.object(forInfoDictionaryKey: "SKAdNetworkItems") as? [[String: String]]
        )
        let ids = items.compactMap { $0["SKAdNetworkIdentifier"] }

        XCTAssertEqual(ids.count, items.count)
        XCTAssertEqual(Set(ids).count, ids.count, "Duplicate SKAdNetwork identifiers")
        for partner in ["cstr6suwn9", "4dzt52r2t5", "gta9lk7p23", "wzmmz9fp6w"] {
            XCTAssertTrue(ids.contains("\(partner).skadnetwork"), "Missing \(partner)")
        }
    }
}
