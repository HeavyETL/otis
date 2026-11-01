import XCTest
@testable import otis

final class ToggleIdleTimeoutTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        suiteName = "ToggleIdleTimeoutTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
    }

    func testUnsetDefaultsToThirtySeconds() {
        XCTAssertEqual(ToggleIdleTimeout.samples(in: defaults), 30 * 16_000)
    }

    func testDisabledReturnsNil() {
        defaults.set(false, forKey: ToggleIdleTimeout.enabledKey)
        defaults.set(90, forKey: ToggleIdleTimeout.secondsKey)
        XCTAssertNil(ToggleIdleTimeout.samples(in: defaults))
    }

    func testCustomSecondsApply() {
        defaults.set(true, forKey: ToggleIdleTimeout.enabledKey)
        defaults.set(39, forKey: ToggleIdleTimeout.secondsKey)
        XCTAssertEqual(ToggleIdleTimeout.samples(in: defaults), 39 * 16_000)
    }

    func testBelowMinimumClampsToThirty() {
        defaults.set(5, forKey: ToggleIdleTimeout.secondsKey)
        XCTAssertEqual(ToggleIdleTimeout.samples(in: defaults), 30 * 16_000)
    }

    func testHugeValueDoesNotOverflow() {
        defaults.set(Int.max, forKey: ToggleIdleTimeout.secondsKey)
        let samples = ToggleIdleTimeout.samples(in: defaults)
        XCTAssertEqual(
            samples,
            ToggleIdleTimeout.maximumSeconds * 16_000
        )
    }
}
