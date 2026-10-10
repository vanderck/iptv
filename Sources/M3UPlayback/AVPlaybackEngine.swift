import Foundation
import M3UKit

#if canImport(AVFoundation)
import AVFoundation

/// Plays streams in-process with AVFoundation.
///
/// `player` is exposed so SwiftUI can hand it straight to `VideoPlayer`.
public final class AVPlaybackEngine: PlaybackEngine {
    public let player: AVPlayer

    /// The entry currently loaded, if any.
    public private(set) var currentItem: PlaylistItem?

    /// Called when the current item plays to its end. Live streams never fire it.
    public var onPlaybackEnded: (() -> Void)?

    /// Called when AVFoundation reports that the item failed.
    public var onPlaybackFailed: ((Error) -> Void)?

    private var endObserver: NSObjectProtocol?
    private var failureObserver: NSObjectProtocol?
    private var statusObservation: NSKeyValueObservation?

    public init(player: AVPlayer = AVPlayer()) {
        self.player = player
        // Streams should start as soon as there is enough buffered, not wait
        // for a conservative full-buffer heuristic.
        self.player.automaticallyWaitsToMinimizeStalling = false
    }

    deinit {
        removeObservers()
    }

    public var isPlaying: Bool {
        player.timeControlStatus == .playing
    }

    public func play(_ item: PlaylistItem) throws {
        guard item.url.scheme != nil else {
            throw PlaybackError.unsupportedStream(url: item.url, reason: "the URL has no scheme")
        }
        if let scheme = item.url.scheme?.lowercased(),
           !["http", "https", "file"].contains(scheme) {
            throw PlaybackError.unsupportedStream(
                url: item.url,
                reason: "AVFoundation cannot open \(scheme) streams; use an external player"
            )
        }

        removeObservers()

        let asset = AVURLAsset(url: item.url, options: assetOptions(for: item))
        let playerItem = AVPlayerItem(asset: asset)
        observe(playerItem)

        currentItem = item
        player.replaceCurrentItem(with: playerItem)
        player.play()
    }

    public func pause() {
        player.pause()
    }

    public func resume() {
        player.play()
    }

    public func stop() {
        player.pause()
        removeObservers()
        player.replaceCurrentItem(with: nil)
        currentItem = nil
    }

    /// Playlists carry per-stream headers, and many providers reject requests
    /// without them. `AVURLAssetHTTPHeaderFieldsKey` is the only way to attach
    /// them to an `AVURLAsset`; it is long-standing but undocumented, so the
    /// options are only added when the playlist actually asks for headers.
    private func assetOptions(for item: PlaylistItem) -> [String: Any]? {
        guard !item.httpHeaders.isEmpty else { return nil }
        return ["AVURLAssetHTTPHeaderFieldsKey": item.httpHeaders]
    }

    private func observe(_ playerItem: AVPlayerItem) {
        // A container or codec AVFoundation cannot open never posts the
        // failed-to-play-to-end notification; the item just turns `.failed`.
        statusObservation = playerItem.observe(\.status, options: [.new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            DispatchQueue.main.async {
                guard let self, self.player.currentItem === item else { return }
                self.onPlaybackFailed?(
                    item.error ?? PlaybackError.unsupportedStream(
                        url: self.currentItem?.url ?? URL(fileURLWithPath: "/"),
                        reason: "AVFoundation cannot play this format"
                    )
                )
            }
        }
        let center = NotificationCenter.default
        endObserver = center.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: playerItem,
            queue: .main
        ) { [weak self] _ in
            self?.onPlaybackEnded?()
        }
        failureObserver = center.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: playerItem,
            queue: .main
        ) { [weak self] notification in
            let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            self?.onPlaybackFailed?(
                error ?? PlaybackError.unsupportedStream(
                    url: self?.currentItem?.url ?? URL(fileURLWithPath: "/"),
                    reason: "the stream stopped unexpectedly"
                )
            )
        }
    }

    private func removeObservers() {
        let center = NotificationCenter.default
        if let endObserver { center.removeObserver(endObserver) }
        if let failureObserver { center.removeObserver(failureObserver) }
        endObserver = nil
        failureObserver = nil
        statusObservation?.invalidate()
        statusObservation = nil
    }
}

#endif
