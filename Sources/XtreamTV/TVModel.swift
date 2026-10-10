import Foundation
import M3UKit
import M3UPlayback

#if os(macOS) && canImport(SwiftUI) && canImport(AVKit)
import SwiftUI
import AVFoundation

/// Which player opens streams.
public enum PlayerChoice: String, CaseIterable, Identifiable {
    /// AVKit for what it can play, an installed external player for the rest.
    case automatic
    case builtIn
    case iina
    case vlc
    case mpv

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .automatic: return "Automatic"
        case .builtIn: return "Built-in"
        case .iina: return "IINA"
        case .vlc: return "VLC"
        case .mpv: return "mpv"
        }
    }
}

extension ExternalPlayer {
    public var displayName: String {
        switch flavor {
        case .iina: return "IINA"
        case .vlc: return "VLC"
        case .mpv: return "mpv"
        case .ffplay: return "ffplay"
        case .mplayer: return "MPlayer"
        }
    }
}

/// One horizontal row on a browse page.
public struct TVShelf: Identifiable, Hashable {
    public var id: String
    public var title: String
    public var items: [XtreamStream]
}

/// Everything the Apple TV–style player knows: who is signed in, what each
/// catalog holds, and what is on screen.
///
/// Like `PlayerModel`, mutations happen on the main actor but the class is not
/// annotated, so it can live in a `@StateObject` initializer.
public final class TVModel: ObservableObject {
    public enum Tab: String, CaseIterable, Identifiable {
        case home = "Home"
        case live = "Live TV"
        case movies = "Movies"
        case series = "Series"
        case search = "Search"
        case settings = "Settings"
        public var id: String { rawValue }

        var section: XtreamSection? {
            switch self {
            case .live: return .live
            case .movies: return .movies
            case .series: return .series
            default: return nil
            }
        }
    }

    public enum Phase: Equatable {
        case signedOut
        case signingIn
        case ready
        case failed(String)
    }

    /// What the full-screen player is showing.
    public struct NowPlaying: Equatable {
        public var item: PlaylistItem
        /// The catalog entry, for live channel zapping and EPG.
        public var stream: XtreamStream?
        public var subtitle: String?
    }

    @Published public private(set) var phase: Phase = .signedOut
    @Published public private(set) var account: XtreamAccount?
    @Published public var tab: Tab = .home

    @Published public private(set) var categories: [XtreamSection: [XtreamCategory]] = [:]
    @Published public private(set) var streams: [XtreamSection: [XtreamStream]] = [:]
    @Published public private(set) var loadingSections: Set<XtreamSection> = []
    @Published public private(set) var sectionErrors: [XtreamSection: String] = [:]

    @Published public private(set) var favorites: Set<String>
    @Published public private(set) var recents: [String]

    @Published public private(set) var nowPlaying: NowPlaying?
    @Published public private(set) var playbackError: String?
    @Published public private(set) var guide: [XtreamProgramme] = []

    @Published public var searchText = ""

    /// Shelves are derived from catalogs of tens of thousands of entries, so
    /// they are built once per change rather than on every render.
    @Published public private(set) var sectionShelves: [XtreamSection: [TVShelf]] = [:]
    @Published public private(set) var homeShelves: [TVShelf] = []
    @Published public private(set) var featured: [XtreamStream] = []

    /// Which player opens streams; see `PlayerChoice`.
    @Published public var playerChoice: PlayerChoice {
        didSet { defaults.set(playerChoice.rawValue, forKey: Self.playerKey) }
    }

    /// External players found on this Mac, best first.
    public let installedPlayers: [ExternalPlayer]
    private var externalEngine: ExternalPlayerEngine?

    public let engine: AVPlaybackEngine
    public private(set) var client: XtreamClient?

    private var guideTask: Task<Void, Never>?
    private let defaults = UserDefaults.standard

    private static let serverKey = "XtreamTV.server"
    private static let usernameKey = "XtreamTV.username"
    private static let favoritesKey = "XtreamTV.favorites"
    private static let recentsKey = "XtreamTV.recents"
    private static let playerKey = "XtreamTV.player"
    private static let recentsLimit = 30

    public init(engine: AVPlaybackEngine = AVPlaybackEngine()) {
        self.engine = engine
        favorites = Set(UserDefaults.standard.stringArray(forKey: Self.favoritesKey) ?? [])
        recents = UserDefaults.standard.stringArray(forKey: Self.recentsKey) ?? []
        installedPlayers = ExternalPlayer.installed()
        playerChoice = UserDefaults.standard.string(forKey: Self.playerKey)
            .flatMap(PlayerChoice.init(rawValue:)) ?? .automatic

        engine.onPlaybackFailed = { [weak self] error in
            guard let self else { return }
            Task { @MainActor in
                // In automatic mode a stream AVFoundation rejects goes straight
                // to an external player instead of showing an error.
                if self.playerChoice == .automatic, self.nowPlaying != nil, !self.installedPlayers.isEmpty {
                    self.openCurrentExternally()
                } else {
                    self.playbackError = error.localizedDescription
                }
            }
        }
    }

    // MARK: - Account

    /// Credentials saved by a previous sign-in, with the password from the keychain.
    public var savedCredentials: XtreamCredentials? {
        guard let server = defaults.string(forKey: Self.serverKey).flatMap(URL.init(string:)),
              let username = defaults.string(forKey: Self.usernameKey),
              let password = Keychain.password(server: server.absoluteString, account: username)
        else { return nil }
        return XtreamCredentials(server: server, username: username, password: password)
    }

    public var savedServer: String { defaults.string(forKey: Self.serverKey) ?? "" }
    public var savedUsername: String { defaults.string(forKey: Self.usernameKey) ?? "" }

    public func restoreSession() {
        guard case .signedOut = phase, let credentials = savedCredentials else { return }
        signIn(credentials)
    }

    public func signIn(_ credentials: XtreamCredentials) {
        phase = .signingIn
        let client = XtreamClient(credentials: credentials)
        Task { [weak self] in
            do {
                let account = try await client.authenticate()
                guard let self else { return }
                await MainActor.run {
                    self.client = client
                    self.account = account
                    self.persist(credentials)
                    self.phase = .ready
                    self.tab = .home
                    for section in XtreamSection.allCases { self.loadSection(section) }
                }
            } catch {
                guard let self else { return }
                await MainActor.run {
                    self.phase = .failed(Self.message(for: error))
                }
            }
        }
    }

    public func signOut() {
        stopPlayback()
        if let server = defaults.string(forKey: Self.serverKey),
           let username = defaults.string(forKey: Self.usernameKey) {
            Keychain.deletePassword(server: server, account: username)
        }
        defaults.removeObject(forKey: Self.serverKey)
        defaults.removeObject(forKey: Self.usernameKey)
        client = nil
        account = nil
        categories = [:]
        streams = [:]
        sectionErrors = [:]
        rebuildShelves()
        phase = .signedOut
    }

    private func persist(_ credentials: XtreamCredentials) {
        defaults.set(credentials.server.absoluteString, forKey: Self.serverKey)
        defaults.set(credentials.username, forKey: Self.usernameKey)
        Keychain.setPassword(
            credentials.password,
            server: credentials.server.absoluteString,
            account: credentials.username
        )
    }

    // MARK: - Catalog

    /// Loads one catalog's categories and every stream in it, in parallel.
    public func loadSection(_ section: XtreamSection) {
        guard let client, !loadingSections.contains(section) else { return }
        loadingSections.insert(section)
        sectionErrors[section] = nil
        Task { [weak self] in
            do {
                async let categories = client.categories(section)
                async let streams = client.streams(section)
                let (loadedCategories, loadedStreams) = try await (categories, streams)
                guard let self else { return }
                await MainActor.run {
                    self.categories[section] = loadedCategories
                    self.streams[section] = loadedStreams
                    self.rebuildShelves()
                    self.loadingSections.remove(section)
                }
            } catch {
                guard let self else { return }
                await MainActor.run {
                    self.sectionErrors[section] = Self.message(for: error)
                    self.loadingSections.remove(section)
                }
            }
        }
    }

    public func reload() {
        for section in XtreamSection.allCases { loadSection(section) }
    }

    /// One shelf per category, in the panel's order, skipping empty ones.
    public func shelves(for section: XtreamSection) -> [TVShelf] {
        sectionShelves[section] ?? []
    }

    private func rebuildShelves() {
        var bySection: [XtreamSection: [TVShelf]] = [:]
        for section in XtreamSection.allCases { bySection[section] = buildShelves(for: section) }
        sectionShelves = bySection
        homeShelves = buildHomeShelves()
        featured = buildFeatured()
    }

    private func buildShelves(for section: XtreamSection) -> [TVShelf] {
        let all = streams[section] ?? []
        var byCategory: [String: [XtreamStream]] = [:]
        for stream in all {
            if let id = stream.categoryID { byCategory[id, default: []].append(stream) }
        }
        var shelves: [TVShelf] = []
        let favoriteItems = all.filter { favorites.contains($0.id) }
        if !favoriteItems.isEmpty {
            shelves.append(TVShelf(id: "\(section.rawValue)-favorites", title: "Favorites", items: favoriteItems))
        }
        if section != .live {
            let recent = all
                .filter { $0.added != nil }
                .sorted { ($0.added ?? .distantPast) > ($1.added ?? .distantPast) }
                .prefix(30)
            if !recent.isEmpty {
                shelves.append(TVShelf(id: "\(section.rawValue)-new", title: "Recently Added", items: Array(recent)))
            }
        }
        for category in categories[section] ?? [] {
            guard let items = byCategory[category.id], !items.isEmpty else { continue }
            shelves.append(TVShelf(id: "\(section.rawValue)-\(category.id)", title: category.name, items: items))
        }
        return shelves
    }

    /// The Home page: what you were watching, then a taste of each catalog.
    private func buildHomeShelves() -> [TVShelf] {
        var shelves: [TVShelf] = []
        let index = Dictionary(
            streams.values.joined().map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let upNext = recents.compactMap { index[$0] }
        if !upNext.isEmpty { shelves.append(TVShelf(id: "home-recents", title: "Up Next", items: upNext)) }

        let favoriteItems = favorites.compactMap { index[$0] }.sorted { $0.name < $1.name }
        if !favoriteItems.isEmpty {
            shelves.append(TVShelf(id: "home-favorites", title: "Favorites", items: favoriteItems))
        }
        for (section, title) in [(XtreamSection.movies, "New Movies"), (.series, "New Series")] {
            let items = (streams[section] ?? [])
                .sorted { ($0.added ?? .distantPast) > ($1.added ?? .distantPast) }
                .prefix(25)
            if !items.isEmpty { shelves.append(TVShelf(id: "home-\(section.rawValue)", title: title, items: Array(items))) }
        }
        if let live = streams[.live], !live.isEmpty {
            shelves.append(TVShelf(id: "home-live", title: "Live Channels", items: Array(live.prefix(25))))
        }
        return shelves
    }

    /// Something visually rich to headline the Home page.
    private func buildFeatured() -> [XtreamStream] {
        let candidates = (streams[.movies] ?? []) + (streams[.series] ?? [])
        return Array(
            candidates
                .filter { $0.backdropURL != nil || $0.iconURL != nil }
                .sorted { ($0.added ?? .distantPast) > ($1.added ?? .distantPast) }
                .prefix(6)
        )
    }

    public func searchResults(in section: XtreamSection) -> [XtreamStream] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard query.count >= 2 else { return [] }
        return (streams[section] ?? [])
            .filter { $0.name.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
            .prefix(60)
            .map { $0 }
    }

    public var isLoadingAnything: Bool { !loadingSections.isEmpty }

    // MARK: - Favorites

    public func isFavorite(_ stream: XtreamStream) -> Bool { favorites.contains(stream.id) }

    public func toggleFavorite(_ stream: XtreamStream) {
        if favorites.contains(stream.id) {
            favorites.remove(stream.id)
        } else {
            favorites.insert(stream.id)
        }
        defaults.set(Array(favorites), forKey: Self.favoritesKey)
        rebuildShelves()
    }

    private func remember(_ stream: XtreamStream) {
        var list = recents.filter { $0 != stream.id }
        list.insert(stream.id, at: 0)
        recents = Array(list.prefix(Self.recentsLimit))
        defaults.set(recents, forKey: Self.recentsKey)
        homeShelves = buildHomeShelves()
    }

    // MARK: - Details

    public func movieDetails(_ stream: XtreamStream) async -> XtreamMovieDetails? {
        try? await client?.movieDetails(id: stream.streamID)
    }

    public func seriesDetails(_ stream: XtreamStream) async throws -> XtreamSeriesDetails {
        guard let client else { throw XtreamError.notAuthenticated }
        return try await client.seriesDetails(id: stream.streamID)
    }

    // MARK: - Playback

    /// Plays a channel or movie in the player `playerChoice` picks for it.
    ///
    /// Pass `player` to force an external player, e.g. from a context menu.
    public func play(_ stream: XtreamStream, containerExtension: String? = nil, in player: ExternalPlayer? = nil) {
        guard let client else { return }
        let builtInFormat = stream.section == .live
            ? account?.preferredLiveFormat
            : containerExtension ?? stream.containerExtension
        let builtInItem = client.playlistItem(for: stream, format: builtInFormat)
        let playing = NowPlaying(
            item: builtInItem,
            stream: stream,
            subtitle: stream.section == .live ? stream.number.map { "Channel \($0)" } : stream.genre
        )
        remember(stream)

        if let external = player ?? externalPlayer(for: builtInItem) {
            // External players cope with raw MPEG-TS better than with the
            // panel's on-the-fly HLS remux, so ask for TS when it is allowed.
            let item = stream.section == .live && liveAllowsTS
                ? client.playlistItem(for: stream, format: "ts")
                : builtInItem
            startExternal(item, in: external)
        } else {
            start(playing)
            refreshGuide()
        }
    }

    public func play(_ episode: XtreamEpisode, of series: XtreamStream, in player: ExternalPlayer? = nil) {
        guard let client else { return }
        let item = client.playlistItem(for: episode, seriesName: series.name)
        remember(series)
        if let external = player ?? externalPlayer(for: item) {
            startExternal(item, in: external)
        } else {
            start(NowPlaying(
                item: item,
                stream: nil,
                subtitle: "Season \(episode.season), Episode \(episode.episodeNumber)"
            ))
        }
    }

    /// Hands whatever the built-in player is showing to an external player,
    /// for streams AVFoundation turns out not to handle.
    public func openCurrentExternally(in player: ExternalPlayer? = nil) {
        guard let playing = nowPlaying, let external = player ?? installedPlayers.first else { return }
        if let stream = playing.stream {
            play(stream, in: external)
        } else {
            startExternal(playing.item, in: external)
        }
    }

    /// The external player to use for `item`, or `nil` for the built-in one.
    private func externalPlayer(for item: PlaylistItem) -> ExternalPlayer? {
        switch playerChoice {
        case .builtIn:
            return nil
        case .automatic:
            return Self.builtInExtensions.contains(item.url.pathExtension.lowercased())
                ? nil
                : installedPlayers.first
        case .iina, .vlc, .mpv:
            return installedPlayers.first { $0.flavor.rawValue == playerChoice.rawValue }
                ?? installedPlayers.first
        }
    }

    /// Containers AVFoundation plays; anything else (MKV, AVI, TS, FLV…)
    /// goes to an external player in automatic mode.
    private static let builtInExtensions: Set<String> = ["m3u8", "mp4", "m4v", "mov", "mp3", "m4a", "aac"]

    private var liveAllowsTS: Bool {
        let formats = account?.allowedOutputFormats ?? []
        return formats.isEmpty || formats.contains("ts")
    }

    private func start(_ playing: NowPlaying) {
        externalEngine?.stop()
        playbackError = nil
        guide = []
        do {
            try engine.play(playing.item)
            nowPlaying = playing
        } catch {
            playbackError = Self.message(for: error)
        }
    }

    private func startExternal(_ item: PlaylistItem, in player: ExternalPlayer) {
        stopPlayback()
        let external = ExternalPlayerEngine(player: player)
        do {
            try external.play(item)
            externalEngine = external
            showToast("Playing \(item.displayName) in \(player.displayName)")
        } catch {
            showToast(Self.message(for: error))
        }
    }

    /// A short notice at the bottom of the window, cleared after a few seconds.
    @Published public private(set) var toast: String?
    private var toastTask: Task<Void, Never>?

    private func showToast(_ message: String) {
        toast = message
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled, let self else { return }
            await MainActor.run { self.toast = nil }
        }
    }

    public func stopPlayback() {
        guideTask?.cancel()
        engine.stop()
        nowPlaying = nil
        guide = []
        playbackError = nil
    }

    public func togglePause() {
        if engine.isPlaying { engine.pause() } else { engine.resume() }
        objectWillChange.send()
    }

    /// Channel up/down while watching live TV, staying inside the category.
    public func zap(by delta: Int) {
        guard let current = nowPlaying?.stream, current.section == .live else { return }
        let all = streams[.live] ?? []
        let pool = current.categoryID.map { id in all.filter { $0.categoryID == id } } ?? all
        guard let index = pool.firstIndex(of: current), pool.count > 1 else { return }
        play(pool[(index + delta + pool.count) % pool.count])
    }

    private func refreshGuide() {
        guideTask?.cancel()
        guard let client, let stream = nowPlaying?.stream, stream.section == .live else { return }
        guideTask = Task { [weak self] in
            let listings = (try? await client.shortEPG(streamID: stream.streamID)) ?? []
            guard !Task.isCancelled, let self else { return }
            await MainActor.run {
                guard self.nowPlaying?.stream == stream else { return }
                self.guide = listings.filter { $0.end > Date() }
            }
        }
    }

    static func message(for error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}

#endif
