import XCTest
@testable import M3UKit

final class M3UParserTests: XCTestCase {
    private func parse(_ text: String, options: M3UParser.Options = M3UParser.Options()) throws -> Playlist {
        try M3UParser(options: options).parse(text)
    }

    // MARK: - #EXTINF

    func testParsesDurationAttributesAndTitle() throws {
        let playlist = try parse("""
        #EXTM3U
        #EXTINF:120 tvg-id="a.b" group-title="News",Channel A
        https://example.com/a.m3u8
        """)

        XCTAssertEqual(playlist.items.count, 1)
        let item = try XCTUnwrap(playlist.items.first)
        XCTAssertEqual(item.title, "Channel A")
        XCTAssertEqual(item.duration, 120)
        XCTAssertFalse(item.isLive)
        XCTAssertEqual(item.attributes.tvgID, "a.b")
        XCTAssertEqual(item.group, "News")
        XCTAssertEqual(item.url.absoluteString, "https://example.com/a.m3u8")
    }

    func testNegativeDurationMeansLive() throws {
        let playlist = try parse("""
        #EXTM3U
        #EXTINF:-1,Live Channel
        https://example.com/live.m3u8
        """)

        XCTAssertNil(playlist.items[0].duration)
        XCTAssertTrue(playlist.items[0].isLive)
    }

    func testTitleKeepsItsCommas() throws {
        let playlist = try parse("""
        #EXTM3U
        #EXTINF:-1 group-title="Movies",Movie, The Sequel, Part 2
        https://example.com/m.mp4
        """)

        XCTAssertEqual(playlist.items[0].title, "Movie, The Sequel, Part 2")
        XCTAssertEqual(playlist.items[0].group, "Movies")
    }

    func testCommaInsideQuotedAttributeIsNotTheSplitPoint() throws {
        let playlist = try parse("""
        #EXTM3U
        #EXTINF:-1 tvg-id="x" group-title="News, US",CNN
        https://example.com/cnn.m3u8
        """)

        XCTAssertEqual(playlist.items[0].group, "News, US")
        XCTAssertEqual(playlist.items[0].title, "CNN")
    }

    func testSingleQuotedAndUnquotedAttributeValues() throws {
        let playlist = try parse("""
        #EXTM3U
        #EXTINF:-1 tvg-logo='https://example.com/a.png' tvg-chno=204,Mixed Quotes
        https://example.com/a.m3u8
        """)

        let item = playlist.items[0]
        XCTAssertEqual(item.attributes.tvgLogo, "https://example.com/a.png")
        XCTAssertEqual(item.attributes.channelNumber, "204")
        XCTAssertEqual(item.title, "Mixed Quotes")
    }

    func testAttributeOrderIsPreserved() throws {
        let playlist = try parse("""
        #EXTM3U
        #EXTINF:-1 tvg-id="a" tvg-name="B" group-title="C",Name
        https://example.com/a.m3u8
        """)

        XCTAssertEqual(playlist.items[0].attributes.keys, ["tvg-id", "tvg-name", "group-title"])
    }

    func testMissingTitleFallsBackToNameThenURL() throws {
        let playlist = try parse("""
        #EXTM3U
        #EXTINF:-1 tvg-name="Fallback Name",
        https://example.com/a.m3u8
        #EXTINF:-1,
        https://example.com/second.m3u8
        """)

        XCTAssertEqual(playlist.items[0].displayName, "Fallback Name")
        XCTAssertEqual(playlist.items[1].displayName, "second.m3u8")
    }

    func testMalformedDurationIsReportedAndTreatedAsLive() {
        let result = M3UParser().parseWithDiagnostics("""
        #EXTM3U
        #EXTINF:abc,Broken
        https://example.com/a.m3u8
        """)

        XCTAssertEqual(result.playlist.items.count, 1)
        XCTAssertTrue(result.playlist.items[0].isLive)
        XCTAssertEqual(result.warnings.count, 1)
        XCTAssertEqual(result.warnings[0].line, 2)
    }

    // MARK: - Grouping and side tags

    func testExtGrpSuppliesGroupWhenAttributeIsAbsent() throws {
        let playlist = try parse("""
        #EXTM3U
        #EXTGRP:Sports
        #EXTINF:-1,Match of the Day
        https://example.com/a.m3u8
        """)

        XCTAssertEqual(playlist.items[0].group, "Sports")
    }

    func testGroupTitleWinsOverExtGrp() throws {
        let playlist = try parse("""
        #EXTM3U
        #EXTGRP:Sports
        #EXTINF:-1 group-title="Entertainment",Show
        https://example.com/a.m3u8
        """)

        XCTAssertEqual(playlist.items[0].group, "Entertainment")
        XCTAssertEqual(playlist.items[0].extGroup, "Sports")
    }

    func testTagsApplyOnlyToTheNextEntry() throws {
        let playlist = try parse("""
        #EXTM3U
        #EXTGRP:Sports
        #EXTINF:-1,First
        https://example.com/a.m3u8
        #EXTINF:-1,Second
        https://example.com/b.m3u8
        """)

        XCTAssertEqual(playlist.items[0].group, "Sports")
        XCTAssertNil(playlist.items[1].group)
    }

    func testVLCOptionsBecomeHTTPHeaders() throws {
        let playlist = try parse("""
        #EXTM3U
        #EXTINF:-1,Protected
        #EXTVLCOPT:http-user-agent=CustomAgent/1.0
        #EXTVLCOPT:http-referrer=https://example.com/
        https://example.com/a.m3u8
        """)

        let item = playlist.items[0]
        XCTAssertEqual(item.userAgent, "CustomAgent/1.0")
        XCTAssertEqual(item.httpHeaders["Referer"], "https://example.com/")
        XCTAssertEqual(item.vlcOptions.count, 2)
    }

    func testExtHTTPJSONBecomesHeaders() throws {
        let playlist = try parse("""
        #EXTM3U
        #EXTHTTP:{"User-Agent":"JsonAgent/2.0","Referer":"https://json.example.com/"}
        #EXTINF:-1,Header Test
        https://example.com/a.m3u8
        """)

        XCTAssertEqual(playlist.items[0].userAgent, "JsonAgent/2.0")
        XCTAssertEqual(playlist.items[0].httpHeaders["Referer"], "https://json.example.com/")
    }

    func testKodiStreamHeadersAreExtracted() throws {
        let playlist = try parse("""
        #EXTM3U
        #KODIPROP:inputstream.adaptive.stream_headers=User-Agent=KodiAgent&Referer=https%3A%2F%2Fkodi.example.com%2F
        #EXTINF:-1,Kodi Test
        https://example.com/a.m3u8
        """)

        let item = playlist.items[0]
        XCTAssertEqual(item.userAgent, "KodiAgent")
        XCTAssertEqual(item.httpHeaders["Referer"], "https://kodi.example.com/")
        XCTAssertEqual(item.kodiProperties.count, 1)
    }

    // MARK: - Tolerance

    func testBareURLsWithoutExtInfBecomeEntries() throws {
        let playlist = try parse("""
        #EXTM3U
        https://example.com/one.m3u8
        https://example.com/two.m3u8
        """)

        XCTAssertEqual(playlist.items.count, 2)
        XCTAssertEqual(playlist.items[0].displayName, "one.m3u8")
    }

    func testMissingHeaderIsAWarningNotAFailure() {
        let result = M3UParser().parseWithDiagnostics("""
        #EXTINF:-1,No Header
        https://example.com/a.m3u8
        """)

        XCTAssertEqual(result.playlist.items.count, 1)
        XCTAssertEqual(result.warnings.count, 1)
        XCTAssertTrue(result.warnings[0].message.contains("#EXTM3U"))
    }

    func testExtInfWithoutURLIsDroppedAndReported() {
        let result = M3UParser().parseWithDiagnostics("""
        #EXTM3U
        #EXTINF:-1,Orphan
        #EXTINF:-1,Real
        https://example.com/a.m3u8
        """)

        XCTAssertEqual(result.playlist.items.count, 1)
        XCTAssertEqual(result.playlist.items[0].title, "Real")
        XCTAssertEqual(result.errors.count, 1)
        XCTAssertEqual(result.errors[0].line, 2)
    }

    func testTrailingExtInfAtEndOfFileIsReported() {
        let result = M3UParser().parseWithDiagnostics("""
        #EXTM3U
        #EXTINF:-1,Dangling
        """)

        XCTAssertTrue(result.playlist.items.isEmpty)
        XCTAssertEqual(result.errors.count, 1)
    }

    func testStrictModeThrowsOnErrors() {
        let text = """
        #EXTM3U
        #EXTINF:-1,Orphan
        #EXTINF:-1,Real
        https://example.com/a.m3u8
        """
        let parser = M3UParser(options: .init(strict: true))
        XCTAssertThrowsError(try parser.parse(text)) { error in
            guard case M3UParseError.strictFailure(let diagnostics) = error else {
                return XCTFail("expected strictFailure, got \(error)")
            }
            XCTAssertEqual(diagnostics.count, 1)
        }
    }

    func testCarriageReturnsAndBlankLinesAreIgnored() throws {
        let playlist = try parse("#EXTM3U\r\n\r\n#EXTINF:-1,CRLF\r\nhttps://example.com/a.m3u8\r\n")

        XCTAssertEqual(playlist.items.count, 1)
        XCTAssertEqual(playlist.items[0].title, "CRLF")
        XCTAssertEqual(playlist.items[0].url.absoluteString, "https://example.com/a.m3u8")
    }

    func testUnknownCommentsAreIgnored() throws {
        let playlist = try parse("""
        #EXTM3U
        # just a note
        #EXTVERSION:3
        #EXTINF:-1,Channel
        https://example.com/a.m3u8
        """)

        XCTAssertEqual(playlist.items.count, 1)
    }

    func testEmptyPlaylistThrows() {
        XCTAssertThrowsError(try parse("#EXTM3U\n")) { error in
            guard case M3UParseError.empty = error else {
                return XCTFail("expected empty, got \(error)")
            }
        }
    }

    func testHTMLErrorPageIsRejectedClearly() {
        XCTAssertThrowsError(try parse("<!DOCTYPE html><html><body>403</body></html>")) { error in
            guard case M3UParseError.notAPlaylist = error else {
                return XCTFail("expected notAPlaylist, got \(error)")
            }
        }
    }

    func testHLSManifestIsRejectedAsNotAChannelList() {
        let text = """
        #EXTM3U
        #EXT-X-VERSION:3
        #EXT-X-TARGETDURATION:10
        """
        XCTAssertThrowsError(try parse(text)) { error in
            guard case M3UParseError.notAPlaylist = error else {
                return XCTFail("expected notAPlaylist, got \(error)")
            }
        }
    }

    // MARK: - URLs and decoding

    func testRelativeURLsResolveAgainstTheBase() throws {
        let options = M3UParser.Options(baseURL: URL(string: "https://example.com/lists/tv.m3u"))
        let playlist = try parse("""
        #EXTM3U
        #EXTINF:-1,Relative
        streams/a.m3u8
        """, options: options)

        XCTAssertEqual(playlist.items[0].url.absoluteString, "https://example.com/lists/streams/a.m3u8")
    }

    func testURLsWithSpacesAreEncoded() throws {
        let playlist = try parse("""
        #EXTM3U
        #EXTINF:-1,Spaced
        https://example.com/my movie.mp4
        """)

        XCTAssertEqual(playlist.items[0].url.absoluteString, "https://example.com/my%20movie.mp4")
    }

    func testDecodesUTF8BOM() throws {
        var data = Data([0xEF, 0xBB, 0xBF])
        data.append(Data("#EXTM3U\n#EXTINF:-1,Ünïcode\nhttps://example.com/a.m3u8\n".utf8))

        let playlist = try M3UParser().parse(data: data)
        XCTAssertEqual(playlist.items[0].title, "Ünïcode")
    }

    func testDecodesLatin1WhenNotValidUTF8() throws {
        // "Café" with é as the bare Latin-1 byte 0xE9, which is not valid UTF-8.
        // The bytes are built by hand because not every platform's Foundation
        // can encode Latin-1.
        var data = Data("#EXTM3U\n#EXTINF:-1,Caf".utf8)
        data.append(0xE9)
        data.append(Data("\nhttps://example.com/a.m3u8\n".utf8))
        XCTAssertNil(String(data: data, encoding: .utf8), "the fixture must not be valid UTF-8")

        let playlist = try M3UParser().parse(data: data)
        XCTAssertEqual(playlist.items[0].title, "Café")
    }

    // MARK: - Header

    func testHeaderAttributesAndEPGURLs() throws {
        let playlist = try parse("""
        #EXTM3U x-tvg-url="https://example.com/epg.xml,https://example.com/epg2.xml"
        #PLAYLIST:My List
        #EXTINF:-1,Channel
        https://example.com/a.m3u8
        """)

        XCTAssertEqual(playlist.title, "My List")
        XCTAssertEqual(playlist.epgURLs.map(\.absoluteString), [
            "https://example.com/epg.xml",
            "https://example.com/epg2.xml",
        ])
    }
}
