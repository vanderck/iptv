import XCTest
@testable import M3UKit

final class XtreamTests: XCTestCase {
    private let client = XtreamClient(
        credentials: XtreamCredentials(
            server: URL(string: "http://tv.example:8080")!,
            username: "alice",
            password: "s3cret"
        )
    )

    // MARK: - Credentials

    func testCredentialsFromBareHost() throws {
        let credentials = try XCTUnwrap(XtreamCredentials(server: "tv.example:8080/", username: "a", password: "b"))
        XCTAssertEqual(credentials.server.absoluteString, "http://tv.example:8080")
    }

    func testCredentialsFromPastedPlaylistLink() throws {
        let credentials = try XCTUnwrap(
            XtreamCredentials(server: "https://tv.example/get.php?username=bob&password=pw&type=m3u_plus")
        )
        XCTAssertEqual(credentials.server.absoluteString, "https://tv.example")
        XCTAssertEqual(credentials.username, "bob")
        XCTAssertEqual(credentials.password, "pw")
    }

    func testCredentialsRequireUsername() {
        XCTAssertNil(XtreamCredentials(server: "tv.example"))
        XCTAssertNil(XtreamCredentials(server: "  "))
    }

    // MARK: - URLs

    func testAPIURL() {
        let url = client.apiURL(action: "get_live_streams", extra: [URLQueryItem(name: "category_id", value: "7")])
        XCTAssertEqual(
            url.absoluteString,
            "http://tv.example:8080/player_api.php?username=alice&password=s3cret&action=get_live_streams&category_id=7"
        )
    }

    func testStreamURLs() {
        let live = XtreamStream(section: .live, streamID: 42, name: "News")
        XCTAssertEqual(client.streamURL(for: live).absoluteString, "http://tv.example:8080/live/alice/s3cret/42.m3u8")
        XCTAssertEqual(client.streamURL(for: live, format: "ts").absoluteString, "http://tv.example:8080/live/alice/s3cret/42.ts")

        let movie = XtreamStream(section: .movies, streamID: 9, name: "Film", containerExtension: "mkv")
        XCTAssertEqual(client.streamURL(for: movie).absoluteString, "http://tv.example:8080/movie/alice/s3cret/9.mkv")
    }

    func testLivePlaylistItemIsLive() {
        let item = client.playlistItem(for: XtreamStream(section: .live, streamID: 1, name: "One"))
        XCTAssertTrue(item.isLive)
        XCTAssertEqual(item.displayName, "One")
    }

    // MARK: - Decoding

    func testAccountWithStringlyTypedFields() throws {
        let json = """
        {"user_info":{"username":"alice","auth":1,"status":"Active","exp_date":"1767225600",
          "is_trial":"0","active_cons":"0","max_connections":"2","allowed_output_formats":["ts","m3u8"]},
         "server_info":{"url":"tv.example","port":8080,"timezone":"UTC"}}
        """
        let account = try JSONDecoder().decode(XtreamAccount.self, from: Data(json.utf8))
        XCTAssertTrue(account.isAuthenticated)
        XCTAssertEqual(account.maxConnections, 2)
        XCTAssertEqual(account.expiresAt, Date(timeIntervalSince1970: 1_767_225_600))
        XCTAssertEqual(account.serverPort, "8080")
        XCTAssertEqual(account.preferredLiveFormat, "m3u8")
    }

    func testLiveStreamsSkipBrokenEntries() throws {
        let json = """
        [
          {"num":1,"name":"BBC One","stream_id":"101","stream_icon":"http://img.example/bbc one.png",
           "category_id":"3","epg_channel_id":"bbc1.uk","tv_archive":1,"tv_archive_duration":"7"},
          {"num":2,"name":"Placeholder","stream_id":null},
          {"num":"3","name":"  CNN  ","stream_id":102,"stream_icon":"","category_id":4,"category_ids":[4,"9"]}
        ]
        """
        let streams = try XtreamClient.decodeStreams(Data(json.utf8), section: .live, action: "test")
        XCTAssertEqual(streams.map(\.streamID), [101, 102])
        XCTAssertEqual(streams[0].iconURL?.absoluteString, "http://img.example/bbc%20one.png")
        XCTAssertTrue(streams[0].hasArchive)
        XCTAssertEqual(streams[0].archiveDays, 7)
        XCTAssertEqual(streams[1].name, "CNN")
        XCTAssertNil(streams[1].iconURL)
        XCTAssertTrue(streams[1].belongs(to: "9"))
    }

    func testSeriesUseSeriesIDAndCover() throws {
        let json = """
        [{"series_id":"55","name":"Show","cover":"http://img.example/c.jpg","rating":"",
          "rating_5based":4,"backdrop_path":["http://img.example/b.jpg"],"category_id":"1"}]
        """
        let series = try XtreamClient.decodeStreams(Data(json.utf8), section: .series, action: "test")
        XCTAssertEqual(series.first?.streamID, 55)
        XCTAssertEqual(series.first?.iconURL?.absoluteString, "http://img.example/c.jpg")
        XCTAssertEqual(series.first?.backdropURL?.absoluteString, "http://img.example/b.jpg")
        XCTAssertEqual(series.first?.rating, 8)
    }

    func testSeriesDetailsKeyedBySeason() throws {
        let json = """
        {"info":{"name":"Show","plot":"Things happen.","backdrop_path":"http://img.example/b.jpg"},
         "episodes":{"2":[{"id":"902","episode_num":"1","title":"Back","season":2,"container_extension":"mp4"}],
                     "1":[{"id":"802","episode_num":2,"title":"Two","season":1},
                          {"id":"801","episode_num":1,"title":"One","season":1,"info":{"duration_secs":"1500"}}]}}
        """
        let details = try JSONDecoder().decode(XtreamSeriesDetails.self, from: Data(json.utf8))
        XCTAssertEqual(details.seasons, [1, 2])
        XCTAssertEqual(details.episodesBySeason[1]?.map(\.id), ["801", "802"])
        XCTAssertEqual(details.episodesBySeason[1]?.first?.durationSeconds, 1500)
        XCTAssertEqual(details.info.plot, "Things happen.")
        XCTAssertEqual(details.info.backdropURL?.absoluteString, "http://img.example/b.jpg")
        XCTAssertEqual(
            client.episodeURL(for: details.episodesBySeason[2]![0]).absoluteString,
            "http://tv.example:8080/series/alice/s3cret/902.mp4"
        )
    }

    func testSeriesDetailsWithEmptyInfoAndEpisodes() throws {
        let json = #"{"info":[],"episodes":[]}"#
        let details = try JSONDecoder().decode(XtreamSeriesDetails.self, from: Data(json.utf8))
        XCTAssertTrue(details.seasons.isEmpty)
        XCTAssertNil(details.info.plot)
    }

    func testShortEPGDecodesBase64() throws {
        let json = """
        {"epg_listings":[
          {"id":"2","title":"\(Data("Later".utf8).base64EncodedString())","description":"",
           "start_timestamp":"2000","stop_timestamp":"3000"},
          {"id":"1","title":"\(Data("Now".utf8).base64EncodedString())","description":"\(Data("Live news".utf8).base64EncodedString())",
           "start_timestamp":"1000","stop_timestamp":"2000"},
          {"id":"3","title":"broken"}
        ]}
        """
        let listings = try JSONDecoder().decode(XtreamEPGResponse.self, from: Data(json.utf8)).listings
        XCTAssertEqual(listings.map(\.title), ["Now", "Later"])
        XCTAssertEqual(listings[0].description, "Live news")
        XCTAssertEqual(listings[0].progress(at: Date(timeIntervalSince1970: 1500)), 0.5, accuracy: 0.001)
    }

    func testEmptyJSONDetection() {
        XCTAssertTrue(XtreamClient.isEmptyJSON(Data(" [] ".utf8)))
        XCTAssertTrue(XtreamClient.isEmptyJSON(Data("null".utf8)))
        XCTAssertFalse(XtreamClient.isEmptyJSON(Data("[{}]".utf8)))
    }
}
