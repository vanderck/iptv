import Foundation
import M3UKit
import M3UPlayback

#if canImport(SwiftUI) && canImport(AVFoundation)
import SwiftUI
import AVFoundation

/// The state behind the SwiftUI player: which playlist is open, what is filtered
/// in, and what is on screen.
///
/// Every mutation happens on the main actor — loads hop back explicitly — but the
/// class itself is not `@MainActor`, so SwiftUI can build one in a `@StateObject`
/// property initializer without an isolation dance.
public final class PlayerModel: ObservableObject {
    public enum LoadState: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    @Published public private(set) var playlist = Playlist()
    @Published public private(set) var state: LoadState = .idle
    @Published public private(set) var diagnostics: [Diagnostic] = []
    @Published public private(set) var nowPlaying: PlaylistItem?
    @Published public private(set) var playbackError: String?

    /// Free-text filter across name, group, EPG id, and URL.
    @Published public var searchText = "" {
        didSet { invalidateFilterCache() }
    }

    /// Group filter; `nil` shows everything.
    @Published public var selectedGroup: String? {
        didSet { invalidateFilterCache() }
    }

    /// Playlists opened previously, most recent first.
    @Published public private(set) var recentSources: [String] = []

    public let engine: AVPlaybackEngine

    private var cachedFilter: (search: String, group: String?)?
    private var cachedItems: [PlaylistItem] = []
    private var loadTask: Task<Void, Never>?

    private static let recentsKey = "M3UPlayer.recentSources"
    private static let recentsLimit = 10

    public init(engine: AVPlaybackEngine = AVPlaybackEngine()) {
        self.engine = engine
        self.recentSources = UserDefaults.standard.stringArray(forKey: Self.recentsKey) ?? []

        // Without an explicit playback category, iOS mutes the stream when the
        // ring/silent switch is set to silent.
        #if os(iOS) || os(tvOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif

        engine.onPlaybackFailed = { [weak self] error in
            guard let self else { return }
            Task { @MainActor in
                self.playbackError = error.localizedDescription
            }
        }
        engine.onPlaybackEnded = { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                self.playNext()
            }
        }
    }

    // MARK: - Derived state

    /// Entries after the search and group filters, cached because SwiftUI asks
    /// for this on every render pass and playlists run to thousands of entries.
    public var filteredItems: [PlaylistItem] {
        if let cachedFilter, cachedFilter.search == searchText, cachedFilter.group == selectedGroup {
            return cachedItems
        }
        var items = playlist.items
        if let selectedGroup {
            items = items.filter { $0.group == selectedGroup }
        }
        let query = searchText.trimmingCharacters(in: .whitespaces)
        if !query.isEmpty {
            items = items.filter { $0.matches(query) }
        }
        cachedFilter = (searchText, selectedGroup)
        cachedItems = items
        return items
    }

    public var groups: [String] { playlist.groups }

    public var isPlaying: Bool { engine.isPlaying }

    private func invalidateFilterCache() {
        cachedFilter = nil
        cachedItems = []
    }

    // MARK: - Loading

    /// Loads a playlist from a path, URL, or `-`. Cancels any load in flight.
    public func load(_ argument: String) {
        load(PlaylistSource(argument: argument), label: argument)
    }

    public func load(_ source: PlaylistSource, label: String? = nil) {
        loadTask?.cancel()
        state = .loading
        playbackError = nil

        let name = label ?? source.displayName
        loadTask = Task { [weak self] in
            let loader = PlaylistLoader()
            do {
                let result = try await loader.loadWithDiagnostics(source)
                guard !Task.isCancelled, let self else { return }
                await MainActor.run {
                    self.playlist = result.playlist
                    self.diagnostics = result.diagnostics
                    self.selectedGroup = nil
                    self.searchText = ""
                    self.invalidateFilterCache()
                    self.state = .loaded
                    self.rememberSource(name)
                }
            } catch {
                guard !Task.isCancelled, let self else { return }
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                await MainActor.run {
                    self.state = .failed(message)
                }
            }
        }
    }

    /// Replaces the playlist with one already in memory, for previews and tests.
    public func adopt(_ playlist: Playlist) {
        self.playlist = playlist
        self.diagnostics = []
        self.selectedGroup = nil
        self.searchText = ""
        invalidateFilterCache()
        state = .loaded
    }

    private func rememberSource(_ name: String) {
        var sources = recentSources.filter { $0 != name }
        sources.insert(name, at: 0)
        recentSources = Array(sources.prefix(Self.recentsLimit))
        UserDefaults.standard.set(recentSources, forKey: Self.recentsKey)
    }

    public func clearRecents() {
        recentSources = []
        UserDefaults.standard.removeObject(forKey: Self.recentsKey)
    }

    // MARK: - Playback

    public func play(_ item: PlaylistItem) {
        playbackError = nil
        do {
            try engine.play(item)
            nowPlaying = item
        } catch {
            playbackError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            nowPlaying = nil
        }
    }

    public func togglePlayPause() {
        if engine.isPlaying {
            engine.pause()
        } else {
            engine.resume()
        }
        objectWillChange.send()
    }

    public func stop() {
        engine.stop()
        nowPlaying = nil
    }

    /// Plays the next entry in the filtered list, wrapping at the end.
    public func playNext() {
        step(by: 1)
    }

    public func playPrevious() {
        step(by: -1)
    }

    private func step(by delta: Int) {
        let items = filteredItems
        guard !items.isEmpty else { return }
        guard let current = nowPlaying,
              let index = items.firstIndex(where: { $0.id == current.id })
        else {
            play(items[0])
            return
        }
        let next = (index + delta + items.count) % items.count
        play(items[next])
    }
}

#endif
