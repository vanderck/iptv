import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Where a playlist comes from.
public enum PlaylistSource: Sendable, Hashable {
    case remote(URL)
    case file(URL)
    case standardInput

    /// Interprets a command-line argument the way a user expects: `-` is stdin,
    /// anything with an http(s) scheme is remote, everything else is a path.
    public init(argument: String) {
        if argument == "-" {
            self = .standardInput
            return
        }
        if let url = URL(string: argument), let scheme = url.scheme?.lowercased() {
            switch scheme {
            case "http", "https":
                self = .remote(url)
                return
            case "file":
                self = .file(url)
                return
            default:
                break
            }
        }
        self = .file(URL(fileURLWithPath: (argument as NSString).expandingTildeInPath))
    }

    /// Base URL used to resolve relative entries in the playlist.
    public var baseURL: URL? {
        switch self {
        case let .remote(url), let .file(url): return url
        case .standardInput: return nil
        }
    }

    public var displayName: String {
        switch self {
        case let .remote(url): return url.absoluteString
        case let .file(url): return url.path
        case .standardInput: return "<stdin>"
        }
    }
}

public enum PlaylistLoadError: Error, Sendable {
    case httpStatus(code: Int, url: URL)
    case transport(url: URL, underlying: String)
    case fileUnreadable(path: String, underlying: String)
    case emptyResponse(source: String)
}

extension PlaylistLoadError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case let .httpStatus(code, url):
            return "The server returned HTTP \(code) for \(url.absoluteString)."
        case let .transport(url, underlying):
            return "Could not reach \(url.absoluteString): \(underlying)"
        case let .fileUnreadable(path, underlying):
            return "Could not read \(path): \(underlying)"
        case let .emptyResponse(source):
            return "\(source) returned no data."
        }
    }
}

/// Fetches playlists and hands back parsed results.
public struct PlaylistLoader: Sendable {
    /// Providers commonly reject the default URLSession agent, so send a
    /// player-shaped one unless the caller says otherwise.
    public static let defaultUserAgent =
        "VLC/3.0.20 LibVLC/3.0.20"

    public var parserOptions: M3UParser.Options
    public var timeout: TimeInterval
    public var userAgent: String
    public var extraHeaders: [String: String]

    public init(
        parserOptions: M3UParser.Options = M3UParser.Options(),
        timeout: TimeInterval = 30,
        userAgent: String = PlaylistLoader.defaultUserAgent,
        extraHeaders: [String: String] = [:]
    ) {
        self.parserOptions = parserOptions
        self.timeout = timeout
        self.userAgent = userAgent
        self.extraHeaders = extraHeaders
    }

    /// Loads and parses, throwing on fatal problems only.
    public func load(_ source: PlaylistSource) async throws -> Playlist {
        try await loadWithDiagnostics(source).playlist
    }

    /// Loads and parses, keeping the per-line diagnostics.
    public func loadWithDiagnostics(_ source: PlaylistSource) async throws -> ParseResult {
        let data = try await fetch(source)
        guard !data.isEmpty else {
            throw PlaylistLoadError.emptyResponse(source: source.displayName)
        }
        guard let text = M3UParser.decode(data) else {
            throw M3UParseError.undecodableData
        }

        var options = parserOptions
        if options.baseURL == nil { options.baseURL = source.baseURL }
        var result = M3UParser(options: options).parseWithDiagnostics(text)
        result.playlist.sourceURL = source.baseURL

        if options.strict, !result.errors.isEmpty {
            throw M3UParseError.strictFailure(result.errors)
        }
        if result.playlist.items.isEmpty {
            if result.isHLSManifest {
                throw M3UParseError.notAPlaylist(
                    reason: "this is an HLS manifest for a single stream, not a list of channels"
                )
            }
            throw M3UParseError.empty
        }
        return result
    }

    /// Retrieves the raw bytes for `source`.
    public func fetch(_ source: PlaylistSource) async throws -> Data {
        switch source {
        case let .remote(url):
            return try await fetchRemote(url)
        case let .file(url):
            do {
                return try Data(contentsOf: url)
            } catch {
                throw PlaylistLoadError.fileUnreadable(
                    path: url.path,
                    underlying: error.localizedDescription
                )
            }
        case .standardInput:
            return FileHandle.standardInput.readDataToEndOfFile()
        }
    }

    private func fetchRemote(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        for (name, value) in extraHeaders {
            request.setValue(value, forHTTPHeaderField: name)
        }

        let (data, response) = try await Self.perform(request)

        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw PlaylistLoadError.httpStatus(code: http.statusCode, url: url)
        }
        return data
    }

    /// A completion-handler `dataTask` wrapped for `async`, which behaves the
    /// same on Darwin and on corelibs-foundation.
    static func perform(
        _ request: URLRequest,
        session: URLSession = .shared
    ) async throws -> (Data, URLResponse) {
        try await withCheckedThrowingContinuation { continuation in
            let task = session.dataTask(with: request) { data, response, error in
                if let error {
                    let url = request.url ?? URL(fileURLWithPath: "/")
                    continuation.resume(
                        throwing: PlaylistLoadError.transport(
                            url: url,
                            underlying: error.localizedDescription
                        )
                    )
                    return
                }
                guard let response else {
                    let url = request.url ?? URL(fileURLWithPath: "/")
                    continuation.resume(
                        throwing: PlaylistLoadError.transport(
                            url: url,
                            underlying: "no response"
                        )
                    )
                    return
                }
                continuation.resume(returning: (data ?? Data(), response))
            }
            task.resume()
        }
    }
}
