import Foundation

#if canImport(SwiftUI) && canImport(AVKit)
import SwiftUI
import M3UPlayerUI

/// The shipping app: a window holding the player, optionally opening a playlist
/// passed on the command line.
@main
struct M3UPlayerApp: App {
    var body: some Scene {
        WindowGroup {
            M3UPlayerRootView(initialSource: Self.playlistArgument)
        }
    }

    /// First non-flag argument, so `M3UPlayerApp ~/iptv.m3u` opens that playlist.
    static var playlistArgument: String? {
        ProcessInfo.processInfo.arguments
            .dropFirst()
            .first { !$0.hasPrefix("-") }
    }
}

#else

/// SwiftUI and AVKit are Apple-only, so on other platforms the app target builds
/// to a stub that points at the CLI.
@main
struct M3UPlayerAppUnavailable {
    static func main() {
        print("The SwiftUI player needs macOS or iOS. Use the `m3u` command-line player instead.")
    }
}

#endif
