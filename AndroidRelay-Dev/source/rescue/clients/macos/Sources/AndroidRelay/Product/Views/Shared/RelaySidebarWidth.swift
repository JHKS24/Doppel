import SwiftUI

enum RelaySidebarWidth {
    enum Window: String { case main, settings }

    static func range(_ window: Window) -> (min: CGFloat, ideal: CGFloat, max: CGFloat) {
        switch window {
        case .main:
            (
                RelayMetrics.Size.sidebarMinWidth, RelayMetrics.Size.shellSidebarIdeal,
                RelayMetrics.Size.shellSidebarMaximum
            )
        case .settings: (200, 220, RelayMetrics.Size.settingsSidebarMaxWidth)
        }
    }

    static func storageKey(_ window: Window) -> String { "ui.sidebarWidth." + window.rawValue }

    static func opening(_ window: Window, stored: Double?) -> CGFloat {
        let range = range(window)
        guard let stored, stored.isFinite else { return range.ideal }
        return min(max(CGFloat(stored), range.min), range.max)
    }

    static let settingsDetailMinimum: CGFloat =
        RelayMetrics.Size.settingsWindowMinWidth - RelayMetrics.Size.settingsSidebarMaxWidth
}

private struct RelaySidebarColumn: ViewModifier {
    let window: RelaySidebarWidth.Window
    @AppStorage private var stored: Double

    init(window: RelaySidebarWidth.Window) {
        self.window = window
        _stored = AppStorage(
            wrappedValue: Double(RelaySidebarWidth.range(window).ideal), RelaySidebarWidth.storageKey(window))
    }

    func body(content: Content) -> some View {
        let range = RelaySidebarWidth.range(window)
        content
            .navigationSplitViewColumnWidth(
                min: range.min, ideal: RelaySidebarWidth.opening(window, stored: stored), max: range.max
            )
            .background {
                GeometryReader { proxy in
                    Color.clear.onChange(of: proxy.size.width) { _, width in
                        if width >= range.min, width <= range.max, abs(width - stored) >= 1 { stored = Double(width) }
                    }
                }
            }
    }
}

extension View {
    func relaySidebarColumn(_ window: RelaySidebarWidth.Window) -> some View {
        modifier(RelaySidebarColumn(window: window))
    }
}
