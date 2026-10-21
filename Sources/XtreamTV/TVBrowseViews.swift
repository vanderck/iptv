import Foundation
import M3UKit

#if os(macOS) && canImport(SwiftUI) && canImport(AVKit)
import SwiftUI
import AppKit

/// The whole app: sign-in until there is an account, then tvOS-style tabs,
/// with detail pages pushed on top and the player covering everything.
public struct TVRootView: View {
    @StateObject private var model = TVModel()
    @State private var path = NavigationPath()

    public init() {}

    public var body: some View {
        ZStack {
            TVStyle.background.ignoresSafeArea()

            switch model.phase {
            case .ready:
                NavigationStack(path: $path) {
                    TVTabContainer(model: model, path: $path)
                        .navigationDestination(for: XtreamStream.self) { stream in
                            TVDetailView(model: model, stream: stream)
                        }
                        .navigationDestination(for: TVShelf.self) { shelf in
                            TVCategoryGridView(model: model, shelf: shelf, path: $path)
                        }
                        .toolbar(.hidden, for: .windowToolbar)
                }
            default:
                TVSignInView(model: model)
            }

            if let toast = model.toast {
                Text(toast)
                    .font(.system(size: 15, weight: .medium))
                    .padding(.horizontal, 22)
                    .padding(.vertical, 12)
                    .background(.ultraThinMaterial, in: Capsule())
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 30)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(20)
            }

            if model.nowPlaying != nil {
                TVPlayerView(model: model)
                    .transition(.opacity)
                    .zIndex(10)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: model.nowPlaying)
        .animation(.easeInOut(duration: 0.25), value: model.toast)
        .preferredColorScheme(.dark)
        .frame(minWidth: 960, minHeight: 600)
        .onAppear {
            ScrollRouter.install()
            model.restoreSession()
        }
        .onChange(of: model.tab) { _ in path = NavigationPath() }
    }
}

// MARK: - Tabs

struct TVTabContainer: View {
    @ObservedObject var model: TVModel
    @Binding var path: NavigationPath

    var body: some View {
        ZStack(alignment: .top) {
            Group {
                switch model.tab {
                case .home: TVHomeView(model: model, path: $path)
                case .live: TVSectionView(model: model, section: .live, path: $path)
                case .movies: TVSectionView(model: model, section: .movies, path: $path)
                case .series: TVSectionView(model: model, section: .series, path: $path)
                case .search: TVSearchView(model: model, path: $path)
                case .settings: TVSettingsView(model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            TVTabBar(model: model)
                .padding(.top, 18)
        }
        .background(TVStyle.background)
    }
}

/// The floating, centered pill of tabs at the top of every tvOS app.
struct TVTabBar: View {
    @ObservedObject var model: TVModel
    @Namespace private var selection

    var body: some View {
        HStack(spacing: 4) {
            ForEach(TVModel.Tab.allCases) { tab in
                TVFocusable(scale: 1.05, action: { model.tab = tab }) { focused in
                    label(for: tab)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(foreground(tab: tab, focused: focused))
                        .padding(.horizontal, 20)
                        .padding(.vertical, 9)
                        .background {
                            if focused {
                                Capsule().fill(Color.white)
                            } else if model.tab == tab {
                                Capsule().fill(Color.white.opacity(0.18))
                                    .matchedGeometryEffect(id: "tab", in: selection)
                            }
                        }
                }
            }
        }
        .padding(6)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.08)))
        .animation(TVStyle.focusSpring, value: model.tab)
    }

    @ViewBuilder
    private func label(for tab: TVModel.Tab) -> some View {
        switch tab {
        case .search: Image(systemName: "magnifyingglass")
        case .settings: Image(systemName: "gearshape")
        default: Text(tab.rawValue)
        }
    }

    private func foreground(tab: TVModel.Tab, focused: Bool) -> Color {
        if focused { return .black }
        return model.tab == tab ? .white : TVStyle.secondaryText
    }
}

// MARK: - Home

struct TVHomeView: View {
    @ObservedObject var model: TVModel
    @Binding var path: NavigationPath

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: 34) {
                if !model.featured.isEmpty {
                    TVHeroCarousel(model: model, items: model.featured) { open($0) }
                } else {
                    Color.clear.frame(height: 90)
                }

                let shelves = model.homeShelves
                if !shelves.contains(where: { $0.id == "home-favorites" }) {
                    TVFavoritesHint()
                }
                if shelves.isEmpty {
                    TVLoadingOrEmpty(isLoading: model.isLoadingAnything, message: "Nothing here yet.")
                }
                ForEach(shelves) { shelf in
                    TVShelfView(model: model, shelf: shelf, onShowAll: { path.append($0) }, onSelect: open)
                        .equatable()
                }
            }
            .padding(.bottom, 60)
        }
        .ignoresSafeArea(edges: .top)
    }

    private func open(_ stream: XtreamStream) {
        if stream.section == .live { model.play(stream) } else { path.append(stream) }
    }
}

/// The full-bleed banner at the top of Home, cycling through featured titles.
struct TVHeroCarousel: View {
    @ObservedObject var model: TVModel
    let items: [XtreamStream]
    let onSelect: (XtreamStream) -> Void

    @State private var index = 0
    private let timer = Timer.publish(every: 8, on: .main, in: .common).autoconnect()

    var body: some View {
        let item = items[min(index, items.count - 1)]
        ZStack(alignment: .bottomLeading) {
            RemoteImage(url: item.backdropURL ?? item.iconURL) {
                LinearGradient(colors: [.indigo.opacity(0.6), TVStyle.background], startPoint: .top, endPoint: .bottom)
            }
            .frame(height: 520)
            .frame(maxWidth: .infinity)
            .clipped()
            .id(item.id)
            .transition(.opacity)

            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.35),
                    .init(color: TVStyle.background.opacity(0.85), location: 0.8),
                    .init(color: TVStyle.background, location: 1),
                ],
                startPoint: .top, endPoint: .bottom
            )
            LinearGradient(colors: [TVStyle.background.opacity(0.7), .clear], startPoint: .leading, endPoint: .center)

            VStack(alignment: .leading, spacing: 14) {
                Text(item.section == .series ? "SERIES" : "MOVIE")
                    .font(.system(size: 13, weight: .bold))
                    .tracking(2)
                    .foregroundStyle(TVStyle.secondaryText)
                Text(item.name)
                    .font(.system(size: 46, weight: .bold))
                    .lineLimit(2)
                    .frame(maxWidth: 700, alignment: .leading)
                TVMetadataLine(stream: item)
                if let plot = item.plot {
                    Text(plot)
                        .font(.system(size: 16))
                        .foregroundStyle(.white.opacity(0.8))
                        .lineLimit(3)
                        .frame(maxWidth: 620, alignment: .leading)
                }
                HStack(spacing: 14) {
                    TVPillButton(title: "Details", systemImage: "info.circle", prominent: true) { onSelect(item) }
                    TVPillButton(title: model.isFavorite(item) ? "Favorited" : "Favorite",
                                 systemImage: model.isFavorite(item) ? "checkmark" : "plus") {
                        model.toggleFavorite(item)
                    }
                    Spacer()
                    HStack(spacing: 8) {
                        ForEach(items.indices, id: \.self) { dot in
                            Circle()
                                .fill(dot == index ? Color.white : Color.white.opacity(0.3))
                                .frame(width: 7, height: 7)
                                .onTapGesture { withAnimation { index = dot } }
                        }
                    }
                }
                .padding(.top, 6)
            }
            .padding(.horizontal, TVStyle.horizontalInset)
            .padding(.bottom, 30)
        }
        .frame(height: 520)
        .onReceive(timer) { _ in
            withAnimation(.easeInOut(duration: 0.8)) { index = (index + 1) % items.count }
        }
    }
}

// MARK: - Section pages

struct TVSectionView: View {
    @ObservedObject var model: TVModel
    let section: XtreamSection
    @Binding var path: NavigationPath

    var body: some View {
        let shelves = model.shelves(for: section)
        ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: 34) {
                Color.clear.frame(height: 70)
                if let error = model.sectionErrors[section] {
                    TVMessage(symbol: "exclamationmark.triangle", title: "Couldn’t load", message: error) {
                        TVPillButton(title: "Try Again", systemImage: "arrow.clockwise") { model.loadSection(section) }
                    }
                } else if shelves.isEmpty {
                    TVLoadingOrEmpty(
                        isLoading: model.loadingSections.contains(section),
                        message: "Your provider has nothing in \(title)."
                    )
                }
                ForEach(shelves) { shelf in
                    TVShelfView(model: model, shelf: shelf, onShowAll: { path.append($0) }) { stream in
                        if stream.section == .live { model.play(stream) } else { path.append(stream) }
                    }
                    .equatable()
                }
            }
            .padding(.bottom, 60)
        }
    }

    private var title: String {
        switch section {
        case .live: return "Live TV"
        case .movies: return "Movies"
        case .series: return "Series"
        }
    }
}

// MARK: - Shelves and cards

/// One row of cards.
///
/// It deliberately does not observe the model: with thousands of cards on a
/// page, re-rendering every shelf on every model change is what made vertical
/// scrolling crawl. It redraws only when its shelf or the favorites change.
struct TVShelfView: View, Equatable {
    let model: TVModel
    let shelf: TVShelf
    let favorites: Set<String>
    let onSelect: (XtreamStream) -> Void
    let onShowAll: ((TVShelf) -> Void)?

    init(
        model: TVModel,
        shelf: TVShelf,
        onShowAll: ((TVShelf) -> Void)? = nil,
        onSelect: @escaping (XtreamStream) -> Void
    ) {
        self.model = model
        self.shelf = shelf
        self.favorites = model.favorites
        self.onShowAll = onShowAll
        self.onSelect = onSelect
    }

    static func == (lhs: TVShelfView, rhs: TVShelfView) -> Bool {
        // Shelves are rebuilt as fresh arrays, so comparing every item would
        // walk the whole catalog on the main thread; id and count identify a
        // shelf's contents well enough, and favorites are compared directly.
        lhs.shelf.id == rhs.shelf.id
            && lhs.shelf.items.count == rhs.shelf.items.count
            && lhs.shelf.items.first?.id == rhs.shelf.items.first?.id
            && lhs.favorites == rhs.favorites
    }

    /// Huge categories are capped so a shelf stays cheap to lay out; the
    /// title opens the whole category as a grid.
    private let limit = 100

    /// The title, which opens the full category when there is one to open.
    @ViewBuilder
    private var header: some View {
        let label = HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(shelf.title)
                .font(.system(size: 22, weight: .semibold))
            Text("\(shelf.items.count)")
                .font(.system(size: 15, weight: .medium).monospacedDigit())
                .foregroundStyle(TVStyle.secondaryText)
        }
        if let onShowAll {
            TVFocusable(scale: 1.02, action: { onShowAll(shelf) }) { hovered in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    label
                    Text("See All")
                        .font(.system(size: 15, weight: .semibold))
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .bold))
                }
                .foregroundStyle(hovered ? Color.white : Color.white.opacity(0.92))
                .padding(.vertical, 4)
            }
        } else {
            label
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
                .padding(.horizontal, TVStyle.horizontalInset)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 28) {
                    ForEach(shelf.items.prefix(limit)) { stream in
                        TVCard(
                            model: model,
                            stream: stream,
                            isFavorite: favorites.contains(stream.id)
                        ) { onSelect(stream) }
                    }
                }
                .padding(.horizontal, TVStyle.horizontalInset)
                .padding(.vertical, 24)
            }
            .padding(.vertical, -24)
        }
    }
}

/// A poster (movies, series) or a 16:9 channel tile (live), with the title
/// underneath that fades in when focused, as on the TV app.
struct TVCard: View {
    let model: TVModel
    let stream: XtreamStream
    let isFavorite: Bool
    let action: () -> Void

    private var isPoster: Bool { stream.section != .live }
    private var size: CGSize { isPoster ? CGSize(width: 170, height: 255) : CGSize(width: 250, height: 141) }

    var body: some View {
        TVFocusable(action: action) { focused in
            VStack(alignment: .leading, spacing: 10) {
                artwork(focused: focused)
                    .frame(width: size.width, height: size.height)
                    .clipShape(RoundedRectangle(cornerRadius: TVStyle.cornerRadius, style: .continuous))
                    .overlay(alignment: .topTrailing) {
                        // Always shown when favorited; on hover otherwise, as
                        // the one-click way to tag a favorite.
                        if isFavorite || focused {
                            TVFavoriteStar(isFavorite: isFavorite) { model.toggleFavorite(stream) }
                                .padding(8)
                        }
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: TVStyle.cornerRadius, style: .continuous)
                            .strokeBorder(Color.white.opacity(focused ? 0.5 : 0.06), lineWidth: focused ? 2 : 1)
                    }

                Text(stream.name)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(focused ? Color.white : TVStyle.secondaryText)
                    .lineLimit(1)
                    .frame(width: size.width, alignment: .leading)
            }
        }
        .contextMenu {
            Button(isFavorite ? "Remove from Favorites" : "Add to Favorites") {
                model.toggleFavorite(stream)
            }
            if stream.section != .series {
                Button("Play") { model.play(stream) }
                ForEach(model.installedPlayers, id: \.flavor) { player in
                    Button("Play in \(player.displayName)") { model.play(stream, in: player) }
                }
            }
        }
    }

    @ViewBuilder
    private func artwork(focused: Bool) -> some View {
        if isPoster {
            RemoteImage(url: stream.iconURL) { posterPlaceholder }
        } else {
            // Channel logos are transparent PNGs of every aspect ratio; centre
            // them on a platter rather than cropping.
            ZStack {
                LinearGradient(
                    colors: [Color.white.opacity(focused ? 0.22 : 0.12), Color.white.opacity(0.04)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
                RemoteImage(url: stream.iconURL, contentMode: .fit) {
                    Text(stream.name)
                        .font(.system(size: 18, weight: .bold))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .padding()
                }
                .padding(22)
                if let number = stream.number {
                    Text("\(number)")
                        .font(.system(size: 11, weight: .bold).monospacedDigit())
                        .foregroundStyle(TVStyle.secondaryText)
                        .padding(8)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                }
            }
        }
    }

    private var posterPlaceholder: some View {
        ZStack {
            LinearGradient(colors: [Color.white.opacity(0.14), Color.white.opacity(0.04)], startPoint: .top, endPoint: .bottom)
            VStack(spacing: 8) {
                Image(systemName: stream.section == .series ? "tv" : "film")
                    .font(.system(size: 28))
                    .foregroundStyle(TVStyle.secondaryText)
                Text(stream.name)
                    .font(.system(size: 14, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .padding(.horizontal, 12)
            }
        }
    }
}

struct TVMetadataLine: View {
    let stream: XtreamStream
    var extra: [String] = []

    var body: some View {
        let parts = [
            stream.releaseDate.map { String($0.prefix(4)) },
            stream.genre,
        ].compactMap { $0 }.filter { !$0.isEmpty } + extra

        HStack(spacing: 10) {
            if let rating = stream.rating {
                Label(String(format: "%.1f", rating), systemImage: "star.fill")
                    .labelStyle(.titleAndIcon)
            }
            ForEach(parts, id: \.self) { part in
                Text(part)
            }
        }
        .font(.system(size: 15, weight: .medium))
        .foregroundStyle(TVStyle.secondaryText)
    }
}

/// The star in a card's corner: click to add to or remove from Favorites
/// without opening the card.
struct TVFavoriteStar: View {
    let isFavorite: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Image(systemName: isFavorite ? "star.fill" : "star")
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(isFavorite ? Color.yellow : Color.white)
            .frame(width: 30, height: 30)
            .background(Circle().fill(isHovered ? Color.black.opacity(0.75) : Color.black.opacity(0.5)))
            .scaleEffect(isHovered ? 1.15 : 1)
            .animation(TVStyle.focusSpring, value: isHovered)
            .contentShape(Circle())
            .onHover { isHovered = $0 }
            .onTapGesture(perform: action)
            .help(isFavorite ? "Remove from Favorites" : "Add to Favorites")
    }
}

/// Stands in for the Favorites shelf on Home until something is tagged.
struct TVFavoritesHint: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Favorites").font(.system(size: 22, weight: .semibold))
            HStack(spacing: 8) {
                Image(systemName: "star")
                Text("Hover over any channel, movie, or series and click the star to add it here.")
            }
            .font(.system(size: 15))
            .foregroundStyle(TVStyle.secondaryText)
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .background(RoundedRectangle(cornerRadius: 12).fill(TVStyle.platter))
        }
        .padding(.horizontal, TVStyle.horizontalInset)
    }
}

// MARK: - Category grid

/// Every title in one category, as a grid: what "See All" opens.
struct TVCategoryGridView: View {
    @ObservedObject var model: TVModel
    let shelf: TVShelf
    @Binding var path: NavigationPath

    @Environment(\.dismiss) private var dismiss

    private var isLive: Bool { shelf.items.first?.section == .live }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 24) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(shelf.title).font(.system(size: 34, weight: .bold))
                    Text("\(shelf.items.count)")
                        .font(.system(size: 18, weight: .medium).monospacedDigit())
                        .foregroundStyle(TVStyle.secondaryText)
                }
                .padding(.top, 80)

                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: isLive ? 250 : 170, maximum: isLive ? 280 : 190), spacing: 28)],
                    alignment: .leading,
                    spacing: 36
                ) {
                    ForEach(shelf.items) { stream in
                        TVCard(
                            model: model,
                            stream: stream,
                            isFavorite: model.favorites.contains(stream.id)
                        ) {
                            if stream.section == .live { model.play(stream) } else { path.append(stream) }
                        }
                    }
                }
            }
            .padding(.horizontal, TVStyle.horizontalInset)
            .padding(.bottom, 60)
        }
        .background(TVStyle.background)
        .overlay(alignment: .topLeading) {
            TVFocusable(scale: 1.1, action: { dismiss() }) { focused in
                Image(systemName: "chevron.left")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(focused ? Color.black : Color.white)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(focused ? Color.white : Color.black.opacity(0.4)))
            }
            .padding(24)
        }
        .onExitCommand { dismiss() }
        .navigationBarBackButtonHidden(true)
    }
}

// MARK: - Search

struct TVSearchView: View {
    @ObservedObject var model: TVModel
    @Binding var path: NavigationPath
    @FocusState private var fieldFocused: Bool

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 34) {
                Color.clear.frame(height: 70)
                HStack(spacing: 14) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(TVStyle.secondaryText)
                    TextField("Channels, Movies, and Series", text: $model.searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 26, weight: .medium))
                        .focused($fieldFocused)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
                .background(RoundedRectangle(cornerRadius: 14).fill(TVStyle.platter))
                .padding(.horizontal, TVStyle.horizontalInset)

                let sections: [(XtreamSection, String)] = [(.live, "Channels"), (.movies, "Movies"), (.series, "Series")]
                let results = sections
                    .map { TVShelf(id: "search-\($0.1)", title: $0.1, items: model.searchResults(in: $0.0)) }
                    .filter { !$0.items.isEmpty }
                if results.isEmpty, model.searchText.trimmingCharacters(in: .whitespaces).count >= 2 {
                    TVMessage(symbol: "magnifyingglass", title: "No Results", message: "Try a different name.") { EmptyView() }
                }
                ForEach(results) { shelf in
                    TVShelfView(model: model, shelf: shelf) { stream in
                        if stream.section == .live { model.play(stream) } else { path.append(stream) }
                    }
                    .equatable()
                }
            }
            .padding(.bottom, 60)
        }
        .onAppear { fieldFocused = true }
    }
}

// MARK: - Settings

struct TVSettingsView: View {
    @ObservedObject var model: TVModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                Color.clear.frame(height: 70)
                Text("Account").font(.system(size: 30, weight: .bold))

                if let account = model.account {
                    VStack(spacing: 1) {
                        row("Username", account.username)
                        row("Server", model.client?.credentials.server.absoluteString ?? "—")
                        row("Status", account.status.isEmpty ? "Active" : account.status)
                        row("Expires", account.expiresAt.map { $0.formatted(date: .long, time: .omitted) } ?? "Never")
                        row("Connections", "\(account.activeConnections ?? 0) of \(account.maxConnections.map { String($0) } ?? "∞")")
                        row("Live format", account.preferredLiveFormat.uppercased())
                        if account.isTrial { row("Plan", "Trial") }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                }

                Text("Player").font(.system(size: 30, weight: .bold)).padding(.top, 10)
                TVPlayerPicker(model: model)

                Text("Library").font(.system(size: 30, weight: .bold)).padding(.top, 10)
                VStack(spacing: 1) {
                    row("Channels", "\(model.streams[.live]?.count ?? 0)")
                    row("Movies", "\(model.streams[.movies]?.count ?? 0)")
                    row("Series", "\(model.streams[.series]?.count ?? 0)")
                    row("Favorites", "\(model.favorites.count)")
                }
                .clipShape(RoundedRectangle(cornerRadius: 14))

                HStack(spacing: 16) {
                    TVPillButton(title: "Refresh Library", systemImage: "arrow.clockwise") { model.reload() }
                    TVPillButton(title: "Sign Out", systemImage: "rectangle.portrait.and.arrow.right") { model.signOut() }
                }
                .padding(.top, 10)
            }
            .frame(maxWidth: 760)
            .padding(.horizontal, TVStyle.horizontalInset)
            .frame(maxWidth: .infinity)
            .padding(.bottom, 60)
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value).foregroundStyle(TVStyle.secondaryText).lineLimit(1).truncationMode(.middle)
        }
        .font(.system(size: 17))
        .padding(.horizontal, 22)
        .padding(.vertical, 15)
        .background(TVStyle.platter)
    }
}

/// Choose between AVKit and the external players installed on this Mac.
struct TVPlayerPicker: View {
    @ObservedObject var model: TVModel

    private var choices: [PlayerChoice] {
        let installed = Set(model.installedPlayers.map(\.flavor.rawValue))
        return PlayerChoice.allCases.filter { choice in
            switch choice {
            case .automatic, .builtIn: return true
            case .inApp: return model.mpvEngine != nil
            default: return installed.contains(choice.rawValue)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ForEach(choices) { choice in
                    TVFocusable(scale: 1.05, action: { model.playerChoice = choice }) { focused in
                        HStack(spacing: 6) {
                            if model.playerChoice == choice { Image(systemName: "checkmark") }
                            Text(choice.title)
                        }
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(focused ? Color.black : .white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(
                            focused ? Color.white : (model.playerChoice == choice ? Color.white.opacity(0.22) : TVStyle.platter)
                        ))
                    }
                }
            }
            Text(explanation)
                .font(.system(size: 14))
                .foregroundStyle(TVStyle.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var explanation: String {
        switch model.playerChoice {
        case .automatic:
            return "HLS and MP4 play through Apple's player; MKV, AVI, raw TS, and anything it rejects play in the app through mpv."
        case .builtIn:
            return "Everything plays through Apple's player. Formats it cannot decode will show an error."
        case .inApp:
            return "Everything plays in the app through mpv, the engine IINA uses."
        default:
            return "Every stream opens in \(model.playerChoice.title). Right-click a card to pick a player for one stream."
        }
    }
}

// MARK: - Sign in

struct TVSignInView: View {
    @ObservedObject var model: TVModel
    @State private var server = ""
    @State private var username = ""
    @State private var password = ""

    var body: some View {
        VStack(spacing: 28) {
            appIcon
            VStack(spacing: 8) {
                Text("Sign In to Your Provider").font(.system(size: 34, weight: .bold))
                Text("Enter your Xtream Codes details, or paste an M3U link that includes them.")
                    .font(.system(size: 16))
                    .foregroundStyle(TVStyle.secondaryText)
            }

            VStack(spacing: 12) {
                field("Server (http://host:port)", text: $server)
                field("Username", text: $username)
                SecureField("Password", text: $password)
                    .modifier(TVFieldStyle())
                    .onSubmit(submit)
            }
            .frame(width: 460)

            switch model.phase {
            case .signingIn:
                ProgressView().controlSize(.large)
            case let .failed(message):
                Text(message).foregroundStyle(.red).multilineTextAlignment(.center).frame(maxWidth: 460)
            default:
                EmptyView()
            }

            TVPillButton(title: "Sign In", prominent: true, action: submit)
                .keyboardShortcut(.defaultAction)
                .disabled(model.phase == .signingIn)
        }
        .padding(60)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RadialGradient(colors: [Color.indigo.opacity(0.35), TVStyle.background], center: .top, startRadius: 0, endRadius: 700)
        )
        .onAppear {
            if server.isEmpty { server = model.savedServer }
            if username.isEmpty { username = model.savedUsername }
        }
    }

    /// The app icon when running as a bundle (it comes from the bundle's
    /// .icns); a symbol when launched with `swift run`, which has none.
    @ViewBuilder
    private var appIcon: some View {
        if Bundle.main.bundleURL.pathExtension == "app" {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 112, height: 112)
        } else {
            Image(systemName: "play.tv.fill")
                .font(.system(size: 64))
                .foregroundStyle(.white)
        }
    }

    private func field(_ title: String, text: Binding<String>) -> some View {
        TextField(title, text: text)
            .modifier(TVFieldStyle())
            .onSubmit(submit)
    }

    private func submit() {
        guard let credentials = XtreamCredentials(server: server, username: username, password: password) else {
            return
        }
        model.signIn(credentials)
    }
}

struct TVFieldStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .font(.system(size: 18))
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .background(RoundedRectangle(cornerRadius: 12).fill(TVStyle.platter))
    }
}

// MARK: - Shared

struct TVLoadingOrEmpty: View {
    let isLoading: Bool
    let message: String

    var body: some View {
        Group {
            if isLoading {
                ProgressView().controlSize(.large)
            } else {
                Text(message).foregroundStyle(TVStyle.secondaryText)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 300)
    }
}

struct TVMessage<Actions: View>: View {
    let symbol: String
    let title: String
    let message: String
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 40)).foregroundStyle(TVStyle.secondaryText)
            Text(title).font(.system(size: 22, weight: .semibold))
            Text(message).foregroundStyle(TVStyle.secondaryText).multilineTextAlignment(.center)
            actions().padding(.top, 8)
        }
        .frame(maxWidth: .infinity, minHeight: 300)
    }
}

#endif
