import XCTest
@testable import M3UKit

final class SearchQueryTests: XCTestCase {
    private let channel = "UK: Sky Sports 1 – Télé"

    func testFindsTextInTheMiddle() {
        XCTAssertTrue(SearchQuery("port").matches(channel))
    }

    func testFindsWordsInAnyOrder() {
        XCTAssertTrue(SearchQuery("sport uk").matches(channel))
        XCTAssertTrue(SearchQuery("  1   sky  ").matches(channel))
        XCTAssertTrue(SearchQuery("tele SKY").matches(channel))
    }

    func testEveryWordMustMatch() {
        XCTAssertFalse(SearchQuery("sky cinema").matches(channel))
    }

    func testEmptyQueryMatchesEverything() {
        XCTAssertTrue(SearchQuery("  ").matches(channel))
    }
}
