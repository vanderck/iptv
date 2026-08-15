import Foundation

/// Serializes a `Playlist` back to extended M3U text.
///
/// Output round-trips: parsing the result of `string(for:)` yields an equal
/// playlist, which is what makes filtering and exporting safe.
public struct M3UWriter: Sendable {
    public struct Options: Sendable {
        /// Emit `#EXTGRP:` lines for entries whose group came from that tag.
        public var writeExtGroup: Bool
        /// Emit `#EXTVLCOPT:` and `#KODIPROP:` lines.
        public var writePlayerOptions: Bool
        /// Line ending to use.
        public var lineEnding: String

        public init(
            writeExtGroup: Bool = true,
            writePlayerOptions: Bool = true,
            lineEnding: String = "\n"
        ) {
            self.writeExtGroup = writeExtGroup
            self.writePlayerOptions = writePlayerOptions
            self.lineEnding = lineEnding
        }
    }

    public var options: Options

    public init(options: Options = Options()) {
        self.options = options
    }

    public func string(for playlist: Playlist) -> String {
        var lines: [String] = []

        if playlist.attributes.isEmpty {
            lines.append("#EXTM3U")
        } else {
            lines.append("#EXTM3U " + playlist.attributes.description)
        }

        if let title = playlist.title, !title.isEmpty {
            lines.append("#PLAYLIST:\(title)")
        }

        for item in playlist.items {
            var extInf = "#EXTINF:\(Self.format(duration: item.duration))"
            if !item.attributes.isEmpty {
                extInf += " " + item.attributes.description
            }
            extInf += ",\(item.title)"
            lines.append(extInf)

            if options.writeExtGroup, let group = item.extGroup, !group.isEmpty {
                lines.append("#EXTGRP:\(group)")
            }
            if let artwork = item.artworkURL, !artwork.isEmpty {
                lines.append("#EXTIMG:\(artwork)")
            }
            if options.writePlayerOptions {
                for option in item.vlcOptions {
                    lines.append("#EXTVLCOPT:\(option.key)=\(option.value)")
                }
                for property in item.kodiProperties {
                    lines.append("#KODIPROP:\(property.key)=\(property.value)")
                }
                for header in Self.headersNotCoveredByOptions(of: item) {
                    lines.append("#EXTVLCOPT:\(header.key)=\(header.value)")
                }
            }
            lines.append(item.url.absoluteString)
        }

        return lines.joined(separator: options.lineEnding) + options.lineEnding
    }

    public func write(_ playlist: Playlist, to url: URL) throws {
        try string(for: playlist).write(to: url, atomically: true, encoding: .utf8)
    }

    /// Formats durations the way players expect: `-1` for live, integers without
    /// a decimal point, and fractional seconds only when they carry information.
    static func format(duration: TimeInterval?) -> String {
        guard let duration else { return "-1" }
        if duration == duration.rounded(), abs(duration) < 1e15 {
            return String(Int(duration))
        }
        return String(format: "%.3f", duration)
    }

    /// Re-emits headers that were originally expressed as `#EXTHTTP` or Kodi
    /// properties as VLC options, so no header is silently lost on export.
    static func headersNotCoveredByOptions(of item: PlaylistItem) -> [Attribute] {
        let alreadyWritten = Set(
            item.vlcOptions.compactMap { M3UParser.headerName(forVLCOption: $0.key)?.lowercased() }
        )
        let fromKodi = Set(
            item.kodiProperties
                .flatMap { M3UParser.headers(forKodiProperty: $0).keys }
                .map { $0.lowercased() }
        )

        var result: [Attribute] = []
        for (name, value) in item.httpHeaders.sorted(by: { $0.key < $1.key }) {
            let lowered = name.lowercased()
            guard !alreadyWritten.contains(lowered), !fromKodi.contains(lowered) else { continue }
            guard let option = vlcOptionName(forHeader: name) else { continue }
            result.append(Attribute(key: option, value: value))
        }
        return result
    }

    static func vlcOptionName(forHeader name: String) -> String? {
        switch name.lowercased() {
        case "user-agent": return "http-user-agent"
        case "referer", "referrer": return "http-referrer"
        case "cookie": return "http-cookies"
        default: return nil
        }
    }
}

extension Playlist {
    /// The playlist as extended M3U text.
    public func m3uText(options: M3UWriter.Options = M3UWriter.Options()) -> String {
        M3UWriter(options: options).string(for: self)
    }
}
