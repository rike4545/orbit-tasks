import XCTest

/// Switches tabs while the banner loads. Uses Google's test ads, so it needs a network
/// connection, and an iPhone, because wide layouts have a sidebar instead of a tab bar.
final class OrbitTabSwitchUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    private func launchApp() -> XCUIApplication {
        let app = XCUIApplication()
        // The second pair overrides the stored value for this launch only, skipping onboarding.
        app.launchArguments = [
            "-OrbitUseTestAds", "1",
            "-orbit.experience.hasCompletedOnboarding", "YES"
        ]
        app.launch()
        return app
    }

    @MainActor
    private func tabButtons(in app: XCUIApplication) throws -> [XCUIElement] {
        let tabBar = app.tabBars.firstMatch
        try XCTSkipUnless(tabBar.waitForExistence(timeout: 30), "This layout has no tab bar")
        let buttons = tabBar.buttons
        let count = buttons.count
        XCTAssertGreaterThan(count, 1)
        return (0..<count).map { buttons.element(boundBy: $0) }
    }

    /// Each launch starts a new ad load, so relaunching gives the switches several chances to
    /// land in the middle of one.
    @MainActor
    func testFastTabSwitchingWhileTheAdLoads() throws {
        addTrackingPromptHandler()

        for launch in 1...3 {
            let app = launchApp()
            let tabs = try tabButtons(in: app)

            for _ in 0..<4 {
                for tab in tabs { tab.tap() }
            }

            XCTAssertEqual(app.state, .runningForeground, "App stopped during launch \(launch)")
            XCTAssertTrue(tabs[0].isHittable, "App stopped responding during launch \(launch)")
            app.terminate()
        }
    }

    /// The "More" tab is the system's own list, so only the app's own tabs are checked.
    @MainActor
    func testBannerFollowsEveryTab() throws {
        addTrackingPromptHandler()

        let app = launchApp()
        let tabs = try tabButtons(in: app)
        let banner = app.descendants(matching: .any).matching(identifier: "orbit.adBanner").firstMatch

        tabs[0].tap()
        XCTAssertTrue(banner.waitForExistence(timeout: 60), "No test ad loaded")

        for index in 0..<min(tabs.count, 4) {
            tabs[index].tap()
            XCTAssertTrue(banner.waitForExistence(timeout: 5), "No banner on tab \(index)")
            XCTAssertTrue(
                banner.webViews.firstMatch.waitForExistence(timeout: 5),
                "Empty ad bar on tab \(index)"
            )
        }
    }

    /// A first install asks for tracking permission, which would otherwise block the taps.
    @MainActor
    private func addTrackingPromptHandler() {
        _ = addUIInterruptionMonitor(withDescription: "Tracking permission") { alert in
            let button = alert.buttons.firstMatch
            guard button.exists else { return false }
            button.tap()
            return true
        }
    }
}
