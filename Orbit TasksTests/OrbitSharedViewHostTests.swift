import XCTest
import UIKit
@testable import Orbit_Tasks

@MainActor
final class OrbitSharedViewHostTests: XCTestCase {
    func testSharedViewFollowsTheLatestContainer() {
        let window = UIWindow()
        let host = OrbitSharedViewHost()
        let banner = UIView()
        let first = UIView()
        let second = UIView()
        host.sharedView = banner

        window.addSubview(first)
        host.containerWindowDidChange(first)
        host.placeSharedView()
        XCTAssertTrue(banner.superview === first)

        window.addSubview(second)
        host.containerWindowDidChange(second)
        host.placeSharedView()
        XCTAssertTrue(banner.superview === second)
    }

    func testSharedViewReturnsWhenABackSwipeIsCancelled() {
        let window = UIWindow()
        let host = OrbitSharedViewHost()
        let banner = UIView()
        let top = UIView()
        let underneath = UIView()
        host.sharedView = banner

        for container in [top, underneath] {
            window.addSubview(container)
            host.containerWindowDidChange(container)
        }
        host.placeSharedView()
        XCTAssertTrue(banner.superview === underneath)

        underneath.removeFromSuperview()
        host.containerWindowDidChange(underneath)
        host.placeSharedView()
        XCTAssertTrue(banner.superview === top)
    }

    func testSharedViewSurvivesRapidScreenSwitches() async {
        let window = UIWindow()
        let host = OrbitSharedViewHost()
        let banner = UIView()
        host.sharedView = banner

        for index in 0..<200 {
            let container = UIView()
            window.addSubview(container)
            host.containerWindowDidChange(container)
            // Let the scheduled placement run on some switches and be overtaken on others.
            if index.isMultiple(of: 3) { await Task.yield() }
            container.removeFromSuperview()
            host.containerWindowDidChange(container)
        }

        let last = UIView()
        window.addSubview(last)
        host.containerWindowDidChange(last)
        host.placeSharedView()
        XCTAssertTrue(host.sharedView === banner)
        XCTAssertTrue(banner.superview === last)
    }

    func testClearingTheSharedViewRemovesIt() {
        let window = UIWindow()
        let host = OrbitSharedViewHost()
        let banner = UIView()
        let container = UIView()
        host.sharedView = banner
        window.addSubview(container)
        host.containerWindowDidChange(container)
        host.placeSharedView()

        host.sharedView = nil
        XCTAssertNil(banner.superview)
    }
}
