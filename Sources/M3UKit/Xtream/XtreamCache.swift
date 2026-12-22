import Foundation

/// Everything the panel lists in one section, as last fetched.
public struct XtreamCatalog: Codable, Sendable, Equatable {
    public var categories: [XtreamCategory]
    public var streams: [XtreamStream]
    public var fetchedAt: Date

    public init(categories: [XtreamCategory], streams: [XtreamStream], fetchedAt: Date = Date()) {
        self.categories = categories
        self.streams = streams
        self.fetchedAt = fetchedAt
    }
}

/// Keeps an account's catalogs on disk, so the app can show them at launch
/// without waiting for the panel, which often takes a while to list tens of
/// thousands of titles.
///
/// A file that is missing, damaged, or from an incompatible version simply
/// reads as `nil`. The password is never written.
public struct XtreamCache: Sendable {
    /// Raise this when a stored type changes in a way old files cannot satisfy.
    private static let version = 1

    private let root: URL

    /// `directory` holds nothing but this cache; `removeAll` deletes it.
    public init(directory: URL) { root = directory }

    public func catalog(_ section: XtreamSection, for credentials: XtreamCredentials) -> XtreamCatalog? {
        read(XtreamCatalog.self, from: section.rawValue, credentials)
    }

    public func save(_ catalog: XtreamCatalog, _ section: XtreamSection, for credentials: XtreamCredentials) throws {
        try write(catalog, to: section.rawValue, credentials)
    }

    public func account(for credentials: XtreamCredentials) -> XtreamAccount? {
        read(XtreamAccount.self, from: "account", credentials)
    }

    public func save(_ account: XtreamAccount, for credentials: XtreamCredentials) throws {
        try write(account, to: "account", credentials)
    }

    public func removeAll() throws {
        guard FileManager.default.fileExists(atPath: root.path) else { return }
        try FileManager.default.removeItem(at: root)
    }

    // MARK: Files

    private func folder(for credentials: XtreamCredentials) -> URL {
        // FNV-1a, because `Hasher` gives different values on every launch.
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in "\(credentials.server.absoluteString)\n\(credentials.username)".utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3
        }
        return root.appendingPathComponent("v\(Self.version)-" + String(hash, radix: 16))
    }

    private func read<T: Decodable>(_ type: T.Type, from name: String, _ credentials: XtreamCredentials) -> T? {
        let file = folder(for: credentials).appendingPathComponent("\(name).json")
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func write<T: Encodable>(_ value: T, to name: String, _ credentials: XtreamCredentials) throws {
        let folder = folder(for: credentials)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(value)
            .write(to: folder.appendingPathComponent("\(name).json"), options: .atomic)
    }
}
