import Foundation

#if os(macOS) && canImport(SwiftUI) && canImport(AVKit)
import SwiftUI
import AppKit

/// A vertical page with a handle on its right edge that can be dragged to move
/// through long lists quickly. Clicking elsewhere on the track jumps there.
///
/// The system scroller is no substitute: by default macOS hides it until the
/// page is already scrolling, and it is too thin to grab comfortably.
struct TVDraggableScrollView<Content: View>: View {
    @ViewBuilder let content: Content

    /// Held as plain state, not observed: the position changes on every
    /// scrolled pixel, and only the handle should redraw for that.
    @ViewState private var position = TVScrollPosition()

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            content
                .background(alignment: .top) {
                    TVScrollViewFinder(position: position).frame(width: 1, height: 1)
                }
        }
        .overlay(alignment: .trailing) {
            TVScrollDragger(position: position)
        }
    }
}

/// Follows and moves the `NSScrollView` behind a SwiftUI `ScrollView`.
final class TVScrollPosition: ObservableObject {
    /// How far down the page is, from 0 to 1.
    @Published private(set) var fraction: CGFloat = 0
    /// The visible part of the page, from 0 to 1; 1 when everything fits.
    @Published private(set) var visibleShare: CGFloat = 1

    private weak var scrollView: NSScrollView?
    private var observers: [NSObjectProtocol] = []
    private var refreshScheduled = false

    deinit { detach() }

    func attach(to scrollView: NSScrollView?) {
        guard let scrollView, scrollView !== self.scrollView else { return }
        detach()
        self.scrollView = scrollView

        let clipView = scrollView.contentView
        clipView.postsBoundsChangedNotifications = true
        clipView.postsFrameChangedNotifications = true
        observe(NSView.boundsDidChangeNotification, of: clipView)
        observe(NSView.frameDidChangeNotification, of: clipView)
        if let document = scrollView.documentView {
            document.postsFrameChangedNotifications = true
            observe(NSView.frameDidChangeNotification, of: document)
        }
        scheduleRefresh()
    }

    func scroll(to fraction: CGFloat) {
        guard let scrollView, let range = scrollRange else { return }
        let clipView = scrollView.contentView
        let clamped = min(max(fraction, 0), 1)
        let y = range.lowerBound + clamped * (range.upperBound - range.lowerBound)
        clipView.scroll(to: NSPoint(x: clipView.bounds.origin.x, y: y))
        scrollView.reflectScrolledClipView(clipView)
    }

    /// The clip view's vertical origin at the top and bottom of the page.
    private var scrollRange: ClosedRange<CGFloat>? {
        guard let scrollView, let document = scrollView.documentView else { return nil }
        let clipView = scrollView.contentView
        let top = document.frame.minY - clipView.contentInsets.top
        let bottom = document.frame.maxY + clipView.contentInsets.bottom - clipView.bounds.height
        return bottom > top + 1 ? top...bottom : nil
    }

    private func observe(_ name: Notification.Name, of view: NSView) {
        observers.append(NotificationCenter.default.addObserver(
            forName: name, object: view, queue: .main
        ) { [weak self] _ in self?.scheduleRefresh() })
    }

    private func detach() {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
    }

    /// Views move during SwiftUI's own layout, when publishing is not allowed.
    private func scheduleRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshScheduled = false
            self.refresh()
        }
    }

    private func refresh() {
        var newFraction: CGFloat = 0
        var newShare: CGFloat = 1
        if let scrollView, let range = scrollRange {
            let height = scrollView.contentView.bounds.height
            let distance = range.upperBound - range.lowerBound
            newFraction = min(max((scrollView.contentView.bounds.minY - range.lowerBound) / distance, 0), 1)
            newShare = height / (height + distance)
        }
        if newFraction != fraction { fraction = newFraction }
        if newShare != visibleShare { visibleShare = newShare }
    }
}

/// An invisible view inside the page, from which AppKit can name the scroll
/// view around it.
private struct TVScrollViewFinder: NSViewRepresentable {
    let position: TVScrollPosition

    func makeNSView(context: Context) -> FinderView {
        let view = FinderView()
        view.position = position
        return view
    }

    func updateNSView(_ view: FinderView, context: Context) {
        view.position = position
        position.attach(to: view.enclosingScrollView)
    }

    final class FinderView: NSView {
        var position: TVScrollPosition?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            position?.attach(to: enclosingScrollView)
        }
    }
}

private struct TVScrollDragger: View {
    @ObservedObject var position: TVScrollPosition

    @ViewState private var isHovered = false
    /// Where on the handle it was grabbed; `nil` when not dragging.
    @ViewState private var grabOffset: CGFloat?
    /// While dragging, the handle follows the pointer rather than the page,
    /// whose length lazy lists keep re-estimating.
    @ViewState private var dragFraction: CGFloat = 0

    var body: some View {
        GeometryReader { geometry in
            let track = geometry.size.height
            let handle = min(max(track * position.visibleShare, 56), track)
            let travel = max(track - handle, 1)
            let isDragging = grabOffset != nil
            let isActive = isHovered || isDragging
            let top = (isDragging ? dragFraction : position.fraction) * travel

            Capsule()
                .fill(Color.white.opacity(isDragging ? 0.85 : (isHovered ? 0.6 : 0.3)))
                .frame(width: isActive ? 12 : 7, height: handle)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .offset(y: top)
                .frame(maxHeight: .infinity, alignment: .top)
                .contentShape(Rectangle())
                .onHover { isHovered = $0 }
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            let offset: CGFloat
                            if let grabOffset {
                                offset = grabOffset
                            } else {
                                let onHandle = drag.startLocation.y - top
                                offset = (0...handle).contains(onHandle) ? onHandle : handle / 2
                                grabOffset = offset
                            }
                            dragFraction = min(max((drag.location.y - offset) / travel, 0), 1)
                            position.scroll(to: dragFraction)
                        }
                        .onEnded { _ in grabOffset = nil }
                )
                .animation(.easeOut(duration: 0.12), value: isActive)
        }
        .frame(width: 22)
        // Clear of the title bar above and the window's resize edge beside it.
        .padding(.top, 40)
        .padding(.bottom, 16)
        .padding(.trailing, 6)
        .opacity(position.visibleShare < 1 ? 1 : 0)
        .allowsHitTesting(position.visibleShare < 1)
    }
}

#endif
