import Foundation
import M3UKit

#if os(macOS) && canImport(SwiftUI) && canImport(AVKit)
import SwiftUI
import AVKit

/// Full-window playback. Movies and episodes get AVKit's own floating
/// transport; live channels get a tvOS-style info banner with the guide, and
/// the arrow keys change channel like the remote's swipe.
struct TVPlayerView: View {
    @ObservedObject var model: TVModel

    @ViewState private var showsOverlay = true
    @ViewState private var hideTask: Task<Void, Never>?
    @FocusState private var focused: Bool

    private var isLive: Bool { model.nowPlaying?.item.isLive ?? false }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if model.nowPlaying?.usesMPV == true, let mpv = model.mpvEngine {
                MPVVideoView(engine: mpv)
                    .ignoresSafeArea()
            } else {
                // Our own transport (with the scrubber) replaces AVKit's, so
                // both engines look and behave the same.
                PlayerLayerView(player: model.engine.player, showsControls: false)
                    .ignoresSafeArea()
            }

            // Hides the previous channel's last frame until the new one is up.
            ZStack {
                Color.black
                ProgressView().controlSize(.large)
            }
            .ignoresSafeArea()
            .opacity(model.isOpeningStream ? 1 : 0)
            .transaction { $0.animation = nil }
            .allowsHitTesting(false)

            if let playing = model.nowPlaying {
                if isLive {
                    liveBanner(playing)
                        .opacity(showsOverlay ? 1 : 0)
                        .animation(.easeInOut(duration: 0.3), value: showsOverlay)
                } else {
                    vodTransport
                        .opacity(showsOverlay ? 1 : 0)
                        .animation(.easeInOut(duration: 0.3), value: showsOverlay)
                }
                topBar(playing)
                    .opacity(showsOverlay ? 1 : 0)
                    .animation(.easeInOut(duration: 0.3), value: showsOverlay)
            }

            if let error = model.playbackError {
                TVMessage(symbol: "exclamationmark.triangle", title: "Playback Failed", message: error) {
                    HStack(spacing: 14) {
                        ForEach(model.installedPlayers, id: \.flavor) { player in
                            TVPillButton(title: "Open in \(player.displayName)", systemImage: "arrow.up.forward.app", prominent: true) {
                                model.openCurrentExternally(in: player)
                            }
                        }
                        TVPillButton(title: "Close", action: model.stopPlayback)
                    }
                }
                .background(.black.opacity(0.7))
            }
        }
        .focusable()
        .focused($focused)
        .onAppear {
            focused = true
            pokeOverlay()
        }
        .onChange(of: model.nowPlaying) { _ in pokeOverlay() }
        .onContinuousHover { _ in pokeOverlay() }
        .onTapGesture(count: 2) { toggleFullScreen() }
        .onExitCommand {
            // Esc leaves full screen first, as in QuickTime and TV.
            if FullScreen.isActive(playerWindow) {
                FullScreen.toggle(playerWindow)
            } else {
                model.stopPlayback()
            }
        }
        .onMoveCommand { direction in
            pokeOverlay()
            guard isLive else {
                switch direction {
                case .left: model.seek(by: -10)
                case .right: model.seek(by: 10)
                default: break
                }
                return
            }
            switch direction {
            case .up, .left: model.zap(by: -1)
            case .down, .right: model.zap(by: 1)
            @unknown default: break
            }
        }
        .onKeyboardActivate { model.togglePause(); pokeOverlay() }
        .onDisappear { hideTask?.cancel() }
    }

    // MARK: Overlays

    private func topBar(_ playing: TVModel.NowPlaying) -> some View {
        VStack {
            HStack {
                TVFocusable(scale: 1.1, action: model.stopPlayback) { hovered in
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(hovered ? Color.black : Color.white)
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(hovered ? Color.white : Color.black.opacity(0.5)))
                }
                Spacer()
                TVFocusable(scale: 1.1, action: toggleFullScreen) { hovered in
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(hovered ? Color.black : Color.white)
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(hovered ? Color.white : Color.black.opacity(0.5)))
                }
            }
            .padding(24)
            Spacer()
        }
    }

    /// The tvOS live banner: logo, channel, what's on now with progress, and next.
    private func liveBanner(_ playing: TVModel.NowPlaying) -> some View {
        VStack {
            Spacer()
            HStack(alignment: .center, spacing: 22) {
                RemoteImage(url: playing.stream?.iconURL, contentMode: .fit) {
                    Image(systemName: "tv").font(.system(size: 30)).foregroundStyle(TVStyle.secondaryText)
                }
                .frame(width: 110, height: 70)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.1)))

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        Text("LIVE")
                            .font(.system(size: 11, weight: .heavy))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(RoundedRectangle(cornerRadius: 4).fill(Color.red))
                        Text(playing.item.displayName)
                            .font(.system(size: 22, weight: .bold))
                            .lineLimit(1)
                        if let subtitle = playing.subtitle {
                            Text(subtitle)
                                .foregroundStyle(TVStyle.secondaryText)
                                .lineLimit(1)
                        }
                        if let stream = playing.stream {
                            TVFavoriteStar(isFavorite: model.isFavorite(stream)) {
                                model.toggleFavorite(stream)
                            }
                        }
                    }

                    TVGuideSummary(guide: model.guide)
                }
                // Room for the fullest guide entry whatever the channel has,
                // so the channel buttons stay put under the pointer.
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 150)

                VStack(spacing: 10) {
                    TVFocusable(scale: 1.1, action: { model.zap(by: -1) }) { hovered in
                        roundIcon("chevron.up", hovered: hovered)
                    }
                    TVFocusable(scale: 1.1, action: { model.togglePause() }) { hovered in
                        roundIcon(model.activeEngine.isPlaying ? "pause.fill" : "play.fill", hovered: hovered)
                    }
                    TVFocusable(scale: 1.1, action: { model.zap(by: 1) }) { hovered in
                        roundIcon("chevron.down", hovered: hovered)
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 980)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .environment(\.colorScheme, .dark)
            .padding(.horizontal, 40)
            .padding(.bottom, 40)
        }
    }

    /// Movie and episode controls: skip, pause, and a scrubber.
    private var vodTransport: some View {
        VStack {
            Spacer()
            VStack(spacing: 14) {
                HStack(spacing: 18) {
                    TVFocusable(scale: 1.1, action: { model.seek(by: -10) }) { hovered in
                        roundIcon("gobackward.10", hovered: hovered)
                    }
                    TVFocusable(scale: 1.1, action: { model.togglePause() }) { hovered in
                        roundIcon(model.activeEngine.isPlaying ? "pause.fill" : "play.fill", hovered: hovered)
                    }
                    TVFocusable(scale: 1.1, action: { model.seek(by: 10) }) { hovered in
                        roundIcon("goforward.10", hovered: hovered)
                    }
                }
                TVScrubber(model: model, onInteraction: pokeOverlay)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
            .frame(maxWidth: 980)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .padding(.horizontal, 40)
            .environment(\.colorScheme, .dark)
            .padding(.bottom, 40)
        }
    }

    private func roundIcon(_ name: String, hovered: Bool) -> some View {
        Image(systemName: name)
            .font(.system(size: 14, weight: .bold))
            .foregroundStyle(hovered ? Color.black : Color.white)
            .frame(width: 36, height: 36)
            .background(Circle().fill(hovered ? Color.white : Color.white.opacity(0.12)))
    }

    // MARK: Behaviour

    /// Shows the overlays, then hides them after a few idle seconds.
    private func pokeOverlay() {
        showsOverlay = true
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            showsOverlay = false
        }
    }

    /// `keyWindow` is often nil here (the player view grabs focus, and apps
    /// launched with `swift run` are not always key), so fall back to the
    /// main or first visible window.
    private var playerWindow: NSWindow? {
        NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible && $0.canBecomeMain }
    }

    private func toggleFullScreen() {
        FullScreen.toggle(playerWindow)
    }
}

/// Now and next from the short EPG, with live progress through the current programme.
struct TVGuideSummary: View {
    let guide: [XtreamProgramme]

    var body: some View {
        if let now = guide.first {
            VStack(alignment: .leading, spacing: 6) {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    TVProgrammeProgress(programme: now, date: context.date)
                }
                if !now.description.isEmpty {
                    Text(now.description)
                        .font(.system(size: 14))
                        .foregroundStyle(TVStyle.secondaryText)
                        .lineLimit(2)
                }
                if guide.count > 1 {
                    Text("Next: \(guide[1].title) at \(Self.time(guide[1].start))")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(TVStyle.secondaryText)
                }
            }
        } else {
            Text("No guide information")
                .font(.system(size: 15))
                .foregroundStyle(TVStyle.secondaryText)
        }
    }

    static func time(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }
}

struct TVProgrammeProgress: View {
    let programme: XtreamProgramme
    let date: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(programme.title)
                    .font(.system(size: 17, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                Text(TVGuideSummary.time(programme.start) + " – " + TVGuideSummary.time(programme.end))
                    .font(.system(size: 14).monospacedDigit())
                    .foregroundStyle(TVStyle.secondaryText)
            }
            ProgressView(value: programme.progress(at: date))
                .progressViewStyle(.linear)
                .tint(.white)
        }
    }
}

/// Full screen that works however the app was launched.
///
/// The standard `toggleFullScreen` did nothing in some setups (an unbundled
/// binary from `swift run`, or a window SwiftUI created without full-screen
/// support), so if the window has not gone full screen shortly after asking,
/// the window's content is put into full-screen mode directly.
enum FullScreen {
    private static weak var fallbackView: NSView?

    static func isActive(_ window: NSWindow?) -> Bool {
        if fallbackView?.isInFullScreenMode == true { return true }
        return window?.styleMask.contains(.fullScreen) == true
    }

    static func toggle(_ window: NSWindow?) {
        if let view = fallbackView, view.isInFullScreenMode {
            view.exitFullScreenMode(options: nil)
            fallbackView = nil
            return
        }
        guard let window else { return }
        if window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
            return
        }
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.toggleFullScreen(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
            guard !window.styleMask.contains(.fullScreen),
                  let content = window.contentView,
                  let screen = window.screen ?? NSScreen.main
            else { return }
            if content.enterFullScreenMode(screen, withOptions: [.fullScreenModeAllScreens: false]) {
                fallbackView = content
            }
        }
    }
}

/// A seek bar for movies and episodes, fed by whichever engine is playing.
struct TVScrubber: View {
    @ObservedObject var model: TVModel
    let onInteraction: () -> Void

    /// While dragging, the thumb follows the pointer instead of playback.
    @ViewState private var dragPosition: Double?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            let progress = model.playbackProgress
            let duration = progress?.duration ?? 0
            let position = dragPosition ?? progress?.position ?? 0

            HStack(spacing: 14) {
                Text(Self.format(position))
                    .frame(minWidth: 56, alignment: .trailing)
                Slider(
                    value: Binding(
                        get: { min(position, max(duration, 1)) },
                        set: { dragPosition = $0; onInteraction() }
                    ),
                    in: 0...max(duration, 1),
                    onEditingChanged: { editing in
                        onInteraction()
                        if !editing, let target = dragPosition {
                            model.seek(to: target)
                            dragPosition = nil
                        }
                    }
                )
                .tint(.white)
                .disabled(progress == nil)
                Text("-" + Self.format(max(duration - position, 0)))
                    .frame(minWidth: 56, alignment: .leading)
            }
            .font(.system(size: 13, weight: .medium).monospacedDigit())
            .foregroundStyle(TVStyle.secondaryText)
        }
    }

    static func format(_ seconds: Double) -> String {
        let total = Int(seconds.isFinite ? max(seconds, 0) : 0)
        let hours = total / 3600, minutes = total / 60 % 60, secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%d:%02d", minutes, secs)
    }
}

/// `AVPlayerView` directly, because SwiftUI's `VideoPlayer` cannot hide its
/// controls for live streams or show the floating macOS transport.
struct PlayerLayerView: NSViewRepresentable {
    let player: AVPlayer
    let showsControls: Bool

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.videoGravity = .resizeAspect
        view.allowsPictureInPicturePlayback = true
        view.showsFullScreenToggleButton = false
        configure(view)
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
        configure(view)
    }

    private func configure(_ view: AVPlayerView) {
        view.controlsStyle = showsControls ? .floating : .none
    }
}

#endif
