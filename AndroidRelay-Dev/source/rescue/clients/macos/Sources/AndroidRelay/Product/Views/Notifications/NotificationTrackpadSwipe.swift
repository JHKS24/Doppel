import AppKit
import SwiftUI

struct NotificationTrackpadSwipe: NSViewRepresentable {
    let changed: (CGFloat) -> Void
    let ended: (Bool) -> Void

    final class Surface: NSView {
        var monitor: Any?
        var swipe: NotificationTrackpadSwipe?
        var delta = CGSize.zero
        var horizontal: Bool? = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func handle(_ event: NSEvent) -> NSEvent? {
            guard let window, event.window == window, event.hasPreciseScrollingDeltas,
                !event.phase.isEmpty, event.momentumPhase.isEmpty
            else { return event }
            if event.phase.contains(.began) {
                guard visibleRect.contains(convert(event.locationInWindow, from: nil)) else { return event }
                delta = .zero
                horizontal = nil
            }
            if event.phase.contains(.cancelled) || event.phase.contains(.ended) {
                guard horizontal == true else { return event }
                horizontal = false
                swipe?.ended(event.phase.contains(.cancelled))
                return nil
            }
            delta.width += event.scrollingDeltaX
            delta.height += event.scrollingDeltaY
            if horizontal == nil && max(abs(delta.width), abs(delta.height)) >= NotificationInteraction.swipeMinimum {
                horizontal = NotificationInteraction.horizontal(delta)
            }
            guard horizontal == true else { return event }
            swipe?.changed(delta.width)
            return nil
        }
    }

    func makeNSView(context: Context) -> Surface {
        let view = Surface()
        view.monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak view] event in
            guard let view else { return event }
            return view.handle(event)
        }
        return view
    }
    func updateNSView(_ view: Surface, context: Context) { view.swipe = self }
    static func dismantleNSView(_ view: Surface, coordinator: ()) {
        if let monitor = view.monitor { NSEvent.removeMonitor(monitor) }
        if view.horizontal == true { view.swipe?.ended(true) }
        view.swipe = nil
    }
}
