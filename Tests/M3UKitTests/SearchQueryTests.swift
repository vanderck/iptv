import XCTest
@testable import M3UKit

final class SearchQueryTests: XCTestCase {
    private let name = "UK: Sky Sports 1 – Télé"

    func testFindsTextInTheMiddle() {
        XCTAssertTrue(SearchQuery("port").matches(name))
    }

    func testFindsWordsInAnyOrder() {
        XCTAssertTrue(SearchQuery("sport uk").matches(name))
        XCTAssertTrue(SearchQuery("  1   sky  ").matches(name))
        XCTAssertTrue(SearchQuery("tele SKY").matches(name))
    }

    func testEveryWordMustMatch() {
        XCTAssertFalse(SearchQuery("sky cinema").matches(name))
    }

    func testEmptyQueryMatchesEverything() {
        XCTAssertTrue(SearchQuery("  ").matches(name))
    }
}
