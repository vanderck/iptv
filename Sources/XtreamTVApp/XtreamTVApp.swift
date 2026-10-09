import Foundation

#if os(macOS) && canImport(SwiftUI) && canImport(AVKit)
import SwiftUI
import AppKit
import XtreamTV

/// An Xtream Codes player for the Mac that looks and moves like Apple TV.
@main
struct XtreamTVApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup("Xtream TV") {
            TVRootView()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1440, height: 900)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Launched straight from `swift run`, the binary is not in a bundle and
        // would otherwise start as a background process with no Dock icon.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

#else

@main
struct XtreamTVAppUnavailable {
    static func main() {
        print("Xtream TV is a macOS app. On this platform, use the `m3u` command-line player.")
    }
}

#endif
