import Foundation
import M3UKit
import M3UPlayback

#if os(macOS) && canImport(SwiftUI) && canImport(AVKit)
import SwiftUI
import AppKit
import QuartzCore
import Libmpv

/// Plays streams in-process with libmpv (from MPVKit), for the containers and
/// codecs AVFoundation cannot handle: MKV, AVI, raw MPEG-TS, and so on.
///
/// mpv draws through Vulkan-on-Metal (MoltenVK) straight into `layer`, which
/// `MPVVideoView` puts on screen.
public final class MPVPlaybackEngine: PlaybackEngine {
    /// Called on the main thread when mpv cannot open or keep playing a stream.
    public var onPlaybackFailed: ((String) -> Void)?

    /// Called on the main thread when a newly opened stream shows its first
    /// frame (or starts sounding, for audio-only ones).
    public var onPlaybackStarted: (() -> Void)?

    let layer = MPVMetalLayer()
    private var mpv: OpaquePointer?
    private var paused = false
    private var hasItem = false

    /// mpv's id for the stream `play` opened last, to tell its events from
    /// late ones of the channel before it.
    private var currentEntryID: Int64?
    private var isOpening = false

    // Picture-size syncing; see `resizePicture(to:)`.
    private var pictureSize: CGSize?
    private var needsSizeSync = false
    private var sizeSyncScheduled = false
    private var aspectNudged = false
    private var usesLargerNudge = false

    public init?() {
        guard let mpv = mpv_create() else { return nil }
        self.mpv = mpv

        layer.framebufferOnly = true
        layer.backgroundColor = NSColor.black.cgColor
        layer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        // While the window is being resized, letterbox the last frame rather
        // than stretching it.
        layer.contentsGravity = .resizeAspect

        var layerPointer = layer
        mpv_set_option(mpv, "wid", MPV_FORMAT_INT64, &layerPointer)
        setOption("vo", "gpu-next")
        setOption("gpu-api", "vulkan")
        setOption("gpu-context", "moltenvk")
        setOption("hwdec", "videotoolbox")
        setOption("ytdl", "no")
        setOption("terminal", "no")
        setOption("idle", "yes")
        setOption("keep-open", "no")
        setOption("cache", "yes")
        setOption("demuxer-max-bytes", "64MiB")
        setOption("network-timeout", "20")
        setOption("subs-fallback", "yes")

        guard mpv_initialize(mpv) >= 0 else {
            mpv_terminate_destroy(mpv)
            self.mpv = nil
            return nil
        }

        mpv_set_wakeup_callback(mpv, { context in
            guard let context else { return }
            let engine = Unmanaged<MPVPlaybackEngine>.fromOpaque(context).takeUnretainedValue()
            DispatchQueue.main.async { engine.drainEvents() }
        }, Unmanaged.passUnretained(self).toOpaque())
    }

    deinit {
        guard let mpv else { return }
        mpv_set_wakeup_callback(mpv, nil, nil)
        mpv_terminate_destroy(mpv)
    }

    public var isPlaying: Bool { hasItem && !paused }

    public func play(_ item: PlaylistItem) throws {
        setProperty("user-agent", item.userAgent ?? PlaylistLoader.defaultUserAgent)
        let headers = item.httpHeaders
            .filter { $0.key.caseInsensitiveCompare("User-Agent") != .orderedSame }
            .map { "\($0.key): \($0.value)" }
            .sorted()
            .joined(separator: ",")
        setProperty("http-header-fields", headers)
        setProperty("force-media-title", item.displayName)

        paused = false
        setProperty("pause", "no")
        setProperty("video-aspect-override", "no")
        aspectNudged = false
        // The window may have changed size with no video to notice it.
        needsSizeSync = true
        command(["loadfile", item.url.absoluteString, "replace"])
        currentEntryID = intProperty("playlist/0/id")
        hasItem = true
        isOpening = true
    }

    public func pause() {
        paused = true
        setProperty("pause", "yes")
    }

    public func resume() {
        paused = false
        setProperty("pause", "no")
    }

    public func stop() {
        command(["stop"])
        hasItem = false
        isOpening = false
        paused = false
    }

    /// Playback position in seconds, when known.
    public var position: Double? { doubleProperty("time-pos") }

    /// Length in seconds; `nil` for live streams and before the file opens.
    public var duration: Double? { doubleProperty("duration") }

    public func seek(to seconds: Double) {
        command(["seek", String(seconds), "absolute"])
    }

    /// Relative seek in seconds, for movies and episodes.
    public func seek(by seconds: Double) {
        command(["seek", String(seconds), "relative"])
    }

    // MARK: Picture size

    /// Tells mpv that the view is now `size` pixels large.
    ///
    /// MPVKit's Metal output only looks at the layer's size when mpv
    /// reconfigures its video output, which it does when the video's format
    /// changes, not when the window does. There is no command for it, so this
    /// changes the aspect ratio by an invisible 0.002% and then puts it back:
    /// mpv sees a new format and picks up the size, without reopening the
    /// stream.
    func resizePicture(to size: CGSize) {
        guard size.width > 1, size.height > 1, size != pictureSize else { return }
        pictureSize = size
        layer.drawableSize = size
        needsSizeSync = true
        scheduleSizeSync()
    }

    /// Limits syncs to ten a second during a live resize. The last one always
    /// runs after the final size is known.
    private func scheduleSizeSync() {
        guard !sizeSyncScheduled else { return }
        sizeSyncScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self else { return }
            self.sizeSyncScheduled = false
            self.syncSize()
        }
    }

    private func syncSize() {
        // Before the first frame there is nothing to nudge; the first
        // MPV_EVENT_PLAYBACK_RESTART comes back here.
        guard needsSizeSync, !aspectNudged, hasItem, !isOpening,
              let width = doubleProperty("video-params/w"),
              let height = doubleProperty("video-params/h"), height > 0
        else { return }
        needsSizeSync = false
        aspectNudged = true
        // MoltenVK may have put back the size it had when it last looked.
        if let pictureSize { layer.drawableSize = pictureSize }
        // Alternate between two values, so that a nudge always differs from
        // the one before it.
        usesLargerNudge.toggle()
        let pixelAspect = doubleProperty("video-params/par") ?? 1
        let aspect = width / height * pixelAspect * (usesLargerNudge ? 1.00004 : 1.00002)
        setPropertyAsync("video-aspect-override", String(aspect))
    }

    /// The nudge has reached the video output: go back to the stream's own
    /// aspect ratio, which may change mid-stream on live TV.
    private func finishSizeSync() {
        guard aspectNudged else { return }
        aspectNudged = false
        if let pictureSize { layer.drawableSize = pictureSize }
        setPropertyAsync("video-aspect-override", "no")
        if needsSizeSync { scheduleSizeSync() }
    }

    // MARK: Events

    private func finishOpening() {
        guard isOpening else { return }
        isOpening = false
        onPlaybackStarted?()
    }

    private func isCurrent(_ entryID: Int64) -> Bool {
        currentEntryID == nil || currentEntryID == entryID
    }

    /// The entry whose events mpv is currently reporting.
    private var reportedEntryIsCurrent = false

    private func drainEvents() {
        guard let mpv else { return }
        while let event = mpv_wait_event(mpv, 0) {
            switch event.pointee.event_id {
            case MPV_EVENT_NONE, MPV_EVENT_SHUTDOWN:
                return
            case MPV_EVENT_START_FILE:
                guard let data = event.pointee.data else { continue }
                let startFile = data.assumingMemoryBound(to: mpv_event_start_file.self).pointee
                reportedEntryIsCurrent = isCurrent(startFile.playlist_entry_id)
            case MPV_EVENT_PLAYBACK_RESTART:
                guard reportedEntryIsCurrent else { continue }
                finishOpening()
                if needsSizeSync { scheduleSizeSync() }
            case MPV_EVENT_VIDEO_RECONFIG:
                guard reportedEntryIsCurrent else { continue }
                finishSizeSync()
            case MPV_EVENT_END_FILE:
                guard let data = event.pointee.data else { continue }
                let endFile = data.assumingMemoryBound(to: mpv_event_end_file.self).pointee
                guard isCurrent(endFile.playlist_entry_id) else { continue }
                if endFile.reason == MPV_END_FILE_REASON_EOF { finishOpening() }
                if endFile.reason == MPV_END_FILE_REASON_ERROR {
                    hasItem = false
                    isOpening = false
                    let message = String(cString: mpv_error_string(endFile.error))
                    onPlaybackFailed?("This stream could not be played (\(message)).")
                }
            default:
                continue
            }
        }
    }

    // MARK: Helpers

    private func setOption(_ name: String, _ value: String) {
        guard let mpv else { return }
        mpv_set_option_string(mpv, name, value)
    }

    private func doubleProperty(_ name: String) -> Double? {
        guard let mpv else { return nil }
        var value = 0.0
        return mpv_get_property(mpv, name, MPV_FORMAT_DOUBLE, &value) >= 0 ? value : nil
    }

    private func intProperty(_ name: String) -> Int64? {
        guard let mpv else { return nil }
        var value: Int64 = 0
        return mpv_get_property(mpv, name, MPV_FORMAT_INT64, &value) >= 0 ? value : nil
    }

    /// Does not wait for mpv, which may itself be busy drawing.
    private func setPropertyAsync(_ name: String, _ value: String) {
        guard let mpv else { return }
        value.withCString { string in
            var pointer: UnsafePointer<CChar>? = string
            _ = mpv_set_property_async(mpv, 0, name, MPV_FORMAT_STRING, &pointer)
        }
    }

    private func setProperty(_ name: String, _ value: String) {
        guard let mpv else { return }
        mpv_set_property_string(mpv, name, value)
    }

    private func command(_ arguments: [String]) {
        guard let mpv else { return }
        var cStrings: [UnsafePointer<CChar>?] = arguments.map { UnsafePointer(strdup($0)) }
        cStrings.append(nil)
        defer { cStrings.forEach { free(UnsafeMutablePointer(mutating: $0)) } }
        cStrings.withUnsafeMutableBufferPointer { buffer in
            _ = mpv_command(mpv, buffer.baseAddress)
        }
    }
}

/// MoltenVK briefly sets the drawable size to 1×1 to force a presentation,
/// which flickers and can leave the picture tiny; ignore those sizes.
/// (Workaround from mpv and MPVKit's demo.)
final class MPVMetalLayer: CAMetalLayer {
    override var drawableSize: CGSize {
        get { super.drawableSize }
        set {
            if Int(newValue.width) > 1, Int(newValue.height) > 1 {
                super.drawableSize = newValue
            }
        }
    }
}

/// Puts an `MPVPlaybackEngine`'s picture on screen.
struct MPVVideoView: NSViewRepresentable {
    let engine: MPVPlaybackEngine

    func makeNSView(context: Context) -> MPVHostView {
        MPVHostView(engine: engine)
    }

    func updateNSView(_ view: MPVHostView, context: Context) {}
}

final class MPVHostView: NSView {
    private let engine: MPVPlaybackEngine

    init(engine: MPVPlaybackEngine) {
        self.engine = engine
        super.init(frame: .zero)
        wantsLayer = true
        layer = engine.layer
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        updatePictureSize()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updatePictureSize()
    }

    /// Moving between a Retina and a non-Retina display changes the pixel
    /// size without changing the view's.
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updatePictureSize()
    }

    private func updatePictureSize() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        engine.layer.contentsScale = scale
        engine.resizePicture(to: CGSize(
            width: (bounds.width * scale).rounded(),
            height: (bounds.height * scale).rounded()
        ))
    }
}

#endif
