import Foundation

/// One playable entry: an `#EXTINF` line plus the URI that follows it.
public struct PlaylistItem: Identifiable, Sendable {
    /// Identity for SwiftUI and other diffing views.
    ///
    /// Playlists routinely repeat `tvg-id` values (and even URLs) across
    /// entries, so identity is minted per parsed item rather than derived from
    /// the content.
    public let id: UUID

    /// Display name, taken from the text after the comma on the `#EXTINF` line.
    public var title: String

    /// Stream location. Kept as a `URL` so callers do not have to re-validate it.
    public var url: URL

    /// Runtime in seconds, or `nil` for live streams (`#EXTINF:-1`).
    public var duration: TimeInterval?

    /// Attributes declared on the `#EXTINF` line, in source order.
    public var attributes: Attributes

    /// Group from a preceding `#EXTGRP:` line, if any.
    ///
    /// `group` is the resolved value callers should use; this is the raw tag.
    public var extGroup: String?

    /// `#EXTVLCOPT:` options, in source order.
    public var vlcOptions: [Attribute]

    /// `#KODIPROP:` properties, in source order.
    public var kodiProperties: [Attribute]

    /// HTTP headers to send when opening `url`.
    ///
    /// Merged from `#EXTHTTP` JSON and the header-bearing `#EXTVLCOPT` options,
    /// since providers use the two interchangeably.
    public var httpHeaders: [String: String]

    /// Artwork from an `#EXTIMG:` line, when the playlist provides one.
    public var artworkURL: String?

    /// 1-based line number of the `#EXTINF` line (or of the URI, for bare entries).
    public var sourceLine: Int

    public init(
        id: UUID = UUID(),
        title: String,
        url: URL,
        duration: TimeInterval? = nil,
        attributes: Attributes = Attributes(),
        extGroup: String? = nil,
        vlcOptions: [Attribute] = [],
        kodiProperties: [Attribute] = [],
        httpHeaders: [String: String] = [:],
        artworkURL: String? = nil,
        sourceLine: Int = 0
    ) {
        self.id = id
        self.title = title
        self.url = url
        self.duration = duration
        self.attributes = attributes
        self.extGroup = extGroup
        self.vlcOptions = vlcOptions
        self.kodiProperties = kodiProperties
        self.httpHeaders = httpHeaders
        self.artworkURL = artworkURL
        self.sourceLine = sourceLine
    }
}

extension PlaylistItem {
    /// `true` when the entry has no fixed runtime, i.e. a live channel.
    public var isLive: Bool { duration == nil }

    /// Group used for browsing: the inline `group-title` wins over `#EXTGRP`,
    /// which matches how VLC and the common IPTV apps resolve the two.
    public var group: String? {
        if let title = attributes.groupTitle?.trimmingCharacters(in: .whitespaces), !title.isEmpty {
            return title
        }
        if let extGroup = extGroup?.trimmingCharacters(in: .whitespaces), !extGroup.isEmpty {
            return extGroup
        }
        return nil
    }

    /// Best available human-readable name, falling back through the sources a
    /// player would try before giving up and showing a URL.
    public var displayName: String {
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty { return trimmed }
        if let name = attributes.tvgName?.trimmingCharacters(in: .whitespaces), !name.isEmpty {
            return name
        }
        let lastComponent = url.lastPathComponent
        if !lastComponent.isEmpty, lastComponent != "/" { return lastComponent }
        return url.absoluteString
    }

    /// Logo URL, when the playlist supplies one that parses.
    public var logoURL: URL? {
        guard let raw = attributes.tvgLogo?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else {
            return nil
        }
        return URL(string: raw)
    }

    /// User-Agent to send when opening the stream, if the playlist overrides it.
    public var userAgent: String? {
        httpHeaders.first { $0.key.caseInsensitiveCompare("User-Agent") == .orderedSame }?.value
    }

    /// Whether the URL looks like an HLS stream, which some engines need to know up front.
    public var isHLS: Bool {
        url.pathExtension.lowercased() == "m3u8"
    }

    /// Case- and diacritic-insensitive match against the fields a user would search.
    public func matches(_ query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return true }
        let haystack = [
            displayName,
            group ?? "",
            attributes.tvgID ?? "",
            attributes.tvgName ?? "",
            url.absoluteString,
        ]
        return haystack.contains { field in
            field.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }
}

// Identity is per-instance, but equality is by content so that parsing the same
// text twice produces equal playlists.
extension PlaylistItem: Hashable {
    public static func == (lhs: PlaylistItem, rhs: PlaylistItem) -> Bool {
        lhs.title == rhs.title
            && lhs.url == rhs.url
            && lhs.duration == rhs.duration
            && lhs.attributes == rhs.attributes
            && lhs.extGroup == rhs.extGroup
            && lhs.vlcOptions == rhs.vlcOptions
            && lhs.kodiProperties == rhs.kodiProperties
            && lhs.httpHeaders == rhs.httpHeaders
            && lhs.artworkURL == rhs.artworkURL
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(title)
        hasher.combine(url)
        hasher.combine(duration)
        hasher.combine(attributes)
        hasher.combine(extGroup)
    }
}

extension PlaylistItem: CustomStringConvertible {
    public var description: String {
        if let group {
            return "\(displayName) [\(group)] — \(url.absoluteString)"
        }
        return "\(displayName) — \(url.absoluteString)"
    }
}
