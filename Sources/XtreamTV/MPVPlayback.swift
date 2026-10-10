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

    let layer = MPVMetalLayer()
    private var mpv: OpaquePointer?
    private var paused = false
    private var hasItem = false

    public init?() {
        guard let mpv = mpv_create() else { return nil }
        self.mpv = mpv

        layer.framebufferOnly = true
        layer.backgroundColor = NSColor.black.cgColor
        layer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2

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
        command(["loadfile", item.url.absoluteString, "replace"])
        hasItem = true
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

    // MARK: Events

    private func drainEvents() {
        guard let mpv else { return }
        while let event = mpv_wait_event(mpv, 0) {
            switch event.pointee.event_id {
            case MPV_EVENT_NONE, MPV_EVENT_SHUTDOWN:
                return
            case MPV_EVENT_END_FILE:
                guard let data = event.pointee.data else { continue }
                let endFile = data.assumingMemoryBound(to: mpv_event_end_file.self).pointee
                if endFile.reason == MPV_END_FILE_REASON_ERROR {
                    hasItem = false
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
        MPVHostView(metalLayer: engine.layer)
    }

    func updateNSView(_ view: MPVHostView, context: Context) {}
}

final class MPVHostView: NSView {
    private let metalLayer: CAMetalLayer

    init(metalLayer: CAMetalLayer) {
        self.metalLayer = metalLayer
        super.init(frame: .zero)
        wantsLayer = true
        layer = metalLayer
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        metalLayer.frame = bounds
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
    }
}

#endif
