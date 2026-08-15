import Foundation

/// A problem found while parsing, reported with the line it came from.
public struct Diagnostic: Hashable, Sendable {
    public enum Severity: String, Sendable {
        case warning
        case error
    }

    public var severity: Severity
    /// 1-based line number in the source text.
    public var line: Int
    public var message: String

    public init(severity: Severity, line: Int, message: String) {
        self.severity = severity
        self.line = line
        self.message = message
    }
}

extension Diagnostic: CustomStringConvertible {
    public var description: String {
        "line \(line): \(severity.rawValue): \(message)"
    }
}

/// Failures that stop parsing entirely, as opposed to per-line diagnostics.
public enum M3UParseError: Error, Sendable {
    /// The text held no entries at all.
    case empty
    /// The bytes could not be decoded as text in any supported encoding.
    case undecodableData
    /// The content is not a playlist (an error page or a binary blob, usually).
    case notAPlaylist(reason: String)
    /// `Options.strict` was set and at least one error-severity diagnostic was raised.
    case strictFailure([Diagnostic])
}

extension M3UParseError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .empty:
            return "The playlist contains no entries."
        case .undecodableData:
            return "The playlist could not be decoded as UTF-8, UTF-16, or Latin-1 text."
        case let .notAPlaylist(reason):
            return "The content does not look like an M3U playlist: \(reason)"
        case let .strictFailure(diagnostics):
            let details = diagnostics.prefix(10).map(\.description).joined(separator: "\n  ")
            return "The playlist has \(diagnostics.count) problem(s):\n  \(details)"
        }
    }
}

/// Everything parsing produced: the playlist plus what went wrong along the way.
public struct ParseResult: Sendable {
    public var playlist: Playlist
    public var diagnostics: [Diagnostic]
    /// `true` when the text carried `#EXT-X-…` tags, i.e. it is an HLS
    /// manifest rather than a channel list.
    public var isHLSManifest: Bool

    public init(playlist: Playlist, diagnostics: [Diagnostic], isHLSManifest: Bool) {
        self.playlist = playlist
        self.diagnostics = diagnostics
        self.isHLSManifest = isHLSManifest
    }

    public var errors: [Diagnostic] { diagnostics.filter { $0.severity == .error } }
    public var warnings: [Diagnostic] { diagnostics.filter { $0.severity == .warning } }
}

/// Parses extended M3U playlists.
///
/// The parser is deliberately forgiving: playlists in the wild are hand-edited,
/// concatenated from several providers, and often missing their header. Rather
/// than rejecting them it keeps every entry it can build and records the rest
/// as diagnostics.
public struct M3UParser: Sendable {
    public struct Options: Sendable {
        /// Turn error-severity diagnostics into a thrown `M3UParseError`.
        public var strict: Bool
        /// Base used to resolve relative URIs; defaults to the playlist's own location.
        public var baseURL: URL?
        /// Treat URIs with no scheme as filesystem paths instead of dropping them.
        public var allowFilePaths: Bool

        public init(strict: Bool = false, baseURL: URL? = nil, allowFilePaths: Bool = true) {
            self.strict = strict
            self.baseURL = baseURL
            self.allowFilePaths = allowFilePaths
        }
    }

    public var options: Options

    public init(options: Options = Options()) {
        self.options = options
    }

    // MARK: - Entry points

    /// Parses text, throwing only on fatal problems (or on any error in strict mode).
    public func parse(_ text: String) throws -> Playlist {
        let result = parseWithDiagnostics(text)
        if options.strict, !result.errors.isEmpty {
            throw M3UParseError.strictFailure(result.errors)
        }
        if result.playlist.items.isEmpty {
            if result.isHLSManifest {
                throw M3UParseError.notAPlaylist(
                    reason: "this is an HLS manifest for a single stream, not a list of channels"
                )
            }
            if looksLikeMarkup(text) {
                throw M3UParseError.notAPlaylist(reason: "the response body is HTML or XML")
            }
            throw M3UParseError.empty
        }
        return result.playlist
    }

    /// Decodes `data` and parses it. Handles BOMs and the encodings providers actually ship.
    public func parse(data: Data) throws -> Playlist {
        guard let text = Self.decode(data) else { throw M3UParseError.undecodableData }
        return try parse(text)
    }

    /// Parses without throwing, returning partial results alongside diagnostics.
    public func parseWithDiagnostics(_ text: String) -> ParseResult {
        var playlist = Playlist(sourceURL: options.baseURL)
        var diagnostics: [Diagnostic] = []
        var isHLSManifest = false
        var pending = Pending()
        var sawHeader = false
        var sawAnyContent = false

        let stripped = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text

        // Split on any newline rather than on "\n": Swift treats CRLF as a single
        // Character, so splitting on "\n" alone leaves a CRLF playlist as one
        // enormous line. Empty subsequences are kept so line numbers stay true.
        let lines = stripped.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)

        for (offset, rawLine) in lines.enumerated() {
            let lineNumber = offset + 1
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }

            guard line.hasPrefix("#") else {
                sawAnyContent = true
                if let item = makeItem(uri: line, pending: pending, line: lineNumber, into: &diagnostics) {
                    playlist.items.append(item)
                }
                pending = Pending()
                continue
            }

            let upper = line.uppercased()
            sawAnyContent = true

            if let payload = Self.payload(after: "#EXTM3U", line: line, upper: upper) {
                sawHeader = true
                let header = Self.parseAttributes(payload)
                // Later headers can appear when playlists are concatenated; keep
                // the first one's attributes and merge in anything new.
                for attribute in header where playlist.attributes[attribute.key] == nil {
                    playlist.attributes[attribute.key] = attribute.value
                }
            } else if let payload = Self.payload(after: "#EXTINF:", line: line, upper: upper) {
                if pending.extInf != nil {
                    diagnostics.append(Diagnostic(
                        severity: .error,
                        line: pending.line,
                        message: "#EXTINF is not followed by a stream URL; entry dropped"
                    ))
                    pending = Pending()
                }
                let parsed = Self.parseExtInf(payload)
                if parsed.durationWasMalformed {
                    diagnostics.append(Diagnostic(
                        severity: .warning,
                        line: lineNumber,
                        message: "#EXTINF duration is not a number; treating the entry as live"
                    ))
                }
                pending.extInf = parsed
                pending.line = lineNumber
            } else if let payload = Self.payload(after: "#EXTGRP:", line: line, upper: upper) {
                pending.group = payload.trimmingCharacters(in: .whitespaces)
            } else if let payload = Self.payload(after: "#PLAYLIST:", line: line, upper: upper) {
                playlist.title = payload.trimmingCharacters(in: .whitespaces)
            } else if let payload = Self.payload(after: "#EXTVLCOPT:", line: line, upper: upper) {
                if let option = Self.parsePair(payload) {
                    pending.vlcOptions.append(option)
                    if let header = Self.headerName(forVLCOption: option.key) {
                        pending.headers[header] = option.value
                    }
                } else {
                    diagnostics.append(Diagnostic(
                        severity: .warning,
                        line: lineNumber,
                        message: "#EXTVLCOPT is not a key=value pair; ignored"
                    ))
                }
            } else if let payload = Self.payload(after: "#KODIPROP:", line: line, upper: upper) {
                if let property = Self.parsePair(payload) {
                    pending.kodiProperties.append(property)
                    for (name, value) in Self.headers(forKodiProperty: property) {
                        pending.headers[name] = value
                    }
                } else {
                    diagnostics.append(Diagnostic(
                        severity: .warning,
                        line: lineNumber,
                        message: "#KODIPROP is not a key=value pair; ignored"
                    ))
                }
            } else if let payload = Self.payload(after: "#EXTHTTP:", line: line, upper: upper) {
                let headers = Self.parseJSONHeaders(payload)
                if headers.isEmpty {
                    diagnostics.append(Diagnostic(
                        severity: .warning,
                        line: lineNumber,
                        message: "#EXTHTTP is not a JSON object of headers; ignored"
                    ))
                } else {
                    pending.headers.merge(headers) { _, new in new }
                }
            } else if let payload = Self.payload(after: "#EXTIMG:", line: line, upper: upper) {
                pending.artwork = payload.trimmingCharacters(in: .whitespaces)
            } else if let payload = Self.payload(after: "#EXTALBUMARTURL:", line: line, upper: upper) {
                pending.artwork = payload.trimmingCharacters(in: .whitespaces)
            } else if upper.hasPrefix("#EXT-X-") {
                isHLSManifest = true
            }
            // Anything else is a comment, and comments are not worth a diagnostic.
        }

        if pending.extInf != nil {
            diagnostics.append(Diagnostic(
                severity: .error,
                line: pending.line,
                message: "#EXTINF at end of file is not followed by a stream URL; entry dropped"
            ))
        }

        if !sawHeader, sawAnyContent, !playlist.items.isEmpty {
            diagnostics.append(Diagnostic(
                severity: .warning,
                line: 1,
                message: "missing #EXTM3U header"
            ))
        }

        return ParseResult(playlist: playlist, diagnostics: diagnostics, isHLSManifest: isHLSManifest)
    }

    // MARK: - Item assembly

    private struct Pending {
        var extInf: ExtInf?
        var line: Int = 0
        var group: String?
        var vlcOptions: [Attribute] = []
        var kodiProperties: [Attribute] = []
        var headers: [String: String] = [:]
        var artwork: String?
    }

    private func makeItem(
        uri: String,
        pending: Pending,
        line: Int,
        into diagnostics: inout [Diagnostic]
    ) -> PlaylistItem? {
        guard let url = resolveURL(uri) else {
            diagnostics.append(Diagnostic(
                severity: .error,
                line: line,
                message: "could not build a URL from \"\(uri)\"; entry dropped"
            ))
            return nil
        }

        let extInf = pending.extInf
        return PlaylistItem(
            title: extInf?.title ?? "",
            url: url,
            duration: extInf?.duration,
            attributes: extInf?.attributes ?? Attributes(),
            extGroup: pending.group,
            vlcOptions: pending.vlcOptions,
            kodiProperties: pending.kodiProperties,
            httpHeaders: pending.headers,
            artworkURL: pending.artwork,
            sourceLine: pending.extInf == nil ? line : pending.line
        )
    }

    private func resolveURL(_ raw: String) -> URL? {
        // Literal spaces are common in VOD paths and make URL(string:) fail.
        let candidate = raw.contains(" ") ? raw.replacingOccurrences(of: " ", with: "%20") : raw

        if let url = URL(string: candidate), url.scheme != nil {
            return url
        }
        if let base = options.baseURL,
           let url = URL(string: candidate, relativeTo: base)?.absoluteURL,
           url.scheme != nil {
            return url
        }
        if options.allowFilePaths, Self.looksLikeFilePath(raw) {
            return URL(fileURLWithPath: (raw as NSString).expandingTildeInPath)
        }
        return nil
    }

    /// Whether a URI with no scheme should be read as a filesystem path.
    ///
    /// Requiring a path-shaped prefix keeps garbage out: without it, an HTML
    /// error page served in place of a playlist would parse as one entry per
    /// line. Bare relative names still resolve whenever the playlist has a base
    /// URL, which is the case for every file and remote source.
    static func looksLikeFilePath(_ raw: String) -> Bool {
        if raw.hasPrefix("/") || raw.hasPrefix("./") || raw.hasPrefix("../") || raw.hasPrefix("~/") {
            return true
        }
        // Windows drive letter, e.g. C:\Media\movie.mkv
        let characters = Array(raw)
        if characters.count > 2,
           characters[0].isLetter,
           characters[1] == ":",
           characters[2] == "\\" || characters[2] == "/" {
            return true
        }
        return false
    }

    // MARK: - #EXTINF

    struct ExtInf: Sendable {
        var duration: TimeInterval?
        var attributes: Attributes
        var title: String
        var durationWasMalformed: Bool
    }

    /// Splits `#EXTINF:<duration> <attributes>,<title>`.
    ///
    /// The title may itself contain commas and the attribute values may contain
    /// both commas and the other quote character, so the split point is the
    /// first comma that is not inside quotes.
    static func parseExtInf(_ payload: String) -> ExtInf {
        var quote: Character?
        var splitIndex: String.Index?
        var index = payload.startIndex

        while index < payload.endIndex {
            let character = payload[index]
            if let open = quote {
                if character == open { quote = nil }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character == "," {
                splitIndex = index
                break
            }
            index = payload.index(after: index)
        }

        let head: Substring
        let title: String
        if let splitIndex {
            head = payload[payload.startIndex..<splitIndex]
            title = String(payload[payload.index(after: splitIndex)...])
                .trimmingCharacters(in: .whitespaces)
        } else {
            head = payload[...]
            title = ""
        }

        let headTrimmed = head.drop { $0 == " " || $0 == "\t" }
        let durationToken = headTrimmed.prefix { $0 != " " && $0 != "\t" }
        let attributeText = headTrimmed.dropFirst(durationToken.count)

        var duration: TimeInterval?
        var malformed = false
        if durationToken.isEmpty {
            malformed = true
        } else if let seconds = Double(durationToken) {
            // -1 (and anything negative) is the conventional marker for "live".
            duration = seconds < 0 ? nil : seconds
        } else {
            malformed = true
        }

        return ExtInf(
            duration: duration,
            attributes: parseAttributes(String(attributeText)),
            title: title,
            durationWasMalformed: malformed
        )
    }

    /// Scans `key="value"` pairs, tolerating single quotes and unquoted values.
    static func parseAttributes(_ text: String) -> Attributes {
        var attributes = Attributes()
        var index = text.startIndex

        func skipWhitespace() {
            while index < text.endIndex, text[index] == " " || text[index] == "\t" {
                index = text.index(after: index)
            }
        }

        while index < text.endIndex {
            skipWhitespace()
            guard index < text.endIndex else { break }

            let keyStart = index
            while index < text.endIndex, text[index] != "=", text[index] != " ", text[index] != "\t" {
                index = text.index(after: index)
            }
            let key = String(text[keyStart..<index])

            guard index < text.endIndex, text[index] == "=" else {
                // A bare token with no value: skip it rather than inventing an attribute.
                continue
            }
            index = text.index(after: index)  // consume '='

            var value = ""
            if index < text.endIndex, text[index] == "\"" || text[index] == "'" {
                let quote = text[index]
                index = text.index(after: index)
                let valueStart = index
                while index < text.endIndex, text[index] != quote {
                    index = text.index(after: index)
                }
                value = String(text[valueStart..<index])
                if index < text.endIndex { index = text.index(after: index) }  // consume closing quote
            } else {
                let valueStart = index
                while index < text.endIndex, text[index] != " ", text[index] != "\t" {
                    index = text.index(after: index)
                }
                value = String(text[valueStart..<index])
            }

            if !key.isEmpty {
                attributes[key] = value
            }
        }

        return attributes
    }

    // MARK: - Tag helpers

    static func payload(after tag: String, line: String, upper: String) -> String? {
        guard upper.hasPrefix(tag) else { return nil }
        return String(line.dropFirst(tag.count))
    }

    static func parsePair(_ text: String) -> Attribute? {
        guard let separator = text.firstIndex(of: "=") else { return nil }
        let key = String(text[text.startIndex..<separator]).trimmingCharacters(in: .whitespaces)
        let value = String(text[text.index(after: separator)...]).trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty else { return nil }
        return Attribute(key: key, value: value)
    }

    /// Maps the `#EXTVLCOPT` options that are really HTTP headers in disguise.
    static func headerName(forVLCOption key: String) -> String? {
        switch key.lowercased() {
        case "http-user-agent": return "User-Agent"
        case "http-referrer", "http-referer": return "Referer"
        case "http-cookies", "http-cookie": return "Cookie"
        default: return nil
        }
    }

    /// Extracts headers from the Kodi inputstream properties that carry them.
    static func headers(forKodiProperty property: Attribute) -> [String: String] {
        let key = property.key.lowercased()
        guard key.hasSuffix("stream_headers") || key.hasSuffix("manifest_headers") else {
            return [:]
        }
        var headers: [String: String] = [:]
        for field in property.value.split(separator: "&") {
            guard let separator = field.firstIndex(of: "=") else { continue }
            let name = String(field[field.startIndex..<separator])
            let value = String(field[field.index(after: separator)...])
            guard !name.isEmpty else { continue }
            headers[name.removingPercentEncoding ?? name] = value.removingPercentEncoding ?? value
        }
        return headers
    }

    static func parseJSONHeaders(_ text: String) -> [String: String] {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let dictionary = object as? [String: Any]
        else { return [:] }

        var headers: [String: String] = [:]
        for (key, value) in dictionary {
            if let string = value as? String {
                headers[key] = string
            } else if let number = value as? NSNumber {
                headers[key] = number.stringValue
            }
        }
        return headers
    }

    // MARK: - Decoding

    /// Decodes playlist bytes, honouring a BOM and falling back the way media
    /// tools do: UTF-8 first, then Latin-1, which never fails and keeps the
    /// ASCII backbone of the playlist readable.
    static func decode(_ data: Data) -> String? {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            let body = data.dropFirst(3)
            return String(data: body, encoding: .utf8) ?? decodeLatin1(body)
        }
        if data.starts(with: [0xFF, 0xFE]), let text = String(data: data, encoding: .utf16LittleEndian) {
            return text
        }
        if data.starts(with: [0xFE, 0xFF]), let text = String(data: data, encoding: .utf16BigEndian) {
            return text
        }
        if let text = String(data: data, encoding: .utf8) {
            return text
        }
        return decodeLatin1(data)
    }

    /// Decodes Latin-1 by hand.
    ///
    /// Every Latin-1 byte is the Unicode scalar of the same value, so this is
    /// exact — and unlike `String(data:encoding:.isoLatin1)` it does not depend
    /// on platform encoding tables, which the Swift 6 Linux Foundation no longer
    /// ships. It cannot fail, which is what makes it a usable last resort.
    static func decodeLatin1<C: Collection>(_ bytes: C) -> String where C.Element == UInt8 {
        String(String.UnicodeScalarView(bytes.map { UnicodeScalar($0) }))
    }

    private func looksLikeMarkup(_ text: String) -> Bool {
        let head = text.prefix(512).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return head.hasPrefix("<!doctype") || head.hasPrefix("<html") || head.hasPrefix("<?xml")
    }
}
