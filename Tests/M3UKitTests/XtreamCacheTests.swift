import XCTest
@testable import M3UKit

final class XtreamCacheTests: XCTestCase {
    private let alice = XtreamCredentials(server: URL(string: "http://tv.example:8080")!, username: "alice", password: "s3cret")
    private let bob = XtreamCredentials(server: URL(string: "http://tv.example:8080")!, username: "bob", password: "pw")
    private var directory: URL!
    private var cache: XtreamCache!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        cache = XtreamCache(directory: directory)
    }

    override func tearDown() { try? cache.removeAll() }

    private func files() throws -> [URL] {
        try XCTUnwrap(FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }
            .filter { $0.pathExtension == "json" }
    }

    func testCatalogRoundTrip() throws {
        let catalog = XtreamCatalog(
            categories: [XtreamCategory(id: "7", name: "Télé", parentID: "1"), XtreamCategory(id: "8", name: "B")],
            streams: [
                XtreamStream(
                    section: .movies, streamID: 9, name: "Film", number: 3,
                    iconURL: URL(string: "http://img.example/a%20b.png?x=1"), backdropURL: URL(string: "http://img.example/b.jpg"),
                    categoryID: "7", categoryIDs: ["7", "8"], epgChannelID: "epg", containerExtension: "mkv",
                    rating: 7.5, plot: "Plot", genre: "Drama", releaseDate: "2020-01-01",
                    added: Date(timeIntervalSince1970: 1_700_000_000), hasArchive: true, archiveDays: 2
                ),
                XtreamStream(section: .movies, streamID: 10, name: "Bare"),
            ],
            fetchedAt: Date(timeIntervalSince1970: 1_750_000_000)
        )
        try cache.save(catalog, .movies, for: alice)
        XCTAssertEqual(cache.catalog(.movies, for: alice), catalog)
        XCTAssertNil(cache.catalog(.live, for: alice))
        XCTAssertNil(cache.catalog(.movies, for: bob), "accounts must not see each other's lists")
    }

    func testAccountRoundTrip() throws {
        let json = #"{"user_info":{"username":"alice","auth":1,"status":"Active","exp_date":"1800000000","is_trial":"1","max_connections":"2","allowed_output_formats":["ts"]},"server_info":{"url":"tv.example","port":"8080"}}"#
        let account = try JSONDecoder().decode(XtreamAccount.self, from: Data(json.utf8))
        try cache.save(account, for: alice)
        XCTAssertEqual(cache.account(for: alice), account)
    }

    func testDamagedFileReadsAsMissing() throws {
        try cache.save(XtreamCatalog(categories: [], streams: []), .live, for: alice)
        try Data("{".utf8).write(to: XCTUnwrap(files().first))
        XCTAssertNil(cache.catalog(.live, for: alice))
    }

    func testRemoveAll() throws {
        try cache.save(XtreamCatalog(categories: [], streams: []), .live, for: alice)
        try cache.removeAll()
        XCTAssertNil(cache.catalog(.live, for: alice))
        XCTAssertNoThrow(try cache.removeAll())
    }

    func testPasswordIsNotWritten() throws {
        try cache.save(XtreamCatalog(categories: [], streams: [XtreamStream(section: .live, streamID: 1, name: "One")]), .live, for: alice)
        for file in try files() {
            XCTAssertFalse(file.path.contains("s3cret"))
            XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("s3cret"))
        }
    }
}
