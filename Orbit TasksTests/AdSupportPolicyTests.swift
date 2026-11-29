import Foundation
import Testing
@testable import Orbit_Tasks

@MainActor
struct AdSupportPolicyTests {
    private let install = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 24 * 60 * 60

    private func state(last: Date? = nil, declineShown: Bool = false) -> AdSupportPolicy.State {
        AdSupportPolicy.State(installDate: install, lastPromptDate: last, declineOfferShown: declineShown)
    }

    @Test func declineOfferComesFirstAndOnlyOnce() {
        #expect(AdSupportPolicy.nextPrompt(isAdFree: false, productAvailable: true, declined: true,
                                           now: install, state: state()) == .declinedConsent)
        #expect(AdSupportPolicy.nextPrompt(isAdFree: false, productAvailable: true, declined: true,
                                           now: install, state: state(last: install, declineShown: true)) == nil)
    }

    @Test func reminderWaitsThirtyDays() {
        let s = state(last: install, declineShown: true)
        #expect(AdSupportPolicy.nextPrompt(isAdFree: false, productAvailable: true, declined: false,
                                           now: install.addingTimeInterval(29 * day), state: s) == nil)
        #expect(AdSupportPolicy.nextPrompt(isAdFree: false, productAvailable: true, declined: false,
                                           now: install.addingTimeInterval(30 * day), state: s) == .monthlyReminder)
    }

    @Test func firstReminderCountsFromInstall() {
        #expect(AdSupportPolicy.nextPrompt(isAdFree: false, productAvailable: true, declined: false,
                                           now: install.addingTimeInterval(1 * day), state: state()) == nil)
        #expect(AdSupportPolicy.nextPrompt(isAdFree: false, productAvailable: true, declined: false,
                                           now: install.addingTimeInterval(31 * day), state: state()) == .monthlyReminder)
    }

    @Test func noPromptWhenAdFreeOrProductMissing() {
        let late = install.addingTimeInterval(90 * day)
        #expect(AdSupportPolicy.nextPrompt(isAdFree: true, productAvailable: true, declined: true,
                                           now: late, state: state()) == nil)
        #expect(AdSupportPolicy.nextPrompt(isAdFree: false, productAvailable: false, declined: true,
                                           now: late, state: state()) == nil)
    }

    @Test func consentFormDeclineReadsPurposeOne() throws {
        let defaults = try #require(UserDefaults(suiteName: "AdSupportPolicyTests"))
        defaults.removePersistentDomain(forName: "AdSupportPolicyTests")
        #expect(!AdSupportPolicy.declinedInConsentForm(defaults: defaults))

        defaults.set(1, forKey: "IABTCF_gdprApplies")
        defaults.set("CQabc", forKey: "IABTCF_TCString")
        defaults.set("0000000000", forKey: "IABTCF_PurposeConsents")
        #expect(AdSupportPolicy.declinedInConsentForm(defaults: defaults))

        defaults.set("1111111111", forKey: "IABTCF_PurposeConsents")
        #expect(!AdSupportPolicy.declinedInConsentForm(defaults: defaults))

        defaults.set(0, forKey: "IABTCF_gdprApplies")
        defaults.set("0000000000", forKey: "IABTCF_PurposeConsents")
        #expect(!AdSupportPolicy.declinedInConsentForm(defaults: defaults))
    }
}
