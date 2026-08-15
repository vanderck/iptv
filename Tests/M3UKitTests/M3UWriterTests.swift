import XCTest
@testable import M3UKit

final class M3UWriterTests: XCTestCase {
    func testRoundTripPreservesPlayableState() throws {
        let original = try M3UParser().parse(Fixtures.sampleText())
        let reparsed = try M3UParser().parse(original.m3uText())

        XCTAssertEqual(reparsed.title, original.title)
        XCTAssertEqual(reparsed.attributes, original.attributes)
        XCTAssertEqual(reparsed.items.count, original.items.count)

        for (before, after) in zip(original.items, reparsed.items) {
            XCTAssertEqual(after.title, before.title)
            XCTAssertEqual(after.url, before.url)
            XCTAssertEqual(after.duration, before.duration)
            XCTAssertEqual(after.attributes, before.attributes)
            XCTAssertEqual(after.group, before.group)
            XCTAssertEqual(after.httpHeaders, before.httpHeaders)
            XCTAssertEqual(after.kodiProperties, before.kodiProperties)
        }
    }

    func testHeaderIsAlwaysWrittenFirst() throws {
        let playlist = try M3UParser().parse("""
        #EXTINF:-1,No Header
        https://example.com/a.m3u8
        """)

        XCTAssertTrue(playlist.m3uText().hasPrefix("#EXTM3U\n"))
    }

    func testLiveDurationIsWrittenAsMinusOne() {
        XCTAssertEqual(M3UWriter.format(duration: nil), "-1")
        XCTAssertEqual(M3UWriter.format(duration: 120), "120")
        XCTAssertEqual(M3UWriter.format(duration: 7245), "7245")
        XCTAssertEqual(M3UWriter.format(duration: 12.5), "12.500")
    }

    func testAttributesAreQuotedOnOutput() throws {
        let playlist = try M3UParser().parse("""
        #EXTM3U
        #EXTINF:-1 tvg-chno=204,Channel
        https://example.com/a.m3u8
        """)

        XCTAssertTrue(playlist.m3uText().contains("tvg-chno=\"204\""))
    }

    func testHeadersFromExtHTTPSurviveAsVLCOptions() throws {
        let playlist = try M3UParser().parse("""
        #EXTM3U
        #EXTHTTP:{"User-Agent":"JsonAgent/2.0"}
        #EXTINF:-1,Header Test
        https://example.com/a.m3u8
        """)

        let text = playlist.m3uText()
        XCTAssertTrue(text.contains("#EXTVLCOPT:http-user-agent=JsonAgent/2.0"))

        let reparsed = try M3UParser().parse(text)
        XCTAssertEqual(reparsed.items[0].userAgent, "JsonAgent/2.0")
    }

    func testHeadersAreNotDuplicatedWhenTheyCameFromVLCOptions() throws {
        let playlist = try M3UParser().parse("""
        #EXTM3U
        #EXTINF:-1,Protected
        #EXTVLCOPT:http-user-agent=CustomAgent/1.0
        https://example.com/a.m3u8
        """)

        let occurrences = playlist.m3uText().components(separatedBy: "http-user-agent=").count - 1
        XCTAssertEqual(occurrences, 1)
    }

    func testFilteredExportKeepsOnlyTheChosenGroup() throws {
        let playlist = try M3UParser().parse(Fixtures.sampleText())
        let uk = playlist.filtered { $0.group == "UK" }

        XCTAssertEqual(uk.items.count, 1)
        let reparsed = try M3UParser().parse(uk.m3uText())
        XCTAssertEqual(reparsed.items.count, 1)
        XCTAssertEqual(reparsed.items[0].title, "BBC One HD")
    }
}
