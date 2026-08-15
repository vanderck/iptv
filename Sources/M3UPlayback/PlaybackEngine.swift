import Foundation
import M3UKit

/// Something that can put a playlist entry on screen.
///
/// Two implementations ship with the package: `AVPlaybackEngine`, which decodes
/// in-process on Apple platforms, and `ExternalPlayerEngine`, which hands the
/// stream to mpv, VLC, or ffplay. The CLI uses the latter because a terminal has
/// nowhere to draw video.
public protocol PlaybackEngine: AnyObject {
    /// Starts playing `item`, replacing whatever was playing before.
    func play(_ item: PlaylistItem) throws
    /// Pauses, if the engine supports it.
    func pause()
    /// Resumes after `pause()`.
    func resume()
    /// Stops playback and releases the stream.
    func stop()
    /// Whether media is currently playing.
    var isPlaying: Bool { get }
}

public enum PlaybackError: Error, Sendable {
    /// No external player binary could be found on this machine.
    case noPlayerAvailable(searched: [String])
    /// The named player exists but could not be started.
    case launchFailed(player: String, reason: String)
    /// The player quit with a non-zero exit status.
    case playerFailed(player: String, exitCode: Int32)
    /// The engine cannot run on this platform.
    case unsupportedPlatform(reason: String)
    /// The item's URL is not something the engine can open.
    case unsupportedStream(url: URL, reason: String)
}

extension PlaybackError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case let .noPlayerAvailable(searched):
            return """
            No media player found. Install one of: \(searched.joined(separator: ", ")).
            """
        case let .launchFailed(player, reason):
            return "Could not start \(player): \(reason)"
        case let .playerFailed(player, exitCode):
            return "\(player) exited with code \(exitCode)."
        case let .unsupportedPlatform(reason):
            return reason
        case let .unsupportedStream(url, reason):
            return "Cannot play \(url.absoluteString): \(reason)"
        }
    }
}
