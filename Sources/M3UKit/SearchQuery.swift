import Foundation

/// What someone typed into a search field: words that must all be found, in
/// any order and anywhere in the text, ignoring case and accents. So "sport
/// uk" finds "UK: Sky Sports 1".
public struct SearchQuery: Sendable, Equatable {
    public let words: [String]

    public init(_ text: String) {
        words = text.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// An empty query matches everything.
    public func matches(_ text: String) -> Bool {
        words.allSatisfy {
            text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }
}
