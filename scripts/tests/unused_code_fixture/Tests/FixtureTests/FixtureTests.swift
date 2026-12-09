import XCTest
@testable import Fixture

// Only a test calls `testOnlyHelper()`, so the check reports it: product code does not use it.
final class FixtureTests: XCTestCase {
    func testHelper() {
        XCTAssertEqual(testOnlyHelper(), 3)
    }
}
