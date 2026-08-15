import Foundation

/// A single `key="value"` pair from an `#EXTINF` or `#EXTM3U` line.
public struct Attribute: Hashable, Sendable {
    public var key: String
    public var value: String

    public init(key: String, value: String) {
        self.key = key
        self.value = value
    }
}

/// An order-preserving, case-insensitive collection of M3U attributes.
///
/// Order matters because playlists are frequently round-tripped through
/// tooling, and users notice when their attributes get shuffled. Playlists
/// carry a handful of attributes per line, so a linear scan is cheaper than
/// maintaining a side index.
public struct Attributes: Hashable, Sendable {
    private var storage: [Attribute]

    public init() {
        self.storage = []
    }

    public init(_ pairs: [(String, String)]) {
        self.storage = pairs.map { Attribute(key: $0.0, value: $0.1) }
    }

    public var isEmpty: Bool { storage.isEmpty }
    public var count: Int { storage.count }
    public var all: [Attribute] { storage }
    public var keys: [String] { storage.map(\.key) }

    public subscript(key: String) -> String? {
        get {
            storage.first { $0.key.caseInsensitiveCompare(key) == .orderedSame }?.value
        }
        set {
            let index = storage.firstIndex { $0.key.caseInsensitiveCompare(key) == .orderedSame }
            switch (index, newValue) {
            case let (index?, value?):
                storage[index].value = value
            case let (index?, nil):
                storage.remove(at: index)
            case let (nil, value?):
                storage.append(Attribute(key: key, value: value))
            case (nil, nil):
                break
            }
        }
    }

    public func value(forKey key: String) -> String? {
        self[key]
    }
}

extension Attributes: Sequence {
    public func makeIterator() -> IndexingIterator<[Attribute]> {
        storage.makeIterator()
    }
}

extension Attributes: CustomStringConvertible {
    /// Renders the attributes as they appear on an `#EXTINF` line.
    ///
    /// M3U has no escape syntax inside attribute values, so a value containing a
    /// double quote is emitted in single quotes instead; a value containing both
    /// loses its double quotes, which is the only way to keep the line parseable.
    public var description: String {
        storage.map { attribute in
            let value = attribute.value
            if !value.contains("\"") {
                return "\(attribute.key)=\"\(value)\""
            }
            if !value.contains("'") {
                return "\(attribute.key)='\(value)'"
            }
            return "\(attribute.key)=\"\(value.replacingOccurrences(of: "\"", with: ""))\""
        }
        .joined(separator: " ")
    }
}

// MARK: - Well-known attributes

extension Attributes {
    /// EPG identifier, matching a `<channel id="…">` in an XMLTV guide.
    public var tvgID: String? { self["tvg-id"] ?? self["tvg-ID"] }

    /// Canonical channel name, which is often cleaner than the display title.
    public var tvgName: String? { self["tvg-name"] }

    /// Channel logo URL.
    public var tvgLogo: String? { self["tvg-logo"] ?? self["logo"] }

    /// Channel number, as used by IPTV set-top boxes.
    public var channelNumber: String? { self["tvg-chno"] ?? self["channel-number"] ?? self["tvg-num"] }

    /// EPG time shift in hours, relative to the guide's own timestamps.
    public var timeShift: Double? {
        guard let raw = self["tvg-shift"] ?? self["timeshift"] else { return nil }
        return Double(raw.trimmingCharacters(in: .whitespaces))
    }

    /// Group this entry belongs to, as declared inline on the `#EXTINF` line.
    public var groupTitle: String? { self["group-title"] }

    /// Whether the entry is audio-only.
    public var isRadio: Bool {
        guard let raw = self["radio"]?.lowercased() else { return false }
        return raw == "true" || raw == "1" || raw == "yes"
    }

    /// Catch-up/archive scheme advertised by the provider (`default`, `append`, `shift`, …).
    public var catchup: String? { self["catchup"] ?? self["catchup-type"] }

    /// URL template used to request catch-up streams.
    public var catchupSource: String? { self["catchup-source"] }

    /// How many days of catch-up the provider retains.
    public var catchupDays: Int? {
        guard let raw = self["catchup-days"] else { return nil }
        return Int(raw.trimmingCharacters(in: .whitespaces))
    }
}
