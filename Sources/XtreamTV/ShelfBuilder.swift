import Foundation
import M3UKit

#if os(macOS) && canImport(SwiftUI) && canImport(AVKit)

/// Builds the browse shelves from the catalogs.
///
/// Pure, so `TVModel` can run it off the main thread, and careful not to sort
/// or copy whole catalogs: profiling showed full sorts of every movie and
/// series, on the main thread, hanging the app for seconds at a time.
enum ShelfBuilder {
    struct Input {
        var streams: [XtreamSection: [XtreamStream]]
        var categories: [XtreamSection: [XtreamCategory]]
        var favorites: Set<String>
        var recents: [String]
    }

    struct Output {
        var sections: [XtreamSection: [TVShelf]] = [:]
        var home: [TVShelf] = []
        var featured: [XtreamStream] = []
    }

    static func build(_ input: Input) -> Output {
        var output = Output()
        for section in XtreamSection.allCases {
            output.sections[section] = sectionShelves(section, input)
        }
        output.home = homeShelves(input)

        // Newest titles with artwork, across movies and series.
        let hasArt: (XtreamStream) -> Bool = { $0.backdropURL != nil || $0.iconURL != nil }
        let candidates = newest(input.streams[.movies] ?? [], limit: 6, where: hasArt)
            + newest(input.streams[.series] ?? [], limit: 6, where: hasArt)
        output.featured = Array(
            candidates.sorted { ($0.added ?? .distantPast) > ($1.added ?? .distantPast) }.prefix(6)
        )
        return output
    }

    private static func sectionShelves(_ section: XtreamSection, _ input: Input) -> [TVShelf] {
        let all = input.streams[section] ?? []
        var byCategory: [String: [XtreamStream]] = [:]
        var favoriteItems: [XtreamStream] = []
        for stream in all {
            if let id = stream.categoryID { byCategory[id, default: []].append(stream) }
            if input.favorites.contains(stream.id) { favoriteItems.append(stream) }
        }

        var shelves: [TVShelf] = []
        if !favoriteItems.isEmpty {
            shelves.append(TVShelf(id: "\(section.rawValue)-favorites", title: "Favorites", items: favoriteItems))
        }
        if section != .live {
            let recent = newest(all, limit: 30)
            if !recent.isEmpty {
                shelves.append(TVShelf(id: "\(section.rawValue)-new", title: "Recently Added", items: recent))
            }
        }
        for category in input.categories[section] ?? [] {
            guard let items = byCategory[category.id], !items.isEmpty else { continue }
            shelves.append(TVShelf(id: "\(section.rawValue)-\(category.id)", title: category.name, items: items))
        }
        return shelves
    }

    /// The Home page: what you were watching, then a taste of each catalog.
    private static func homeShelves(_ input: Input) -> [TVShelf] {
        // Look up only the ids Home needs instead of indexing every stream.
        let wanted = input.favorites.union(input.recents)
        var found: [String: XtreamStream] = [:]
        if !wanted.isEmpty {
            for list in input.streams.values {
                for index in list.indices where wanted.contains(list[index].id) {
                    found[list[index].id] = list[index]
                }
            }
        }

        var shelves: [TVShelf] = []
        let upNext = input.recents.compactMap { found[$0] }
        if !upNext.isEmpty { shelves.append(TVShelf(id: "home-recents", title: "Up Next", items: upNext)) }

        let favoriteItems = input.favorites.compactMap { found[$0] }.sorted { $0.name < $1.name }
        if !favoriteItems.isEmpty {
            shelves.append(TVShelf(id: "home-favorites", title: "Favorites", items: favoriteItems))
        }
        for (section, title) in [(XtreamSection.movies, "New Movies"), (.series, "New Series")] {
            let items = newest(input.streams[section] ?? [], limit: 25)
            if !items.isEmpty { shelves.append(TVShelf(id: "home-\(section.rawValue)", title: title, items: items)) }
        }
        if let live = input.streams[.live], !live.isEmpty {
            shelves.append(TVShelf(id: "home-live", title: "Live Channels", items: Array(live.prefix(25))))
        }
        return shelves
    }

    /// The `limit` most recently added entries, newest first, in one pass and
    /// without sorting or copying the whole catalog.
    static func newest(
        _ items: [XtreamStream],
        limit: Int,
        where include: (XtreamStream) -> Bool = { _ in true }
    ) -> [XtreamStream] {
        var top: [(added: Date, index: Int)] = []
        top.reserveCapacity(limit + 1)
        for index in items.indices {
            guard let added = items[index].added else { continue }
            if top.count == limit, let last = top.last, added <= last.added { continue }
            guard include(items[index]) else { continue }
            let position = top.firstIndex { $0.added < added } ?? top.count
            top.insert((added, index), at: position)
            if top.count > limit { top.removeLast() }
        }
        return top.map { items[$0.index] }
    }
}

#endif
