import Foundation
import M3UKit

#if canImport(SwiftUI) && canImport(AVKit)
import SwiftUI
import AVKit

/// SwiftUI's `@State`, under a name that always means the property wrapper.
///
/// From the macOS 27 SDK on, `@State` itself is a macro whose plugin ships only
/// with Xcode, so using it breaks builds with just the Command Line Tools.
typealias ViewState = SwiftUI.State

/// The whole player: groups on the left, channels in the middle, video on the right.
public struct M3UPlayerRootView: View {
    @StateObject private var model = PlayerModel()
    @ViewState private var isShowingOpenSheet = false

    /// A playlist path or URL to open on launch.
    private let initialSource: String?

    public init(initialSource: String? = nil) {
        self.initialSource = initialSource
    }

    public var body: some View {
        NavigationSplitView {
            GroupSidebar(model: model)
        } content: {
            ChannelListView(model: model)
        } detail: {
            PlayerPane(model: model)
        }
        .toolbar {
            ToolbarItem {
                Button {
                    isShowingOpenSheet = true
                } label: {
                    Label("Open Playlist", systemImage: "folder")
                }
            }
        }
        .sheet(isPresented: $isShowingOpenSheet) {
            OpenPlaylistSheet(model: model, isPresented: $isShowingOpenSheet)
        }
        .task {
            if let initialSource, case .idle = model.state {
                model.load(initialSource)
            }
        }
    }
}

// MARK: - Sidebar

struct GroupSidebar: View {
    @ObservedObject var model: PlayerModel

    var body: some View {
        List(selection: Binding<String?>(
            get: { model.selectedGroup },
            set: { model.selectedGroup = $0 }
        )) {
            Section {
                row(title: "All Channels", count: model.playlist.items.count, tag: nil)
                ForEach(model.groups, id: \.self) { group in
                    row(title: group, count: model.playlist.groupCounts[group] ?? 0, tag: group)
                }
            } header: {
                Text("Groups")
            }
        }
        .navigationTitle("Groups")
    }

    private func row(title: String, count: Int, tag: String?) -> some View {
        HStack {
            Text(title).lineLimit(1)
            Spacer()
            Text("\(count)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .tag(tag)
        .contentShape(Rectangle())
        .onTapGesture { model.selectedGroup = tag }
    }
}

// MARK: - Channel list

struct ChannelListView: View {
    @ObservedObject var model: PlayerModel

    var body: some View {
        Group {
            switch model.state {
            case .idle:
                ContentPlaceholder(
                    symbol: "tv",
                    title: "No playlist open",
                    message: "Open an M3U file or paste a playlist URL to get started."
                )
            case .loading:
                ProgressView("Loading playlist…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case let .failed(message):
                ContentPlaceholder(
                    symbol: "exclamationmark.triangle",
                    title: "Could not load the playlist",
                    message: message
                )
            case .loaded:
                loadedList
            }
        }
        .navigationTitle(model.selectedGroup ?? "Channels")
    }

    @ViewBuilder
    private var loadedList: some View {
        let items = model.filteredItems
        if items.isEmpty {
            ContentPlaceholder(
                symbol: "magnifyingglass",
                title: "Nothing matches",
                message: "Try a different search or pick another group."
            )
        } else {
            List(items) { item in
                Button {
                    model.play(item)
                } label: {
                    ChannelRow(item: item, isPlaying: model.nowPlaying?.id == item.id)
                }
                .buttonStyle(.plain)
            }
            .searchable(text: $model.searchText, prompt: "Search channels")
        }
    }
}

struct ChannelRow: View {
    let item: PlaylistItem
    let isPlaying: Bool

    var body: some View {
        HStack(spacing: 10) {
            logo
            VStack(alignment: .leading, spacing: 2) {
                Text(item.displayName)
                    .lineLimit(1)
                if let group = item.group {
                    Text(group)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if isPlaying {
                Image(systemName: "speaker.wave.2.fill")
                    .foregroundStyle(.tint)
            } else if item.isLive {
                Text("LIVE")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var logo: some View {
        if let url = item.logoURL {
            AsyncImage(url: url) { image in
                image.resizable().aspectRatio(contentMode: .fit)
            } placeholder: {
                placeholderLogo
            }
            .frame(width: 32, height: 32)
        } else {
            placeholderLogo.frame(width: 32, height: 32)
        }
    }

    private var placeholderLogo: some View {
        RoundedRectangle(cornerRadius: 4)
            .fill(.quaternary)
            .overlay(Image(systemName: "tv").font(.caption).foregroundStyle(.secondary))
    }
}

// MARK: - Player

struct PlayerPane: View {
    @ObservedObject var model: PlayerModel

    var body: some View {
        VStack(spacing: 0) {
            if model.nowPlaying == nil {
                ContentPlaceholder(
                    symbol: "play.tv",
                    title: "Nothing playing",
                    message: "Pick a channel to start watching."
                )
            } else {
                VideoPlayer(player: model.engine.player)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.black)
            }

            if let error = model.playbackError {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            transportBar
        }
        .navigationTitle(model.nowPlaying?.displayName ?? "Player")
    }

    private var transportBar: some View {
        HStack(spacing: 16) {
            Button {
                model.playPrevious()
            } label: {
                Image(systemName: "backward.fill")
            }
            Button {
                model.togglePlayPause()
            } label: {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
            }
            Button {
                model.playNext()
            } label: {
                Image(systemName: "forward.fill")
            }
            Button {
                model.stop()
            } label: {
                Image(systemName: "stop.fill")
            }

            if let item = model.nowPlaying {
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.displayName).font(.callout).lineLimit(1)
                    Text(item.url.absoluteString)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
        }
        .buttonStyle(.borderless)
        .disabled(model.nowPlaying == nil)
        .padding(10)
    }
}

// MARK: - Open sheet

struct OpenPlaylistSheet: View {
    @ObservedObject var model: PlayerModel
    @Binding var isPresented: Bool
    @ViewState private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Open Playlist").font(.headline)

            TextField("Path or https:// URL", text: $text)
                .textFieldStyle(.roundedBorder)
                .onSubmit(open)

            if !model.recentSources.isEmpty {
                Text("Recent").font(.subheadline).foregroundStyle(.secondary)
                ForEach(model.recentSources, id: \.self) { source in
                    Button(source) {
                        text = source
                        open()
                    }
                    .buttonStyle(.plain)
                    .lineLimit(1)
                }
            }

            HStack {
                Spacer()
                Button("Cancel") { isPresented = false }
                Button("Open", action: open)
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(minWidth: 420)
    }

    private func open() {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        model.load(trimmed)
        isPresented = false
    }
}

// MARK: - Shared

struct ContentPlaceholder: View {
    let symbol: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text(title).font(.headline)
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

#endif
