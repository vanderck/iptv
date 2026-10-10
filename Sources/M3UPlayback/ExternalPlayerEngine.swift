import Foundation
import M3UKit

#if os(macOS) || os(Linux)

/// A media player binary installed on this machine.
public struct ExternalPlayer: Sendable, Hashable {
    public enum Flavor: String, Sendable, CaseIterable {
        case mpv
        case vlc
        case iina
        case ffplay
        case mplayer
    }

    public var flavor: Flavor
    public var executableURL: URL

    public var name: String { flavor.rawValue }

    public init(flavor: Flavor, executableURL: URL) {
        self.flavor = flavor
        self.executableURL = executableURL
    }

    /// Command-line arguments that carry the playlist's own metadata and headers
    /// through to the player, so authenticated streams keep working.
    public func arguments(for item: PlaylistItem, fullscreen: Bool) -> [String] {
        let url = item.url.absoluteString
        let title = item.displayName
        let userAgent = item.userAgent
        let headers = item.httpHeaders.filter { $0.key.caseInsensitiveCompare("User-Agent") != .orderedSame }

        switch flavor {
        case .mpv:
            var arguments = ["--force-media-title=\(title)"]
            if let userAgent { arguments.append("--user-agent=\(userAgent)") }
            if !headers.isEmpty {
                let fields = headers
                    .map { "\($0.key): \($0.value)" }
                    .sorted()
                    .joined(separator: ",")
                arguments.append("--http-header-fields=\(fields)")
            }
            if fullscreen { arguments.append("--fs") }
            arguments.append(url)
            return arguments

        case .vlc:
            var arguments = ["--meta-title=\(title)", "--play-and-exit"]
            if let userAgent { arguments.append("--http-user-agent=\(userAgent)") }
            if let referer = headers.first(where: { $0.key.caseInsensitiveCompare("Referer") == .orderedSame }) {
                arguments.append("--http-referrer=\(referer.value)")
            }
            if fullscreen { arguments.append("--fullscreen") }
            arguments.append(url)
            return arguments

        case .iina:
            var arguments: [String] = []
            if let userAgent { arguments.append(contentsOf: ["--mpv-user-agent=\(userAgent)"]) }
            if fullscreen { arguments.append("--mpv-fs") }
            arguments.append(url)
            return arguments

        case .ffplay:
            var arguments = ["-window_title", title, "-autoexit"]
            if let userAgent { arguments.append(contentsOf: ["-user_agent", userAgent]) }
            if !headers.isEmpty {
                let fields = headers
                    .map { "\($0.key): \($0.value)\r\n" }
                    .sorted()
                    .joined()
                arguments.append(contentsOf: ["-headers", fields])
            }
            if fullscreen { arguments.append("-fs") }
            arguments.append(url)
            return arguments

        case .mplayer:
            var arguments: [String] = []
            if let userAgent { arguments.append(contentsOf: ["-user-agent", userAgent]) }
            if fullscreen { arguments.append("-fs") }
            arguments.append(url)
            return arguments
        }
    }
}

extension ExternalPlayer {
    /// Executable names to look for, best first: mpv handles hostile IPTV
    /// streams most reliably, and ffplay is the last resort because it has no
    /// real UI.
    static let searchOrder: [Flavor] = [.mpv, .iina, .vlc, .mplayer, .ffplay]

    /// Locations that are not on `PATH` but hold the usual macOS installs.
    static let bundledMacOSPaths: [(Flavor, String)] = [
        (.iina, "/Applications/IINA.app/Contents/MacOS/iina-cli"),
        (.vlc, "/Applications/VLC.app/Contents/MacOS/VLC"),
        (.mpv, "/Applications/mpv.app/Contents/MacOS/mpv"),
        // Apps launched from Finder get a minimal PATH without Homebrew.
        (.mpv, "/opt/homebrew/bin/mpv"),
        (.mpv, "/usr/local/bin/mpv"),
        (.ffplay, "/opt/homebrew/bin/ffplay"),
        (.ffplay, "/usr/local/bin/ffplay"),
    ]

    /// Every supported player installed here, one per flavor, in search order.
    public static func installed() -> [ExternalPlayer] {
        searchOrder.compactMap { flavor in
            if let url = findOnPath(flavor.rawValue) {
                return ExternalPlayer(flavor: flavor, executableURL: url)
            }
            #if os(macOS)
            for (candidate, path) in bundledMacOSPaths
            where candidate == flavor && FileManager.default.isExecutableFile(atPath: path) {
                return ExternalPlayer(flavor: flavor, executableURL: URL(fileURLWithPath: path))
            }
            #endif
            return nil
        }
    }

    /// Finds the best available player, or `nil` if none is installed.
    public static func locate(preferring preferred: Flavor? = nil) -> ExternalPlayer? {
        var order = searchOrder
        if let preferred {
            order.removeAll { $0 == preferred }
            order.insert(preferred, at: 0)
        }

        for flavor in order {
            if let url = findOnPath(flavor.rawValue) {
                return ExternalPlayer(flavor: flavor, executableURL: url)
            }
        }

        #if os(macOS)
        for (flavor, path) in bundledMacOSPaths {
            if preferred == nil || preferred == flavor,
               FileManager.default.isExecutableFile(atPath: path) {
                return ExternalPlayer(flavor: flavor, executableURL: URL(fileURLWithPath: path))
            }
        }
        #endif

        return nil
    }

    /// Resolves an executable name against `PATH` without spawning a shell.
    public static func findOnPath(_ name: String) -> URL? {
        guard let path = ProcessInfo.processInfo.environment["PATH"] else { return nil }
        for directory in path.split(separator: ":") where !directory.isEmpty {
            let candidate = URL(fileURLWithPath: String(directory)).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }
}

/// Plays streams by launching an external player process.
public final class ExternalPlayerEngine: PlaybackEngine {
    public let player: ExternalPlayer
    /// Ask the player to start fullscreen.
    public var fullscreen: Bool
    /// Send the player's own logging to `/dev/null`, which keeps a TUI intact.
    public var suppressPlayerOutput: Bool

    private var process: Process?
    private let lock = NSLock()

    public init(
        player: ExternalPlayer,
        fullscreen: Bool = false,
        suppressPlayerOutput: Bool = true
    ) {
        self.player = player
        self.fullscreen = fullscreen
        self.suppressPlayerOutput = suppressPlayerOutput
    }

    /// Creates an engine using the best player found on this machine.
    public convenience init(
        preferring preferred: ExternalPlayer.Flavor? = nil,
        fullscreen: Bool = false,
        suppressPlayerOutput: Bool = true
    ) throws {
        guard let player = ExternalPlayer.locate(preferring: preferred) else {
            throw PlaybackError.noPlayerAvailable(
                searched: ExternalPlayer.searchOrder.map(\.rawValue)
            )
        }
        self.init(
            player: player,
            fullscreen: fullscreen,
            suppressPlayerOutput: suppressPlayerOutput
        )
    }

    public var isPlaying: Bool {
        lock.lock()
        defer { lock.unlock() }
        return process?.isRunning ?? false
    }

    public func play(_ item: PlaylistItem) throws {
        stop()

        let process = Process()
        process.executableURL = player.executableURL
        process.arguments = player.arguments(for: item, fullscreen: fullscreen)
        if suppressPlayerOutput {
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
        }

        do {
            try process.run()
        } catch {
            throw PlaybackError.launchFailed(
                player: player.name,
                reason: error.localizedDescription
            )
        }

        lock.lock()
        self.process = process
        lock.unlock()
    }

    /// Runs the player and returns when it exits, which is what a CLI wants.
    public func playAndWait(_ item: PlaylistItem) throws {
        try play(item)
        waitUntilFinished()

        lock.lock()
        let status = process?.terminationStatus ?? 0
        lock.unlock()

        // Players report a non-zero status when the user quits mid-stream, so
        // only a launch-level failure is worth surfacing.
        if status > 1 {
            throw PlaybackError.playerFailed(player: player.name, exitCode: status)
        }
    }

    public func waitUntilFinished() {
        lock.lock()
        let running = process
        lock.unlock()
        running?.waitUntilExit()
    }

    /// External players own their own transport controls, so pause and resume
    /// are deliberately no-ops here rather than a lie about what happened.
    public func pause() {}
    public func resume() {}

    public func stop() {
        lock.lock()
        let running = process
        process = nil
        lock.unlock()

        guard let running, running.isRunning else { return }
        running.terminate()
        running.waitUntilExit()
    }
}

#endif
