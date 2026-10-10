import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum XtreamError: Error, Sendable, Equatable {
    /// The server answered, but rejected the username or password.
    case notAuthenticated
    /// The account exists but is expired, banned, or disabled.
    case accountInactive(status: String)
    case httpStatus(code: Int)
    case transport(String)
    /// The response was not the JSON the endpoint promises — usually an HTML
    /// error page from a proxy or a panel that is down.
    case unexpectedResponse(action: String, detail: String)
}

extension XtreamError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .notAuthenticated:
            return "The server rejected that username and password."
        case let .accountInactive(status):
            return "This account is \(status.lowercased())."
        case let .httpStatus(code):
            return "The server returned HTTP \(code)."
        case let .transport(message):
            return "Could not reach the server: \(message)"
        case let .unexpectedResponse(action, detail):
            return "The server sent an unexpected reply to \(action): \(detail)"
        }
    }
}

/// A client for the Xtream Codes `player_api.php` interface.
///
/// The API is a single endpoint keyed by `action`, authenticated with the
/// username and password in the query string. Stream URLs are built locally
/// from the same credentials, so playback needs no extra round trip.
public struct XtreamClient: Sendable {
    public var credentials: XtreamCredentials
    public var timeout: TimeInterval
    public var userAgent: String

    public init(
        credentials: XtreamCredentials,
        timeout: TimeInterval = 30,
        userAgent: String = PlaylistLoader.defaultUserAgent
    ) {
        self.credentials = credentials
        self.timeout = timeout
        self.userAgent = userAgent
    }

    // MARK: - Endpoints

    /// Logs in and returns the account, throwing when the login is refused.
    public func authenticate() async throws -> XtreamAccount {
        let account = try await request(XtreamAccount.self, action: nil)
        guard account.isAuthenticated else { throw XtreamError.notAuthenticated }
        let status = account.status.lowercased()
        if !status.isEmpty, status != "active" {
            throw XtreamError.accountInactive(status: account.status)
        }
        return account
    }

    public func categories(_ section: XtreamSection) async throws -> [XtreamCategory] {
        // Empty catalogs come back as `[]`, `{}`, or `null` depending on the panel.
        let data = try await fetch(action: section.categoriesAction)
        if Self.isEmptyJSON(data) { return [] }
        return try decode([XtreamCategory].self, from: data, action: section.categoriesAction)
    }

    /// Every stream in a section, or only those in `categoryID`.
    public func streams(_ section: XtreamSection, categoryID: String? = nil) async throws -> [XtreamStream] {
        var extra: [URLQueryItem] = []
        if let categoryID { extra.append(URLQueryItem(name: "category_id", value: categoryID)) }
        let data = try await fetch(action: section.streamsAction, extra: extra)
        if Self.isEmptyJSON(data) { return [] }
        return try Self.decodeStreams(data, section: section, action: section.streamsAction)
    }

    public func movieDetails(id: Int) async throws -> XtreamMovieDetails {
        try await request(
            XtreamMovieDetails.self,
            action: "get_vod_info",
            extra: [URLQueryItem(name: "vod_id", value: String(id))]
        )
    }

    public func seriesDetails(id: Int) async throws -> XtreamSeriesDetails {
        try await request(
            XtreamSeriesDetails.self,
            action: "get_series_info",
            extra: [URLQueryItem(name: "series_id", value: String(id))]
        )
    }

    /// The next few programmes on a live channel.
    public func shortEPG(streamID: Int, limit: Int = 4) async throws -> [XtreamProgramme] {
        let response = try await request(
            XtreamEPGResponse.self,
            action: "get_short_epg",
            extra: [
                URLQueryItem(name: "stream_id", value: String(streamID)),
                URLQueryItem(name: "limit", value: String(limit)),
            ]
        )
        return response.listings
    }

    // MARK: - URLs

    /// The API URL for `action`, with credentials attached.
    public func apiURL(action: String?, extra: [URLQueryItem] = []) -> URL {
        var components = URLComponents(
            url: credentials.server.appendingPathComponent("player_api.php"),
            resolvingAgainstBaseURL: false
        )!
        var items = [
            URLQueryItem(name: "username", value: credentials.username),
            URLQueryItem(name: "password", value: credentials.password),
        ]
        if let action { items.append(URLQueryItem(name: "action", value: action)) }
        components.queryItems = items + extra
        return components.url!
    }

    /// The panel's own M3U export, for players that only speak M3U.
    public var playlistURL: URL {
        var components = URLComponents(
            url: credentials.server.appendingPathComponent("get.php"),
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = [
            URLQueryItem(name: "username", value: credentials.username),
            URLQueryItem(name: "password", value: credentials.password),
            URLQueryItem(name: "type", value: "m3u_plus"),
            URLQueryItem(name: "output", value: "m3u8"),
        ]
        return components.url!
    }

    /// Playback URL for a live channel or movie.
    ///
    /// `format` is the container to request; for live streams it should come
    /// from `XtreamAccount.preferredLiveFormat`, for movies from the stream's
    /// own `containerExtension`.
    public func streamURL(for stream: XtreamStream, format: String? = nil) -> URL {
        let ext: String
        switch stream.section {
        case .live: ext = format ?? "m3u8"
        case .movies, .series: ext = format ?? stream.containerExtension ?? "mp4"
        }
        return mediaURL(section: stream.section, id: String(stream.streamID), extension: ext)
    }

    public func episodeURL(for episode: XtreamEpisode) -> URL {
        mediaURL(section: .series, id: episode.id, extension: episode.containerExtension ?? "mp4")
    }

    private func mediaURL(section: XtreamSection, id: String, extension ext: String) -> URL {
        credentials.server
            .appendingPathComponent(section.pathComponent)
            .appendingPathComponent(credentials.username)
            .appendingPathComponent(credentials.password)
            .appendingPathComponent("\(id).\(ext)")
    }

    /// A `PlaylistItem` for a live channel or movie, so the existing playback
    /// engines can play Xtream content unchanged.
    public func playlistItem(for stream: XtreamStream, format: String? = nil) -> PlaylistItem {
        var attributes = Attributes()
        attributes["tvg-id"] = stream.epgChannelID
        attributes["tvg-logo"] = stream.iconURL?.absoluteString
        return PlaylistItem(
            title: stream.name,
            url: streamURL(for: stream, format: format),
            duration: stream.section == .live ? nil : 0,
            attributes: attributes,
            httpHeaders: ["User-Agent": userAgent]
        )
    }

    public func playlistItem(for episode: XtreamEpisode, seriesName: String) -> PlaylistItem {
        let label = String(format: "S%02dE%02d", episode.season, episode.episodeNumber)
        return PlaylistItem(
            title: "\(seriesName) · \(label) · \(episode.title)",
            url: episodeURL(for: episode),
            duration: episode.durationSeconds.map(TimeInterval.init) ?? 0,
            httpHeaders: ["User-Agent": userAgent]
        )
    }

    // MARK: - Transport

    private func request<T: Decodable>(
        _ type: T.Type,
        action: String?,
        extra: [URLQueryItem] = []
    ) async throws -> T {
        let data = try await fetch(action: action, extra: extra)
        return try decode(type, from: data, action: action ?? "login")
    }

    private func fetch(action: String?, extra: [URLQueryItem] = []) async throws -> Data {
        var request = URLRequest(url: apiURL(action: action, extra: extra))
        request.timeoutInterval = timeout
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await PlaylistLoader.perform(request)
        } catch let PlaylistLoadError.transport(_, underlying) {
            throw XtreamError.transport(underlying)
        }
        if let http = response as? HTTPURLResponse {
            // Some panels answer a bad login with 401/403 rather than auth: 0.
            if http.statusCode == 401 || http.statusCode == 403 { throw XtreamError.notAuthenticated }
            guard (200...299).contains(http.statusCode) else {
                throw XtreamError.httpStatus(code: http.statusCode)
            }
        }
        return data
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data, action: String) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw XtreamError.unexpectedResponse(action: action, detail: Self.describe(data, error))
        }
    }

    static func decodeStreams(_ data: Data, section: XtreamSection, action: String) throws -> [XtreamStream] {
        let decoder = JSONDecoder()
        decoder.userInfo[XtreamStreamList.sectionKey] = section
        do {
            return try decoder.decode(XtreamStreamList.self, from: data).streams
        } catch {
            throw XtreamError.unexpectedResponse(action: action, detail: describe(data, error))
        }
    }

    static func isEmptyJSON(_ data: Data) -> Bool {
        let text = String(decoding: data.prefix(16), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty || text == "[]" || text == "{}" || text == "null"
    }

    private static func describe(_ data: Data, _ error: Error) -> String {
        let head = String(decoding: data.prefix(64), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if head.hasPrefix("<") { return "an HTML page instead of JSON" }
        if head.isEmpty { return "an empty body" }
        if case let DecodingError.dataCorrupted(context) = error { return context.debugDescription }
        return String(describing: error)
    }
}
