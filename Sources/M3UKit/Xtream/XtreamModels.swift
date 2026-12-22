import Foundation

// Xtream Codes panels are a family of forks, not one server, and they disagree
// about types: ids arrive as `1` or `"1"`, ratings as `7.5`, `"7.5"`, or `""`,
// and empty collections as `[]` where an object was expected. Every model here
// decodes through the lenient helpers at the bottom of the file, so one odd
// field never costs the user the whole category.

/// Login details for an Xtream Codes server.
public struct XtreamCredentials: Hashable, Sendable, Codable {
    /// Server root, e.g. `http://provider.example:8080`. Any path is kept, so
    /// panels mounted under a prefix still work.
    public var server: URL
    public var username: String
    public var password: String

    public init(server: URL, username: String, password: String) {
        self.server = server
        self.username = username
        self.password = password
    }

    /// Accepts what users actually paste: a bare host, a host with port, a URL
    /// with a trailing slash, or a full `get.php?username=…&password=…` link.
    public init?(server rawServer: String, username: String = "", password: String = "") {
        var text = rawServer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "http://" + text }
        guard var components = URLComponents(string: text), components.host != nil else {
            return nil
        }

        var user = username
        var pass = password
        let query = components.queryItems ?? []
        if user.isEmpty, let value = query.first(where: { $0.name == "username" })?.value {
            user = value
        }
        if pass.isEmpty, let value = query.first(where: { $0.name == "password" })?.value {
            pass = value
        }
        components.query = nil
        components.fragment = nil

        // Drop a pasted endpoint so only the panel root remains.
        var path = components.path
        for endpoint in ["/get.php", "/player_api.php", "/xmltv.php"] where path.hasSuffix(endpoint) {
            path.removeLast(endpoint.count)
        }
        while path.hasSuffix("/") { path.removeLast() }
        components.path = path

        guard let url = components.url, !user.isEmpty else { return nil }
        self.init(server: url, username: user, password: pass)
    }
}

// MARK: - Account

public struct XtreamAccount: Sendable, Hashable {
    public var username: String
    public var status: String
    public var isAuthenticated: Bool
    public var expiresAt: Date?
    public var isTrial: Bool
    public var activeConnections: Int?
    public var maxConnections: Int?
    public var allowedOutputFormats: [String]

    public var serverURL: String?
    public var serverPort: String?
    public var httpsPort: String?
    public var serverProtocol: String?
    public var timezone: String?

    /// The container to request for live streams: HLS when the panel offers
    /// it, because AVFoundation cannot play raw MPEG-TS over HTTP.
    public var preferredLiveFormat: String {
        if allowedOutputFormats.isEmpty || allowedOutputFormats.contains("m3u8") { return "m3u8" }
        return allowedOutputFormats.first ?? "ts"
    }
}

extension XtreamAccount: Decodable {
    private enum Root: String, CodingKey { case userInfo = "user_info", serverInfo = "server_info" }
    private enum User: String, CodingKey {
        case username, status, auth
        case expDate = "exp_date", isTrial = "is_trial"
        case activeCons = "active_cons", maxConnections = "max_connections"
        case allowedOutputFormats = "allowed_output_formats"
    }
    private enum Server: String, CodingKey {
        case url, port, httpsPort = "https_port", serverProtocol = "server_protocol", timezone
    }

    public init(from decoder: Decoder) throws {
        let root = try decoder.container(keyedBy: Root.self)
        let user = try root.nestedContainer(keyedBy: User.self, forKey: .userInfo)
        username = user.lenientString(.username) ?? ""
        status = user.lenientString(.status) ?? ""
        isAuthenticated = user.lenientBool(.auth) ?? false
        expiresAt = user.lenientDouble(.expDate).map { Date(timeIntervalSince1970: $0) }
        isTrial = user.lenientBool(.isTrial) ?? false
        activeConnections = user.lenientInt(.activeCons)
        maxConnections = user.lenientInt(.maxConnections)
        allowedOutputFormats = (try? user.decode([String].self, forKey: .allowedOutputFormats)) ?? []

        if let server = try? root.nestedContainer(keyedBy: Server.self, forKey: .serverInfo) {
            serverURL = server.lenientString(.url)
            serverPort = server.lenientString(.port)
            httpsPort = server.lenientString(.httpsPort)
            serverProtocol = server.lenientString(.serverProtocol)
            timezone = server.lenientString(.timezone)
        }
    }
}

/// Writes the panel's own shape, so that `init(from:)` reads it back.
extension XtreamAccount: Encodable {
    public func encode(to encoder: Encoder) throws {
        var root = encoder.container(keyedBy: Root.self)
        var user = root.nestedContainer(keyedBy: User.self, forKey: .userInfo)
        try user.encode(username, forKey: .username)
        try user.encode(status, forKey: .status)
        try user.encode(isAuthenticated ? 1 : 0, forKey: .auth)
        try user.encodeIfPresent(expiresAt?.timeIntervalSince1970, forKey: .expDate)
        try user.encode(isTrial ? 1 : 0, forKey: .isTrial)
        try user.encodeIfPresent(activeConnections, forKey: .activeCons)
        try user.encodeIfPresent(maxConnections, forKey: .maxConnections)
        try user.encode(allowedOutputFormats, forKey: .allowedOutputFormats)

        var server = root.nestedContainer(keyedBy: Server.self, forKey: .serverInfo)
        try server.encodeIfPresent(serverURL, forKey: .url)
        try server.encodeIfPresent(serverPort, forKey: .port)
        try server.encodeIfPresent(httpsPort, forKey: .httpsPort)
        try server.encodeIfPresent(serverProtocol, forKey: .serverProtocol)
        try server.encodeIfPresent(timezone, forKey: .timezone)
    }
}

// MARK: - Catalog

/// Which of the three Xtream catalogs a category or stream belongs to.
public enum XtreamSection: String, Sendable, Hashable, CaseIterable, Codable {
    case live
    case movies
    case series

    var categoriesAction: String {
        switch self {
        case .live: return "get_live_categories"
        case .movies: return "get_vod_categories"
        case .series: return "get_series_categories"
        }
    }

    var streamsAction: String {
        switch self {
        case .live: return "get_live_streams"
        case .movies: return "get_vod_streams"
        case .series: return "get_series"
        }
    }

    /// Path segment used in stream URLs.
    var pathComponent: String {
        switch self {
        case .live: return "live"
        case .movies: return "movie"
        case .series: return "series"
        }
    }
}

public struct XtreamCategory: Sendable, Hashable, Identifiable, Codable {
    public var id: String
    public var name: String
    public var parentID: String?

    public init(id: String, name: String, parentID: String? = nil) {
        self.id = id
        self.name = name
        self.parentID = parentID
    }

    private enum Keys: String, CodingKey {
        case id = "category_id", name = "category_name", parentID = "parent_id"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        id = c.lenientString(.id) ?? ""
        name = c.lenientString(.name) ?? "Untitled"
        parentID = c.lenientString(.parentID)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(parentID, forKey: .parentID)
    }
}

/// A live channel, a movie, or a series, as listed in a catalog.
///
/// The three list endpoints return near-identical shapes, so one type covers
/// them; `section` says which it came from.
///
/// `Codable` is for our own cache; panel replies go through
/// `decode(from:section:)`, which copes with their inconsistencies.
public struct XtreamStream: Sendable, Hashable, Identifiable, Codable {
    public var section: XtreamSection
    /// `stream_id` for live and movies, `series_id` for series.
    public var streamID: Int
    public var name: String
    public var number: Int?
    public var iconURL: URL?
    public var backdropURL: URL?
    public var categoryID: String?
    public var categoryIDs: [String]
    public var epgChannelID: String?
    public var containerExtension: String?
    public var rating: Double?
    public var plot: String?
    public var genre: String?
    public var releaseDate: String?
    public var added: Date?
    public var hasArchive: Bool
    public var archiveDays: Int?

    public var id: String { "\(section.rawValue)-\(streamID)" }

    public init(
        section: XtreamSection,
        streamID: Int,
        name: String,
        number: Int? = nil,
        iconURL: URL? = nil,
        backdropURL: URL? = nil,
        categoryID: String? = nil,
        categoryIDs: [String] = [],
        epgChannelID: String? = nil,
        containerExtension: String? = nil,
        rating: Double? = nil,
        plot: String? = nil,
        genre: String? = nil,
        releaseDate: String? = nil,
        added: Date? = nil,
        hasArchive: Bool = false,
        archiveDays: Int? = nil
    ) {
        self.section = section
        self.streamID = streamID
        self.name = name
        self.number = number
        self.iconURL = iconURL
        self.backdropURL = backdropURL
        self.categoryID = categoryID
        self.categoryIDs = categoryIDs
        self.epgChannelID = epgChannelID
        self.containerExtension = containerExtension
        self.rating = rating
        self.plot = plot
        self.genre = genre
        self.releaseDate = releaseDate
        self.added = added
        self.hasArchive = hasArchive
        self.archiveDays = archiveDays
    }

    /// Whether `categoryID` (or any of the secondary ids) is `category`.
    public func belongs(to category: String) -> Bool {
        categoryID == category || categoryIDs.contains(category)
    }
}

extension XtreamStream {
    private enum Keys: String, CodingKey {
        case streamID = "stream_id", seriesID = "series_id"
        case name, title, num
        case streamIcon = "stream_icon", cover, backdropPath = "backdrop_path"
        case categoryID = "category_id", categoryIDs = "category_ids"
        case epgChannelID = "epg_channel_id"
        case containerExtension = "container_extension"
        case rating, rating5 = "rating_5based"
        case plot, genre, releaseDate, releaseDateAlt = "release_date"
        case added, lastModified = "last_modified"
        case tvArchive = "tv_archive", tvArchiveDuration = "tv_archive_duration"
    }

    /// Decodes one catalog entry; returns `nil` for entries with no usable id,
    /// which some panels emit as placeholders.
    static func decode(from decoder: Decoder, section: XtreamSection) throws -> XtreamStream? {
        let c = try decoder.container(keyedBy: Keys.self)
        let idKey: Keys = section == .series ? .seriesID : .streamID
        guard let id = c.lenientInt(idKey) else { return nil }

        let name = c.lenientString(.name) ?? c.lenientString(.title) ?? "Untitled"
        let icon = c.lenientString(section == .series ? .cover : .streamIcon)
            ?? c.lenientString(.streamIcon) ?? c.lenientString(.cover)

        var rating = c.lenientDouble(.rating)
        if rating == nil || rating == 0, let fiveBased = c.lenientDouble(.rating5), fiveBased > 0 {
            rating = fiveBased * 2
        }

        let categoryIDs = (try? c.decode([LenientString].self, forKey: .categoryIDs))?
            .compactMap(\.value) ?? []

        return XtreamStream(
            section: section,
            streamID: id,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            number: c.lenientInt(.num),
            iconURL: icon.flatMap(URL.lenient),
            backdropURL: c.lenientStringArray(.backdropPath).first.flatMap(URL.lenient),
            categoryID: c.lenientString(.categoryID),
            categoryIDs: categoryIDs,
            epgChannelID: c.lenientString(.epgChannelID),
            containerExtension: c.lenientString(.containerExtension),
            rating: rating.flatMap { $0 > 0 ? $0 : nil },
            plot: c.lenientString(.plot),
            genre: c.lenientString(.genre),
            releaseDate: c.lenientString(.releaseDate) ?? c.lenientString(.releaseDateAlt),
            added: (c.lenientDouble(.added) ?? c.lenientDouble(.lastModified))
                .map { Date(timeIntervalSince1970: $0) },
            hasArchive: c.lenientBool(.tvArchive) ?? false,
            archiveDays: c.lenientInt(.tvArchiveDuration)
        )
    }
}

/// Decodes a catalog array, skipping entries that do not decode rather than
/// failing the whole list.
struct XtreamStreamList: Decodable {
    var streams: [XtreamStream]

    static let sectionKey = CodingUserInfoKey(rawValue: "XtreamSection")!

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var streams: [XtreamStream] = []
        if let count = container.count { streams.reserveCapacity(count) }
        while !container.isAtEnd {
            if let stream = try container.decode(Entry.self).stream { streams.append(stream) }
        }
        self.streams = streams
    }

    /// Decodes in place rather than holding on to the decoder, which is only
    /// valid for the duration of `init(from:)`.
    private struct Entry: Decodable {
        var stream: XtreamStream?
        init(from decoder: Decoder) throws {
            let section = decoder.userInfo[XtreamStreamList.sectionKey] as? XtreamSection ?? .live
            stream = (try? XtreamStream.decode(from: decoder, section: section)) ?? nil
        }
    }
}

// MARK: - Details

/// Extra metadata from `get_vod_info` / `get_series_info`.
public struct XtreamMediaInfo: Sendable, Hashable {
    public var plot: String?
    public var cast: String?
    public var director: String?
    public var genre: String?
    public var releaseDate: String?
    public var duration: String?
    public var rating: Double?
    public var posterURL: URL?
    public var backdropURL: URL?
    public var youtubeTrailer: String?

    public init(
        plot: String? = nil, cast: String? = nil, director: String? = nil,
        genre: String? = nil, releaseDate: String? = nil, duration: String? = nil,
        rating: Double? = nil, posterURL: URL? = nil, backdropURL: URL? = nil,
        youtubeTrailer: String? = nil
    ) {
        self.plot = plot
        self.cast = cast
        self.director = director
        self.genre = genre
        self.releaseDate = releaseDate
        self.duration = duration
        self.rating = rating
        self.posterURL = posterURL
        self.backdropURL = backdropURL
        self.youtubeTrailer = youtubeTrailer
    }
}

extension XtreamMediaInfo: Decodable {
    private enum Keys: String, CodingKey {
        case plot, description, cast, actors, director, genre
        case releaseDate = "releasedate", releaseDateAlt = "release_date"
        case duration, rating
        case movieImage = "movie_image", cover, coverBig = "cover_big"
        case backdropPath = "backdrop_path"
        case youtubeTrailer = "youtube_trailer"
    }

    public init(from decoder: Decoder) throws {
        // Panels with no metadata send `"info": []` instead of an object.
        guard let c = try? decoder.container(keyedBy: Keys.self) else {
            self.init()
            return
        }
        let poster = c.lenientString(.movieImage) ?? c.lenientString(.coverBig) ?? c.lenientString(.cover)
        self.init(
            plot: c.lenientString(.plot) ?? c.lenientString(.description),
            cast: c.lenientString(.cast) ?? c.lenientString(.actors),
            director: c.lenientString(.director),
            genre: c.lenientString(.genre),
            releaseDate: c.lenientString(.releaseDate) ?? c.lenientString(.releaseDateAlt),
            duration: c.lenientString(.duration),
            rating: c.lenientDouble(.rating).flatMap { $0 > 0 ? $0 : nil },
            posterURL: poster.flatMap(URL.lenient),
            backdropURL: c.lenientStringArray(.backdropPath).first.flatMap(URL.lenient),
            youtubeTrailer: c.lenientString(.youtubeTrailer)
        )
    }
}

public struct XtreamMovieDetails: Sendable, Hashable, Decodable {
    public var info: XtreamMediaInfo
    public var containerExtension: String?

    private enum Keys: String, CodingKey { case info, movieData = "movie_data" }
    private enum MovieData: String, CodingKey { case containerExtension = "container_extension" }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        info = (try? c.decode(XtreamMediaInfo.self, forKey: .info)) ?? XtreamMediaInfo()
        containerExtension = (try? c.nestedContainer(keyedBy: MovieData.self, forKey: .movieData))?
            .lenientString(.containerExtension)
    }
}

public struct XtreamEpisode: Sendable, Hashable, Identifiable {
    /// The episode's stream id, used to build its playback URL.
    public var id: String
    public var season: Int
    public var episodeNumber: Int
    public var title: String
    public var containerExtension: String?
    public var plot: String?
    public var durationSeconds: Int?
    public var imageURL: URL?
    public var rating: Double?
}

extension XtreamEpisode: Decodable {
    private enum Keys: String, CodingKey {
        case id, season, episodeNum = "episode_num", title
        case containerExtension = "container_extension", info
    }
    private enum Info: String, CodingKey {
        case plot, durationSecs = "duration_secs", movieImage = "movie_image", rating
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        id = c.lenientString(.id) ?? ""
        season = c.lenientInt(.season) ?? 0
        episodeNumber = c.lenientInt(.episodeNum) ?? 0
        title = c.lenientString(.title) ?? "Episode \(episodeNumber)"
        containerExtension = c.lenientString(.containerExtension)
        let info = try? c.nestedContainer(keyedBy: Info.self, forKey: .info)
        plot = info?.lenientString(.plot)
        durationSeconds = info?.lenientInt(.durationSecs)
        imageURL = info?.lenientString(.movieImage).flatMap(URL.lenient)
        rating = info?.lenientDouble(.rating).flatMap { $0 > 0 ? $0 : nil }
    }
}

public struct XtreamSeriesDetails: Sendable, Hashable, Decodable {
    public var info: XtreamMediaInfo
    /// Episodes keyed by season number, each season sorted by episode.
    public var episodesBySeason: [Int: [XtreamEpisode]]

    public var seasons: [Int] { episodesBySeason.keys.sorted() }

    public init(info: XtreamMediaInfo = XtreamMediaInfo(), episodesBySeason: [Int: [XtreamEpisode]] = [:]) {
        self.info = info
        self.episodesBySeason = episodesBySeason
    }

    private enum Keys: String, CodingKey { case info, episodes }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        info = (try? c.decode(XtreamMediaInfo.self, forKey: .info)) ?? XtreamMediaInfo()

        // `episodes` is normally `{"1": [...], "2": [...]}`, but some panels
        // send a bare array of seasons, and empty series send `[]`.
        var grouped: [Int: [XtreamEpisode]] = [:]
        if let keyed = try? c.decode([String: [LenientEpisode]].self, forKey: .episodes) {
            for (key, list) in keyed {
                let episodes = list.compactMap(\.episode)
                let season = Int(key) ?? episodes.first?.season ?? 0
                grouped[season, default: []].append(contentsOf: episodes)
            }
        } else if let nested = try? c.decode([[LenientEpisode]].self, forKey: .episodes) {
            for list in nested {
                for episode in list.compactMap(\.episode) {
                    grouped[episode.season, default: []].append(episode)
                }
            }
        }
        episodesBySeason = grouped.mapValues { $0.sorted { $0.episodeNumber < $1.episodeNumber } }
    }

    private struct LenientEpisode: Decodable {
        var episode: XtreamEpisode?
        init(from decoder: Decoder) throws {
            episode = try? XtreamEpisode(from: decoder)
        }
    }
}

/// One programme from `get_short_epg`.
public struct XtreamProgramme: Sendable, Hashable, Identifiable {
    public var id: String
    public var title: String
    public var description: String
    public var start: Date
    public var end: Date

    public init(id: String, title: String, description: String, start: Date, end: Date) {
        self.id = id
        self.title = title
        self.description = description
        self.start = start
        self.end = end
    }

    /// Fraction of the programme that has aired at `date`, clamped to 0…1.
    public func progress(at date: Date = Date()) -> Double {
        let length = end.timeIntervalSince(start)
        guard length > 0 else { return 0 }
        return min(max(date.timeIntervalSince(start) / length, 0), 1)
    }
}

extension XtreamProgramme: Decodable {
    private enum Keys: String, CodingKey {
        case id, title, description, start, end
        case startTimestamp = "start_timestamp", stopTimestamp = "stop_timestamp"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        id = c.lenientString(.id) ?? UUID().uuidString
        // Titles and descriptions are base64 in every panel we have seen; fall
        // back to the raw text for the ones that do not bother.
        title = Self.decodeBase64(c.lenientString(.title)) ?? ""
        description = Self.decodeBase64(c.lenientString(.description)) ?? ""

        guard let start = c.lenientDouble(.startTimestamp).map(Date.init(timeIntervalSince1970:))
                ?? Self.parseDate(c.lenientString(.start)),
              let end = c.lenientDouble(.stopTimestamp).map(Date.init(timeIntervalSince1970:))
                ?? Self.parseDate(c.lenientString(.end))
        else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: c.codingPath, debugDescription: "programme has no usable times")
            )
        }
        self.start = start
        self.end = end
    }

    static func decodeBase64(_ text: String?) -> String? {
        guard let text else { return nil }
        if let data = Data(base64Encoded: text), let decoded = String(data: data, encoding: .utf8) {
            return decoded
        }
        return text
    }

    private static func parseDate(_ text: String?) -> Date? {
        guard let text else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.date(from: text)
    }
}

struct XtreamEPGResponse: Decodable {
    var listings: [XtreamProgramme]

    private enum Keys: String, CodingKey { case epgListings = "epg_listings" }
    private struct LenientProgramme: Decodable {
        var programme: XtreamProgramme?
        init(from decoder: Decoder) throws { programme = try? XtreamProgramme(from: decoder) }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        listings = ((try? c.decode([LenientProgramme].self, forKey: .epgListings)) ?? [])
            .compactMap(\.programme)
            .sorted { $0.start < $1.start }
    }
}

// MARK: - Lenient decoding

/// A string that also accepts numbers and booleans, and `nil` for anything else.
struct LenientString: Decodable {
    var value: String?
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let string = try? c.decode(String.self) {
            value = string
        } else if let int = try? c.decode(Int.self) {
            value = String(int)
        } else if let double = try? c.decode(Double.self) {
            value = String(double)
        } else if let bool = try? c.decode(Bool.self) {
            value = bool ? "1" : "0"
        } else {
            value = nil
        }
    }
}

extension KeyedDecodingContainer {
    /// The value as a non-empty, trimmed string, whatever JSON type it arrived as.
    func lenientString(_ key: Key) -> String? {
        guard let raw = (try? decodeIfPresent(LenientString.self, forKey: key))?.value else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed == "null" ? nil : trimmed
    }

    func lenientDouble(_ key: Key) -> Double? {
        lenientString(key).flatMap { Double($0) }
    }

    func lenientInt(_ key: Key) -> Int? {
        guard let text = lenientString(key) else { return nil }
        return Int(text) ?? Double(text).flatMap { $0.isFinite ? Int($0) : nil }
    }

    func lenientBool(_ key: Key) -> Bool? {
        guard let text = lenientString(key)?.lowercased() else { return nil }
        switch text {
        case "1", "true", "yes": return true
        case "0", "false", "no": return false
        default: return Int(text).map { $0 != 0 }
        }
    }

    /// A string or an array of strings, as `backdrop_path` arrives either way.
    func lenientStringArray(_ key: Key) -> [String] {
        if let list = try? decodeIfPresent([LenientString].self, forKey: key) {
            return list.compactMap(\.value).filter { !$0.isEmpty }
        }
        return lenientString(key).map { [$0] } ?? []
    }
}

extension URL {
    /// Artwork URLs from panels are often unescaped; try hard before giving up.
    static func lenient(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let url = URL(string: trimmed), url.scheme != nil { return url }
        if let escaped = trimmed.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed),
           let url = URL(string: escaped), url.scheme != nil {
            return url
        }
        return nil
    }
}
