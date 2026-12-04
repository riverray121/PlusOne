import XCTest

final class FixtureTests: XCTestCase {
    func testTokensDecodeAndCompareBySeed() {
        XCTAssertEqual(Fixture.app(1), Fixture.app(1))
        XCTAssertNotEqual(Fixture.app(1), Fixture.app(2))
        XCTAssertEqual(Fixture.selection(apps: [1, 2], sites: [3]).itemCount, 3)
    }
}
