import Foundation
import M3UKit

#if os(macOS) && canImport(SwiftUI) && canImport(AVKit)
import SwiftUI
import AppKit
import Security
import ImageIO

// MARK: - Keychain

/// The panel password, kept out of `UserDefaults`.
enum Keychain {
    private static let service = "XtreamTV"

    private static func query(server: String, account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "\(account)@\(server)",
        ]
    }

    static func password(server: String, account: String) -> String? {
        var query = query(server: server, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func setPassword(_ password: String, server: String, account: String) {
        deletePassword(server: server, account: account)
        var query = query(server: server, account: account)
        query[kSecValueData as String] = Data(password.utf8)
        SecItemAdd(query as CFDictionary, nil)
    }

    static func deletePassword(server: String, account: String) {
        SecItemDelete(query(server: server, account: account) as CFDictionary)
    }
}

// MARK: - Images

/// A memory-cached image loader. `AsyncImage` refetches every time a shelf
/// scrolls a card back into view, which makes long shelves flicker.
final class ImageCache {
    static let shared = ImageCache()

    private let cache = NSCache<NSURL, NSImage>()
    private let session: URLSession

    private init() {
        cache.countLimit = 600
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = URLCache(memoryCapacity: 32 << 20, diskCapacity: 256 << 20)
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        configuration.httpMaximumConnectionsPerHost = 6
        session = URLSession(configuration: configuration)
    }

    /// Decodes at card size, off the main thread. Providers serve posters at
    /// full resolution, and decoding those lazily at draw time is what makes
    /// scrolling stutter.
    private static func thumbnail(from data: Data, maxPixelSize: Int = 640) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return NSImage(data: data)
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    func cached(_ url: URL) -> NSImage? { cache.object(forKey: url as NSURL) }

    func load(_ url: URL) async -> NSImage? {
        if let image = cached(url) { return image }
        // Some artwork hosts reject the default agent just as stream hosts do.
        var request = URLRequest(url: url)
        request.setValue(PlaylistLoader.defaultUserAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await session.data(for: request),
              let image = Self.thumbnail(from: data)
        else { return nil }
        cache.setObject(image, forKey: url as NSURL)
        return image
    }
}

struct RemoteImage<Placeholder: View>: View {
    let url: URL?
    var contentMode: ContentMode = .fill
    @ViewBuilder var placeholder: () -> Placeholder

    @State private var image: NSImage?

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
                    .transition(.opacity)
            } else {
                placeholder()
            }
        }
        .task(id: url) {
            guard let url else { image = nil; return }
            if let cached = ImageCache.shared.cached(url) {
                image = cached
                return
            }
            image = nil
            let loaded = await ImageCache.shared.load(url)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { image = loaded }
        }
    }
}

// MARK: - Look

/// The tvOS palette: near-black backgrounds, translucent platters, white focus.
enum TVStyle {
    static let background = Color(red: 0.04, green: 0.04, blue: 0.06)
    static let platter = Color.white.opacity(0.08)
    static let platterFocused = Color.white.opacity(0.9)
    static let secondaryText = Color.white.opacity(0.6)
    static let cornerRadius: CGFloat = 12
    static let horizontalInset: CGFloat = 60

    static let focusSpring = Animation.spring(response: 0.3, dampingFraction: 0.7)
}

/// The tvOS focus effect: lift, scale, and a soft shadow on whichever card is
/// focused (by keyboard) or hovered (by pointer).
struct TVFocusEffect: ViewModifier {
    let isFocused: Bool
    var scale: CGFloat = 1.08

    func body(content: Content) -> some View {
        content
            .scaleEffect(isFocused ? scale : 1)
            .shadow(color: .black.opacity(isFocused ? 0.6 : 0), radius: isFocused ? 24 : 0, y: isFocused ? 18 : 0)
            .zIndex(isFocused ? 1 : 0)
            .animation(TVStyle.focusSpring, value: isFocused)
    }
}

/// A focusable, hoverable, clickable wrapper used by every card and button,
/// so arrow keys + Return work like a Siri Remote and the pointer still works.
struct TVFocusable<Content: View>: View {
    var scale: CGFloat = 1.08
    let action: () -> Void
    @ViewBuilder var content: (_ isFocused: Bool) -> Content

    @FocusState private var hasKeyboardFocus: Bool
    @State private var isHovered = false

    var body: some View {
        let focused = hasKeyboardFocus || isHovered
        content(focused)
            .modifier(TVFocusEffect(isFocused: focused, scale: scale))
            .contentShape(Rectangle())
            .keyboardFocusOnly()
            .focused($hasKeyboardFocus)
            .onHover { isHovered = $0 }
            .onTapGesture(perform: action)
            .onKeyboardActivate(perform: action)
    }
}

/// tvOS pill button: translucent at rest, solid white with black text when focused.
struct TVPillButton: View {
    let title: String
    var systemImage: String?
    var prominent = false
    let action: () -> Void

    var body: some View {
        TVFocusable(scale: 1.06, action: action) { focused in
            HStack(spacing: 8) {
                if let systemImage { Image(systemName: systemImage) }
                Text(title)
            }
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(focused || prominent ? Color.black : Color.white)
            .padding(.horizontal, 26)
            .padding(.vertical, 12)
            .background(
                Capsule().fill(focused ? TVStyle.platterFocused : (prominent ? Color.white.opacity(0.75) : TVStyle.platter))
            )
        }
    }
}

extension View {
    /// Focusable for keyboard navigation only, like a standard macOS button.
    ///
    /// A plain `.focusable()` also takes focus on click, and a scroll view
    /// keeps its focused child visible — so after clicking a card, scrolling
    /// away kept snapping back to it.
    @ViewBuilder
    func keyboardFocusOnly() -> some View {
        if #available(macOS 14.0, *) {
            self.focusable(interactions: .activate)
        } else {
            self
        }
    }

    /// Return and Space activate a focused control, as Select does on the remote.
    ///
    /// `onKeyPress` needs macOS 14; on 13 the pointer still works, and the
    /// default-action keyboard shortcuts cover the primary buttons.
    @ViewBuilder
    func onKeyboardActivate(perform action: @escaping () -> Void) -> some View {
        if #available(macOS 14.0, *) {
            self
                .onKeyPress(.return) { action(); return .handled }
                .onKeyPress(.space) { action(); return .handled }
        } else {
            self
        }
    }
}

#endif
