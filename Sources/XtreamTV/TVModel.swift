import Foundation
import M3UKit
import M3UPlayback

#if os(macOS) && canImport(SwiftUI) && canImport(AVKit)
import SwiftUI
import AVFoundation

/// Which player opens streams.
public enum PlayerChoice: String, CaseIterable, Identifiable {
    /// AVKit for what it can play, in-app mpv for the rest.
    case automatic
    /// AVKit only.
    case builtIn
    /// In-app mpv for everything.
    case inApp
    case iina
    case vlc
    case mpv

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .automatic: return "Automatic"
        case .builtIn: return "Apple only"
        case .inApp: return "mpv (in app)"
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
        /// Playing through in-app mpv rather than AVKit.
        public var usesMPV = false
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

    @Published public private(set) var nowPlaying: NowPlaying? {
        didSet { updateDisplaySleep() }
    }

    /// Held while something is on screen so the display neither dims nor
    /// sleeps. AVPlayer does this for its own video, but mpv does not, and
    /// paused or buffering streams count as idle to macOS.
    private var displaySleepActivity: NSObjectProtocol?

    private func updateDisplaySleep() {
        if nowPlaying != nil, displaySleepActivity == nil {
            displaySleepActivity = ProcessInfo.processInfo.beginActivity(
                options: [.idleDisplaySleepDisabled, .userInitiated],
                reason: "Playing video"
            )
        } else if nowPlaying == nil, let activity = displaySleepActivity {
            ProcessInfo.processInfo.endActivity(activity)
            displaySleepActivity = nil
        }
    }
    /// From choosing a stream until its first frame. The video views keep
    /// showing the previous stream's last frame meanwhile, so it is covered.
    @Published public private(set) var isOpeningStream = false
    @Published public private(set) var playbackError: String? {
        didSet { if playbackError != nil { isOpeningStream = false } }
    }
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
    /// In-app libmpv, for formats AVKit cannot play.
    public let mpvEngine: MPVPlaybackEngine?
    public private(set) var client: XtreamClient?

    private let cache = XtreamCache(
        directory: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("XtreamTV/Catalogs")
    )
    /// Saved lists younger than this are used as they are; older ones are
    /// shown at once and refreshed behind the scenes.
    private static let cacheLifetime: TimeInterval = 6 * 60 * 60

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
        mpvEngine = MPVPlaybackEngine()
        playerChoice = UserDefaults.standard.string(forKey: Self.playerKey)
            .flatMap(PlayerChoice.init(rawValue:)) ?? .automatic

        engine.onPlaybackFailed = { [weak self] error in
            guard let self else { return }
            Task { @MainActor in
                // In automatic mode a stream AVFoundation rejects is retried
                // in mpv instead of showing an error.
                if self.playerChoice == .automatic, let playing = self.nowPlaying, !playing.usesMPV,
                   let mpv = self.mpvEngine {
                    self.engine.stop()
                    self.start(playing, mpv: mpv)
                } else if self.playerChoice == .automatic, self.nowPlaying != nil, !self.installedPlayers.isEmpty {
                    self.openCurrentExternally()
                } else {
                    self.playbackError = error.localizedDescription
                }
            }
        }
        engine.onPlaybackStarted = { [weak self] in
            guard let self, self.nowPlaying?.usesMPV == false else { return }
            self.isOpeningStream = false
        }
        mpvEngine?.onPlaybackStarted = { [weak self] in
            guard let self, self.nowPlaying?.usesMPV == true else { return }
            self.isOpeningStream = false
        }
        mpvEngine?.onPlaybackFailed = { [weak self] message in
            self?.playbackError = message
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

    /// Signs in and loads the catalogs. An account whose lists are saved on
    /// this Mac opens with those at once, while the panel checks the login.
    public func signIn(_ credentials: XtreamCredentials) {
        phase = .signingIn
        let client = XtreamClient(credentials: credentials)
        let cache = cache
        // A password that has not worked before must not open anything.
        let mayOpenEarly = savedCredentials == credentials
        Task { [weak self] in
            let saved = await Self.savedCatalogs(in: cache, for: credentials)
            let savedAccount = cache.account(for: credentials)
            let opensEarly = mayOpenEarly && !saved.isEmpty
            if opensEarly {
                guard let self else { return }
                await MainActor.run {
                    self.open(client, account: savedAccount, saved: saved)
                }
            }
            do {
                let account = try await client.authenticate()
                guard let self else { return }
                let isCurrent = await MainActor.run {
                    if opensEarly {
                        // Signed out, or in as someone else, in the meantime.
                        guard self.client?.credentials == credentials else { return false }
                        self.account = account
                    } else {
                        self.open(client, account: account, saved: saved)
                        self.persist(credentials)
                    }
                    for section in XtreamSection.allCases {
                        let age = saved[section].map { Date().timeIntervalSince($0.fetchedAt) }
                        if let age, (0..<Self.cacheLifetime).contains(age) { continue }
                        self.loadSection(section)
                    }
                    return true
                }
                if isCurrent { try? cache.save(account, for: credentials) }
            } catch {
                if opensEarly {
                    guard let self else { return }
                    await MainActor.run {
                        guard self.client?.credentials == credentials else { return }
                        switch error {
                        case XtreamError.notAuthenticated, XtreamError.accountInactive:
                            self.stopPlayback()
                            self.phase = .failed(Self.message(for: error))
                        default:
                            // The panel is down or we are offline; the saved
                            // lists are still worth browsing.
                            self.showToast("Showing saved lists. " + Self.message(for: error))
                            for section in XtreamSection.allCases where saved[section] == nil {
                                self.loadSection(section)
                            }
                        }
                    }
                    return
                }
                guard let self else { return }
                await MainActor.run {
                    self.phase = .failed(Self.message(for: error))
                }
            }
        }
    }

    private func open(_ client: XtreamClient, account: XtreamAccount?, saved: [XtreamSection: XtreamCatalog]) {
        self.client = client
        self.account = account
        loadingSections = []
        sectionErrors = [:]
        categories = saved.mapValues(\.categories)
        streams = saved.mapValues(\.streams)
        rebuildShelves()
        phase = .ready
        tab = .home
    }

    /// Reads the saved catalogs side by side, off the main thread.
    private static func savedCatalogs(
        in cache: XtreamCache,
        for credentials: XtreamCredentials
    ) async -> [XtreamSection: XtreamCatalog] {
        await withTaskGroup(of: (XtreamSection, XtreamCatalog?).self) { group in
            for section in XtreamSection.allCases {
                group.addTask { (section, cache.catalog(section, for: credentials)) }
            }
            var catalogs: [XtreamSection: XtreamCatalog] = [:]
            for await (section, catalog) in group { catalogs[section] = catalog }
            return catalogs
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
        try? cache.removeAll()
        client = nil
        account = nil
        loadingSections = []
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
        let cache = cache
        Task { [weak self] in
            do {
                async let categories = client.categories(section)
                async let streams = client.streams(section)
                let (loadedCategories, loadedStreams) = try await (categories, streams)
                guard let self else { return }
                let isCurrent = await MainActor.run {
                    // Signed out, or in as someone else, in the meantime.
                    guard self.client?.credentials == client.credentials else { return false }
                    self.categories[section] = loadedCategories
                    self.streams[section] = loadedStreams
                    self.rebuildShelves()
                    self.loadingSections.remove(section)
                    return true
                }
                // An empty list is more often a panel hiccup than the truth.
                if isCurrent, !loadedStreams.isEmpty {
                    let catalog = XtreamCatalog(categories: loadedCategories, streams: loadedStreams)
                    try? cache.save(catalog, section, for: client.credentials)
                }
            } catch {
                guard let self else { return }
                await MainActor.run {
                    guard self.client?.credentials == client.credentials else { return }
                    self.loadingSections.remove(section)
                    if self.streams[section]?.isEmpty == false {
                        self.showToast("Showing saved lists. " + Self.message(for: error))
                    } else {
                        self.sectionErrors[section] = Self.message(for: error)
                    }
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

    private var shelfGeneration = 0

    /// Rebuilds every shelf off the main thread. Catalogs run to tens of
    /// thousands of entries, and building them inline froze the UI for
    /// seconds each time a catalog loaded or a favorite changed.
    private func rebuildShelves() {
        shelfGeneration += 1
        let generation = shelfGeneration
        let input = ShelfBuilder.Input(
            streams: streams,
            categories: categories,
            favorites: favorites,
            recents: recents
        )
        Task.detached(priority: .userInitiated) { [weak self] in
            let output = ShelfBuilder.build(input)
            guard let self else { return }
            await MainActor.run {
                // A newer rebuild has started; its result wins.
                guard self.shelfGeneration == generation else { return }
                self.sectionShelves = output.sections
                self.homeShelves = output.home
                self.featured = output.featured
            }
        }
    }

    public func searchResults(in section: XtreamSection) -> [XtreamStream] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard query.count >= 2 else { return [] }
        let search = SearchQuery(query)
        // Lazily, to stop at the sixtieth match rather than walk the catalog.
        return Array((streams[section] ?? []).lazy.filter { search.matches($0.name) }.prefix(60))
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
        rebuildShelves()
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

        switch route(for: builtInItem, forced: player) {
        case let .external(external):
            // External players cope with raw MPEG-TS better than with the
            // panel's on-the-fly HLS remux, so ask for TS when it is allowed.
            let item = stream.section == .live && liveAllowsTS
                ? client.playlistItem(for: stream, format: "ts")
                : builtInItem
            startExternal(item, in: external)
        case let .mpv(mpv):
            var inApp = playing
            if stream.section == .live, liveAllowsTS {
                inApp.item = client.playlistItem(for: stream, format: "ts")
            }
            start(inApp, mpv: mpv)
            refreshGuide()
        case .avkit:
            start(playing)
            refreshGuide()
        }
    }

    public func play(_ episode: XtreamEpisode, of series: XtreamStream, in player: ExternalPlayer? = nil) {
        guard let client else { return }
        let item = client.playlistItem(for: episode, seriesName: series.name)
        remember(series)
        let playing = NowPlaying(
            item: item,
            stream: nil,
            subtitle: "Season \(episode.season), Episode \(episode.episodeNumber)"
        )
        switch route(for: item, forced: player) {
        case let .external(external): startExternal(item, in: external)
        case let .mpv(mpv): start(playing, mpv: mpv)
        case .avkit: start(playing)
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

    private enum Route {
        case avkit
        case mpv(MPVPlaybackEngine)
        case external(ExternalPlayer)
    }

    /// Which player handles `item` under the current `playerChoice`.
    private func route(for item: PlaylistItem, forced: ExternalPlayer?) -> Route {
        if let forced { return .external(forced) }
        let avkitCanPlay = Self.builtInExtensions.contains(item.url.pathExtension.lowercased())
        switch playerChoice {
        case .builtIn:
            return .avkit
        case .inApp:
            return mpvEngine.map(Route.mpv) ?? .avkit
        case .automatic:
            if avkitCanPlay { return .avkit }
            if let mpvEngine { return .mpv(mpvEngine) }
            return installedPlayers.first.map(Route.external) ?? .avkit
        case .iina, .vlc, .mpv:
            let match = installedPlayers.first { $0.flavor.rawValue == playerChoice.rawValue }
                ?? installedPlayers.first
            return match.map(Route.external) ?? .avkit
        }
    }

    /// Containers AVFoundation plays; anything else (MKV, AVI, TS, FLV…)
    /// goes to an external player in automatic mode.
    private static let builtInExtensions: Set<String> = ["m3u8", "mp4", "m4v", "mov", "mp3", "m4a", "aac"]

    private var liveAllowsTS: Bool {
        let formats = account?.allowedOutputFormats ?? []
        return formats.isEmpty || formats.contains("ts")
    }

    private func start(_ playing: NowPlaying, mpv: MPVPlaybackEngine) {
        externalEngine?.stop()
        engine.stop()
        playbackError = nil
        isOpeningStream = true
        guide = []
        var playing = playing
        playing.usesMPV = true
        do {
            try mpv.play(playing.item)
            nowPlaying = playing
        } catch {
            playbackError = Self.message(for: error)
        }
    }

    private func start(_ playing: NowPlaying) {
        externalEngine?.stop()
        mpvEngine?.stop()
        playbackError = nil
        isOpeningStream = true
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
        mpvEngine?.stop()
        nowPlaying = nil
        guide = []
        playbackError = nil
        isOpeningStream = false
    }

    /// The engine behind what is on screen.
    public var activeEngine: PlaybackEngine {
        if nowPlaying?.usesMPV == true, let mpvEngine { return mpvEngine }
        return engine
    }

    public func togglePause() {
        let active = activeEngine
        if active.isPlaying { active.pause() } else { active.resume() }
        objectWillChange.send()
    }

    /// Position and length of the movie or episode on screen, in seconds;
    /// `nil` for live TV or while the length is still unknown.
    public var playbackProgress: (position: Double, duration: Double)? {
        guard let playing = nowPlaying, !playing.item.isLive else { return nil }
        if playing.usesMPV, let mpvEngine {
            guard let duration = mpvEngine.duration, duration > 0 else { return nil }
            return (mpvEngine.position ?? 0, duration)
        }
        let duration = engine.player.currentItem?.duration.seconds ?? .nan
        guard duration.isFinite, duration > 0 else { return nil }
        let position = engine.player.currentTime().seconds
        return (position.isFinite ? position : 0, duration)
    }

    /// Jump to an absolute position in the movie or episode on screen.
    public func seek(to seconds: Double) {
        guard let playing = nowPlaying, !playing.item.isLive else { return }
        let target = max(0, seconds)
        if playing.usesMPV {
            mpvEngine?.seek(to: target)
        } else {
            engine.player.seek(
                to: CMTime(seconds: target, preferredTimescale: 600),
                toleranceBefore: .zero,
                toleranceAfter: .zero
            )
        }
    }

    /// Skip back or forward in the movie or episode on screen.
    public func seek(by seconds: Double) {
        guard let playing = nowPlaying, !playing.item.isLive else { return }
        if playing.usesMPV {
            mpvEngine?.seek(by: seconds)
        } else if let progress = playbackProgress {
            seek(to: min(progress.position + seconds, progress.duration))
        }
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
