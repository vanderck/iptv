import Foundation
import M3UKit

#if os(macOS) && canImport(SwiftUI) && canImport(AVKit)
import SwiftUI

/// A movie or series page in the style of the TV app: full-bleed backdrop,
/// title and metadata over a gradient, Play up front, episodes below.
struct TVDetailView: View {
    @ObservedObject var model: TVModel
    let stream: XtreamStream

    @Environment(\.dismiss) private var dismiss
    @State private var movie: XtreamMovieDetails?
    @State private var series: XtreamSeriesDetails?
    @State private var season: Int?
    @State private var loadError: String?

    private var info: XtreamMediaInfo? { movie?.info ?? series?.info }
    private var backdrop: URL? { info?.backdropURL ?? stream.backdropURL ?? info?.posterURL ?? stream.iconURL }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 40) {
                header
                if stream.section == .series { episodes }
                if let cast = info?.cast { credits(cast: cast) }
            }
            .padding(.bottom, 60)
        }
        .ignoresSafeArea(edges: .top)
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
        .task(id: stream.id) { await load() }
    }

    // MARK: Header

    private var header: some View {
        ZStack(alignment: .bottomLeading) {
            RemoteImage(url: backdrop) {
                LinearGradient(colors: [.indigo.opacity(0.5), TVStyle.background], startPoint: .top, endPoint: .bottom)
            }
            .frame(height: 600)
            .frame(maxWidth: .infinity)
            .blur(radius: info?.backdropURL ?? stream.backdropURL == nil ? 30 : 0)
            .clipped()

            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.2),
                    .init(color: TVStyle.background.opacity(0.9), location: 0.78),
                    .init(color: TVStyle.background, location: 1),
                ],
                startPoint: .top, endPoint: .bottom
            )
            LinearGradient(colors: [TVStyle.background.opacity(0.85), .clear], startPoint: .leading, endPoint: .trailing)

            HStack(alignment: .bottom, spacing: 40) {
                VStack(alignment: .leading, spacing: 16) {
                    Text(stream.name)
                        .font(.system(size: 50, weight: .bold))
                        .lineLimit(2)
                    TVMetadataLine(stream: merged, extra: [info?.duration].compactMap { $0 })
                    if let plot = info?.plot ?? stream.plot {
                        Text(plot)
                            .font(.system(size: 17))
                            .foregroundStyle(.white.opacity(0.85))
                            .lineLimit(5)
                            .frame(maxWidth: 680, alignment: .leading)
                    }
                    if let director = info?.director {
                        Text("Director: \(director)")
                            .font(.system(size: 14))
                            .foregroundStyle(TVStyle.secondaryText)
                    }
                    actions.padding(.top, 8)
                    if let loadError {
                        Text(loadError).font(.callout).foregroundStyle(.red)
                    }
                }
                Spacer()
            }
            .padding(.horizontal, TVStyle.horizontalInset)
            .padding(.bottom, 20)
        }
        .frame(height: 600)
    }

    @ViewBuilder
    private var actions: some View {
        HStack(spacing: 14) {
            switch stream.section {
            case .movies:
                TVPillButton(title: "Play", systemImage: "play.fill", prominent: true) {
                    model.play(stream, containerExtension: movie?.containerExtension)
                }
            case .series:
                if let first = firstEpisode {
                    TVPillButton(
                        title: "Play S\(first.season), E\(first.episodeNumber)",
                        systemImage: "play.fill",
                        prominent: true
                    ) { model.play(first, of: stream) }
                } else if series == nil, loadError == nil {
                    ProgressView().controlSize(.small).padding(.horizontal, 20)
                }
            case .live:
                TVPillButton(title: "Watch", systemImage: "play.fill", prominent: true) { model.play(stream) }
            }
            TVPillButton(
                title: model.isFavorite(stream) ? "In Favorites" : "Add to Favorites",
                systemImage: model.isFavorite(stream) ? "checkmark" : "plus"
            ) { model.toggleFavorite(stream) }
        }
    }

    /// The list stream merged with fuller details, for the metadata line.
    private var merged: XtreamStream {
        var copy = stream
        if let info {
            copy.genre = info.genre ?? copy.genre
            copy.releaseDate = info.releaseDate ?? copy.releaseDate
            copy.rating = info.rating ?? copy.rating
        }
        return copy
    }

    // MARK: Episodes

    private var firstEpisode: XtreamEpisode? {
        guard let series, let first = series.seasons.first else { return nil }
        return series.episodesBySeason[season ?? first]?.first
    }

    @ViewBuilder
    private var episodes: some View {
        if let series, !series.seasons.isEmpty {
            VStack(alignment: .leading, spacing: 18) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(series.seasons, id: \.self) { number in
                            TVFocusable(scale: 1.05, action: { season = number }) { focused in
                                Text("Season \(number)")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(focused ? Color.black : (season == number ? .white : TVStyle.secondaryText))
                                    .padding(.horizontal, 18)
                                    .padding(.vertical, 9)
                                    .background(Capsule().fill(
                                        focused ? Color.white : (season == number ? Color.white.opacity(0.18) : Color.clear)
                                    ))
                            }
                        }
                    }
                    .padding(.horizontal, TVStyle.horizontalInset)
                    .padding(.vertical, 8)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 28) {
                        ForEach(series.episodesBySeason[season ?? series.seasons[0]] ?? []) { episode in
                            TVEpisodeCard(episode: episode, fallbackArt: backdrop) {
                                model.play(episode, of: stream)
                            }
                        }
                    }
                    .padding(.horizontal, TVStyle.horizontalInset)
                    .padding(.vertical, 24)
                }
                .padding(.vertical, -24)
            }
        } else if series != nil {
            Text("No episodes are available yet.")
                .foregroundStyle(TVStyle.secondaryText)
                .padding(.horizontal, TVStyle.horizontalInset)
        }
    }

    private func credits(cast: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Cast").font(.system(size: 22, weight: .semibold))
            Text(cast).foregroundStyle(TVStyle.secondaryText).frame(maxWidth: 800, alignment: .leading)
        }
        .padding(.horizontal, TVStyle.horizontalInset)
    }

    private func load() async {
        loadError = nil
        switch stream.section {
        case .movies:
            movie = await model.movieDetails(stream)
        case .series:
            do {
                let details = try await model.seriesDetails(stream)
                series = details
                if season == nil { season = details.seasons.first }
            } catch {
                loadError = TVModel.message(for: error)
            }
        case .live:
            break
        }
    }
}

struct TVEpisodeCard: View {
    let episode: XtreamEpisode
    let fallbackArt: URL?
    let action: () -> Void

    var body: some View {
        TVFocusable(action: action) { focused in
            VStack(alignment: .leading, spacing: 8) {
                ZStack(alignment: .bottomLeading) {
                    RemoteImage(url: episode.imageURL ?? fallbackArt) {
                        Color.white.opacity(0.08)
                    }
                    .frame(width: 320, height: 180)
                    .clipped()
                    if focused {
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 44))
                            .foregroundStyle(.white)
                            .shadow(radius: 8)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(width: 320, height: 180)
                .clipShape(RoundedRectangle(cornerRadius: TVStyle.cornerRadius, style: .continuous))

                Text("EPISODE \(episode.episodeNumber)")
                    .font(.system(size: 12, weight: .bold))
                    .tracking(1)
                    .foregroundStyle(TVStyle.secondaryText)
                Text(episode.title)
                    .font(.system(size: 16, weight: .semibold))
                    .lineLimit(1)
                if let plot = episode.plot {
                    Text(plot)
                        .font(.system(size: 13))
                        .foregroundStyle(TVStyle.secondaryText)
                        .lineLimit(2)
                }
                if let seconds = episode.durationSeconds, seconds > 0 {
                    Text("\(seconds / 60) min")
                        .font(.system(size: 12))
                        .foregroundStyle(TVStyle.secondaryText)
                }
            }
            .frame(width: 320, alignment: .leading)
        }
    }
}

#endif
