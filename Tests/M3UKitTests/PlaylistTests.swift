import XCTest
@testable import M3UKit

final class PlaylistTests: XCTestCase {
    private func makePlaylist() throws -> Playlist {
        try M3UParser().parse("""
        #EXTM3U
        #EXTINF:-1 tvg-id="one.uk" group-title="UK",One
        https://example.com/one.m3u8
        #EXTINF:-1 group-title="News",Two
        https://example.com/two.m3u8
        #EXTINF:-1 group-title="UK",Three
        https://example.com/one.m3u8
        #EXTINF:120,Ungrouped Movie
        https://example.com/movie.mp4
        """)
    }

    func testGroupsAreUniqueAndInSourceOrder() throws {
        XCTAssertEqual(try makePlaylist().groups, ["UK", "News"])
    }

    func testGroupCountsIgnoreUngroupedEntries() throws {
        let counts = try makePlaylist().groupCounts
        XCTAssertEqual(counts["UK"], 2)
        XCTAssertEqual(counts["News"], 1)
        XCTAssertNil(counts["Ungrouped"])
    }

    func testItemsInGroupIsCaseInsensitive() throws {
        XCTAssertEqual(try makePlaylist().items(inGroup: "uk").count, 2)
    }

    func testSearchMatchesNameGroupIDAndURL() throws {
        let playlist = try makePlaylist()
        XCTAssertEqual(playlist.search("thr").count, 1)
        XCTAssertEqual(playlist.search("news").count, 1)
        XCTAssertEqual(playlist.search("one.uk").count, 1)
        XCTAssertEqual(playlist.search("movie.mp4").count, 1)
        XCTAssertEqual(playlist.search("   ").count, 4)
    }

    func testSearchIgnoresDiacritics() throws {
        let playlist = try M3UParser().parse("""
        #EXTM3U
        #EXTINF:-1,Télé Québec
        https://example.com/a.m3u8
        """)

        XCTAssertEqual(playlist.search("tele quebec").count, 1)
    }

    func testDeduplicationKeepsTheFirstOccurrence() throws {
        let deduplicated = try makePlaylist().deduplicatedByURL()
        XCTAssertEqual(deduplicated.items.count, 3)
        XCTAssertEqual(deduplicated.items[0].title, "One")
    }

    func testSortingPutsUngroupedEntriesLast() throws {
        let sorted = try makePlaylist().sortedByGroupAndName()
        XCTAssertEqual(sorted.items.map(\.title), ["Two", "One", "Three", "Ungrouped Movie"])
    }

    func testCollectionConformance() throws {
        let playlist = try makePlaylist()
        XCTAssertEqual(playlist.count, 4)
        XCTAssertEqual(playlist.first?.title, "One")
        XCTAssertEqual(playlist.filter(\.isLive).count, 3)
    }

    func testAttributeLookupIsCaseInsensitiveAndOrderPreserving() {
        var attributes = Attributes([("tvg-id", "a"), ("group-title", "News")])
        XCTAssertEqual(attributes["TVG-ID"], "a")

        attributes["tvg-name"] = "Name"
        XCTAssertEqual(attributes.keys, ["tvg-id", "group-title", "tvg-name"])

        attributes["GROUP-TITLE"] = "Sports"
        XCTAssertEqual(attributes["group-title"], "Sports")
        XCTAssertEqual(attributes.count, 3)

        attributes["tvg-id"] = nil
        XCTAssertEqual(attributes.keys, ["group-title", "tvg-name"])
    }

    func testRadioAndCatchupAccessors() throws {
        let playlist = try M3UParser().parse("""
        #EXTM3U
        #EXTINF:-1 radio="true" catchup="shift" catchup-days="7" tvg-shift="-1.5",Station
        https://example.com/a.aac
        """)

        let attributes = playlist.items[0].attributes
        XCTAssertTrue(attributes.isRadio)
        XCTAssertEqual(attributes.catchup, "shift")
        XCTAssertEqual(attributes.catchupDays, 7)
        XCTAssertEqual(attributes.timeShift, -1.5)
    }
}
