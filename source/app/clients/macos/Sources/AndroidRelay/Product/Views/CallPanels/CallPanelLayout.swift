import AppKit
import SwiftUI

extension RelayMetrics.Size {
    static let callCategoryWidth: CGFloat = 360
    static let callKeypadMinWidth: CGFloat = 320
    static let incomingCallMinWidth: CGFloat = 360
    static let incomingCallIdealWidth: CGFloat = 430
    static let incomingCallMaxWidth: CGFloat = 560
    static let callHUDMinWidth: CGFloat = 300
    static let callHUDIdealWidth: CGFloat = 340
    static let callHUDMaxWidth: CGFloat = 440
    static let quickDialMinWidth: CGFloat = 440
    static let quickDialIdealWidth: CGFloat = 600
    static let quickDialMaxWidth: CGFloat = 720
    static let quickDialResultsMaxHeight: CGFloat = 360
    static let quickDialEmptyHeight: CGFloat = 92
    static let callStatusDot: CGFloat = 7
}

enum CallPanelTiming {
    static let focusDismiss: Duration = .seconds(5)
    static let previewDismiss: Duration = .seconds(15)
    static let elapsedInterval: TimeInterval = 1
}

enum CallPanelAnchor { case topRight, bottomRight, center }

enum CallPanelLayout {
    static func frame(
        content: CGSize, current: CGRect, visible: CGRect, anchor: CallPanelAnchor,
        inset: CGFloat = RelayMetrics.Spacing.xxl
    ) -> CGRect {
        let bounds = visible.insetBy(dx: inset, dy: inset)
        let size = CGSize(
            width: min(max(1, content.width.rounded(.up)), max(1, bounds.width)),
            height: min(max(1, content.height.rounded(.up)), max(1, bounds.height)))
        let origin: CGPoint
        switch anchor {
        case .topRight: origin = CGPoint(x: current.maxX - size.width, y: current.maxY - size.height)
        case .bottomRight: origin = CGPoint(x: current.maxX - size.width, y: current.minY)
        case .center: origin = CGPoint(x: current.midX - size.width / 2, y: current.midY - size.height / 2)
        }
        return CGRect(
            x: min(max(origin.x, bounds.minX), bounds.maxX - size.width),
            y: min(max(origin.y, bounds.minY), bounds.maxY - size.height), width: size.width, height: size.height)
    }

    @MainActor static func host<Content: View>(
        _ content: Content, in window: NSPanel,
        minWidth: CGFloat, idealWidth: CGFloat, maxWidth: CGFloat, anchor: CallPanelAnchor
    ) {
        let root =
            content
            .frame(minWidth: minWidth, idealWidth: idealWidth, maxWidth: maxWidth)
            .fixedSize(horizontal: true, vertical: true)
            .background {
                GeometryReader { proxy in Color.clear.preference(key: CallPanelContentSize.self, value: proxy.size) }
            }
            .onPreferenceChange(CallPanelContentSize.self) { [weak window] size in
                Task { @MainActor [weak window] in
                    guard let window, size.width > 0, size.height > 0,
                        let screen = window.screen ?? NSScreen.main
                    else { return }
                    let next = frame(content: size, current: window.frame, visible: screen.visibleFrame, anchor: anchor)
                    if next != window.frame { window.setFrame(next, display: window.isVisible) }
                }
            }
        window.contentView = NSHostingView(rootView: root)
    }

    static func centered(_ size: CGSize, in visible: CGRect) -> CGPoint {
        CGPoint(
            x: (visible.midX - size.width / 2).rounded(),
            y: (visible.maxY - size.height - (visible.height - size.height) / 4).rounded())
    }

    @MainActor static func place(_ window: NSPanel, at anchor: CallPanelAnchor, on screen: NSScreen? = nil) {
        guard let visible = (screen ?? window.screen ?? NSScreen.main)?.visibleFrame else { return }
        let inset = RelayMetrics.Spacing.xxl
        switch anchor {
        case .topRight:
            window.setFrameOrigin(
                CGPoint(
                    x: visible.maxX - window.frame.width - inset,
                    y: visible.maxY - window.frame.height - inset))
        case .bottomRight:
            window.setFrameOrigin(CGPoint(x: visible.maxX - window.frame.width - inset, y: visible.minY + inset))
        case .center: window.setFrameOrigin(centered(window.frame.size, in: visible))
        }
    }
}

struct CallPanelContentSize: PreferenceKey {
    static let defaultValue = CGSize.zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) { value = nextValue() }
}
