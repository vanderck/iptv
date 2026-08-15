import XCTest
@testable import M3UKit

enum Fixtures {
    static func url(_ name: String) throws -> URL {
        let components = name.split(separator: ".")
        let base = String(components.dropLast().joined(separator: "."))
        let ext = String(components.last ?? "")
        let url = Bundle.module.url(forResource: base, withExtension: ext, subdirectory: "Fixtures")
        return try XCTUnwrap(url, "missing fixture \(name)")
    }

    static func sampleText() throws -> String {
        try String(contentsOf: try url("sample.m3u"), encoding: .utf8)
    }
}

/// Exercises the parser against a playlist that carries every quirk this package
/// claims to handle, in one file.
final class FixtureTests: XCTestCase {
    private var playlist: Playlist!

    override func setUpWithError() throws {
        playlist = try M3UParser().parse(Fixtures.sampleText())
    }

    func testEntryCountAndTitle() {
        XCTAssertEqual(playlist.title, "Demo Channels")
        XCTAssertEqual(playlist.items.count, 6)
    }

    func testEPGURLsComeFromBothHeaderSpellings() {
        XCTAssertEqual(playlist.epgURLs.map(\.absoluteString), [
            "https://example.com/epg.xml.gz",
            "https://example.com/epg2.xml",
        ])
    }

    func testGroupsIncludeAGroupNameContainingAComma() {
        XCTAssertEqual(playlist.groups, ["UK", "News, US", "Movies", "Radio"])
    }

    func testLiveAndOnDemandSplit() {
        XCTAssertEqual(playlist.items.filter(\.isLive).count, 5)
        XCTAssertEqual(playlist.items.filter { !$0.isLive }.count, 1)
    }

    func testChannelWithVLCOptionsCarriesHeaders() {
        let cnn = playlist.items[1]
        XCTAssertEqual(cnn.displayName, "CNN International")
        XCTAssertEqual(cnn.userAgent, "CustomAgent/1.0")
        XCTAssertEqual(cnn.httpHeaders["Referer"], "https://example.com/")
    }

    func testOnDemandEntryKeepsCommasAndSingleQuotedLogo() {
        let movie = playlist.items[2]
        XCTAssertEqual(movie.title, "Big Buck Bunny, Extended Cut")
        XCTAssertEqual(movie.duration, 7245)
        XCTAssertEqual(movie.group, "Movies")
        XCTAssertEqual(movie.logoURL?.absoluteString, "https://example.com/movie.png")
    }

    func testRadioEntryKeepsKodiPropertyAndFlags() {
        let radio = playlist.items[3]
        XCTAssertTrue(radio.attributes.isRadio)
        XCTAssertEqual(radio.attributes.channelNumber, "204")
        XCTAssertEqual(radio.kodiProperties.first?.key, "inputstream.adaptive.license_type")
    }

    func testBareURLBecomesTheLastEntry() {
        let bare = playlist.items[5]
        XCTAssertEqual(bare.displayName, "stream.m3u8")
        XCTAssertNil(bare.group)
        XCTAssertTrue(bare.isLive)
    }

    func testLoadingThroughPlaylistLoader() async throws {
        let source = PlaylistSource(argument: try Fixtures.url("sample.m3u").path)
        let loaded = try await PlaylistLoader().load(source)

        XCTAssertEqual(loaded.items.count, 6)
        XCTAssertEqual(loaded.sourceURL?.lastPathComponent, "sample.m3u")
    }

    func testSourceArgumentDetection() {
        guard case .remote = PlaylistSource(argument: "https://example.com/list.m3u") else {
            return XCTFail("expected a remote source")
        }
        guard case .standardInput = PlaylistSource(argument: "-") else {
            return XCTFail("expected standard input")
        }
        guard case .file = PlaylistSource(argument: "/tmp/list.m3u") else {
            return XCTFail("expected a file source")
        }
    }
}
