import XCTest
@testable import Orbit_Tasks

@MainActor
final class OrbitBannerRetryPolicyTests: XCTestCase {
    func testDelayDoublesAfterEachFailedLoad() {
        XCTAssertEqual(OrbitBannerRetryPolicy.nextDelaySeconds(after: 8), 16)
        XCTAssertEqual(OrbitBannerRetryPolicy.nextDelaySeconds(after: 16), 32)
        XCTAssertEqual(OrbitBannerRetryPolicy.nextDelaySeconds(after: 32), 64)
    }

    func testDelayIsCappedAtFiveMinutes() {
        XCTAssertEqual(OrbitBannerRetryPolicy.nextDelaySeconds(after: 200), 300)
        XCTAssertEqual(OrbitBannerRetryPolicy.nextDelaySeconds(after: 300), 300)
    }

    func testDelayNeverDropsBelowInitialDelay() {
        XCTAssertEqual(OrbitBannerRetryPolicy.nextDelaySeconds(after: 0), OrbitBannerRetryPolicy.initialDelaySeconds)
    }
}
