import Foundation

#if os(macOS) && canImport(SwiftUI) && canImport(AVKit)
import AppKit

/// Sends vertical scrolling to the page even when the pointer is over a
/// horizontal shelf.
///
/// Every shelf is its own horizontal scroll view, and together they cover
/// nearly the whole page. AppKit delivers a scroll gesture to the innermost
/// scroll view under the pointer, and a horizontal-only one swallows the
/// vertical part, so the page barely moved. This monitor decides once per
/// gesture: mostly vertical goes to the nearest vertically scrollable
/// ancestor, mostly horizontal stays with the shelf.
enum ScrollRouter {
    private static var monitor: Any?
    /// The scroll view the current trackpad gesture (and its momentum) belongs to.
    private static weak var lockedTarget: NSScrollView?
    private static var gestureIsVertical: Bool?

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            route(event) ? nil : event
        }
    }

    /// Returns `true` when the event was delivered elsewhere.
    private static func route(_ event: NSEvent) -> Bool {
        let isGestureStart = event.phase.contains(.began) || event.phase.contains(.mayBegin)
        let isTrackpadGesture = !event.phase.isEmpty || !event.momentumPhase.isEmpty

        if isGestureStart || !isTrackpadGesture {
            // New gesture, or a mouse wheel (no phases): decide afresh.
            lockedTarget = nil
            gestureIsVertical = abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX)
            if gestureIsVertical == true { lockedTarget = verticalTarget(for: event) }
        }

        defer {
            // The lock lasts through the flick's momentum; the next gesture's
            // `.began` re-decides in any case.
            if event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled) {
                lockedTarget = nil
                gestureIsVertical = nil
            }
        }

        guard gestureIsVertical == true, let target = lockedTarget else { return false }
        target.scrollWheel(with: event)
        return true
    }

    /// The page's scroll view, when the pointer is over a horizontal-only one
    /// inside it. `nil` when the innermost scroll view can scroll vertically
    /// itself, so ordinary vertical lists keep working untouched.
    private static func verticalTarget(for event: NSEvent) -> NSScrollView? {
        guard let content = event.window?.contentView,
              let hit = content.hitTest(content.convert(event.locationInWindow, from: nil))
        else { return nil }

        var sawHorizontalOnly = false
        var view: NSView? = hit
        while let current = view {
            if let scrollView = current as? NSScrollView {
                if canScrollVertically(scrollView) {
                    return sawHorizontalOnly ? scrollView : nil
                }
                sawHorizontalOnly = true
            }
            view = current.superview
        }
        return nil
    }

    private static func canScrollVertically(_ scrollView: NSScrollView) -> Bool {
        guard let document = scrollView.documentView else { return false }
        return document.frame.height > scrollView.contentView.bounds.height + 1
    }
}

#endif
