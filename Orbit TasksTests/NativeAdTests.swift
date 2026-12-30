import Foundation
import Testing
@testable import Orbit_Tasks

/// Checks which native ad unit each build uses and when ads are loaded ahead.
@MainActor
struct NativeAdTests {
    @Test func debugBuildsUseGoogleTestUnit() {
        #expect(NativeAdConfig.unitID == NativeAdConfig.testUnitID)
        #expect(NativeAdConfig.testUnitID.hasPrefix("ca-app-pub-3940256099942544/"))
    }

    @Test func liveUnitIsThisAppsNativeUnit() {
        #expect(NativeAdConfig.liveUnitID == "ca-app-pub-9917450718827221/3957388738")
    }

    @Test func infoPlistCarriesThisAppsAdMobID() {
        let appID = Bundle.main.object(forInfoDictionaryKey: "GADApplicationIdentifier") as? String
        #expect(appID == "ca-app-pub-9917450718827221~7608093200")
    }

    @Test func adsAreReplacedBeforeGoogleExpiresThem() {
        let now = Date()
        #expect(NativeAdPolicy.maxAge < 3600)
        #expect(NativeAdPolicy.isFresh(loadedAt: now.addingTimeInterval(-60), now: now))
        #expect(!NativeAdPolicy.isFresh(loadedAt: now.addingTimeInterval(-NativeAdPolicy.maxAge), now: now))
    }

    @Test func retriesBackOffToFiveMinutes() {
        let delays = (1...6).map { NativeAdPolicy.retryDelay(afterFailures: $0) }
        #expect(delays == [30, 60, 120, 240, 300, 300])
    }

    @Test func loadsAheadBeforeAnyScreenAsks() {
        #expect(NativeAdPolicy.shouldRequest(waiting: 0, hasReserve: false, filled: 0, slotCount: 1))
    }

    @Test func stopsLoadingAheadOnceEveryPlaceIsFilled() {
        #expect(!NativeAdPolicy.shouldRequest(waiting: 0, hasReserve: false, filled: 2, slotCount: 2))
        #expect(!NativeAdPolicy.shouldRequest(waiting: 0, hasReserve: true, filled: 0, slotCount: 2))
    }

    @Test func aWaitingScreenAlwaysGetsARequest() {
        #expect(NativeAdPolicy.shouldRequest(waiting: 1, hasReserve: false, filled: 2, slotCount: 2))
    }
}
