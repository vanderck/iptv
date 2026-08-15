import Foundation

/// A parsed M3U playlist.
public struct Playlist: Hashable, Sendable {
    /// Attributes declared on the `#EXTM3U` header line (`x-tvg-url`, `refresh`, …).
    public var attributes: Attributes

    /// Playlist name from a `#PLAYLIST:` line, when present.
    public var title: String?

    /// Entries, in source order.
    public var items: [PlaylistItem]

    /// Where the playlist was loaded from, used to resolve relative URIs.
    public var sourceURL: URL?

    public init(
        attributes: Attributes = Attributes(),
        title: String? = nil,
        items: [PlaylistItem] = [],
        sourceURL: URL? = nil
    ) {
        self.attributes = attributes
        self.title = title
        self.items = items
        self.sourceURL = sourceURL
    }
}

extension Playlist: RandomAccessCollection {
    public typealias Element = PlaylistItem
    public typealias Index = Int

    public var startIndex: Int { items.startIndex }
    public var endIndex: Int { items.endIndex }

    public subscript(position: Int) -> PlaylistItem {
        get { items[position] }
        set { items[position] = newValue }
    }

    public func index(after i: Int) -> Int { items.index(after: i) }
    public func index(before i: Int) -> Int { items.index(before: i) }
}

extension Playlist {
    /// XMLTV guide URLs advertised by the playlist header.
    ///
    /// Providers spell this several ways and may list more than one URL,
    /// comma-separated, in a single attribute.
    public var epgURLs: [URL] {
        let raw = [
            attributes["x-tvg-url"],
            attributes["url-tvg"],
            attributes["tvg-url"],
        ].compactMap { $0 }

        var seen = Set<String>()
        var result: [URL] = []
        for candidate in raw {
            for piece in candidate.split(separator: ",") {
                let trimmed = piece.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
                if let url = URL(string: trimmed) { result.append(url) }
            }
        }
        return result
    }

    /// Distinct group names in first-appearance order.
    public var groups: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in items {
            guard let group = item.group, seen.insert(group).inserted else { continue }
            result.append(group)
        }
        return result
    }

    /// Number of entries per group, keyed by group name. Ungrouped entries are omitted.
    public var groupCounts: [String: Int] {
        var counts: [String: Int] = [:]
        for item in items {
            guard let group = item.group else { continue }
            counts[group, default: 0] += 1
        }
        return counts
    }

    /// Entries that belong to `group`, compared case-insensitively.
    public func items(inGroup group: String) -> [PlaylistItem] {
        items.filter { $0.group?.caseInsensitiveCompare(group) == .orderedSame }
    }

    /// Entries matching a free-text query across name, group, EPG id, and URL.
    public func search(_ query: String) -> [PlaylistItem] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return items }
        return items.filter { $0.matches(trimmed) }
    }

    /// A copy holding only the entries that satisfy `predicate`.
    public func filtered(_ predicate: (PlaylistItem) -> Bool) -> Playlist {
        var copy = self
        copy.items = items.filter(predicate)
        return copy
    }

    /// A copy with entries sorted by group, then by display name.
    public func sortedByGroupAndName() -> Playlist {
        var copy = self
        copy.items = items.sorted { lhs, rhs in
            let lhsGroup = lhs.group ?? "\u{10FFFF}"  // ungrouped sorts last
            let rhsGroup = rhs.group ?? "\u{10FFFF}"
            if lhsGroup.caseInsensitiveCompare(rhsGroup) != .orderedSame {
                return lhsGroup.localizedCaseInsensitiveCompare(rhsGroup) == .orderedAscending
            }
            return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
        }
        return copy
    }

    /// A copy with entries that share a URL collapsed to their first occurrence.
    ///
    /// Aggregated playlists stitched together from several providers are full of
    /// these, and they make browsing noticeably worse.
    public func deduplicatedByURL() -> Playlist {
        var seen = Set<String>()
        var copy = self
        copy.items = items.filter { seen.insert($0.url.absoluteString).inserted }
        return copy
    }
}

extension Playlist: CustomStringConvertible {
    public var description: String {
        let name = title ?? sourceURL?.lastPathComponent ?? "playlist"
        return "\(name): \(items.count) item(s), \(groups.count) group(s)"
    }
}
