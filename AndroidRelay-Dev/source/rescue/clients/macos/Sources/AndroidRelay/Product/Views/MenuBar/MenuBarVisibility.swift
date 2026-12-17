import AppKit
import Combine
import SwiftUI

struct MenuBarWindowVisibility: Equatable {
    var isPresented = false
    var maximumHeight = RelayMetrics.Size.menuPopoverFallbackHeight

    static func isPresented(attached: Bool, visible: Bool, occluded: Bool) -> Bool {
        attached && visible && !occluded
    }
}

struct MenuBarVisibilityProbe: NSViewRepresentable {
    let update: (MenuBarWindowVisibility) -> Void

    func makeNSView(context: Context) -> ProbeView { ProbeView(update: update) }
    func updateNSView(_ view: ProbeView, context: Context) { view.update = update }
    static func dismantleNSView(_ view: ProbeView, coordinator: Void) { view.stop() }

    final class ProbeView: NSView {
        var update: (MenuBarWindowVisibility) -> Void
        private var observations = Set<AnyCancellable>()
        private var pendingUpdate: Task<Void, Never>?
        private var last: MenuBarWindowVisibility?

        init(update: @escaping (MenuBarWindowVisibility) -> Void) {
            self.update = update
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observations.removeAll()
            if let window {
                for name in [
                    NSWindow.didChangeOcclusionStateNotification, NSWindow.didBecomeKeyNotification,
                    NSWindow.didResignKeyNotification, NSWindow.didChangeScreenNotification,
                ] {
                    NotificationCenter.default.publisher(for: name, object: window)
                        .sink { [weak self] _ in self?.publishVisibility() }
                        .store(in: &observations)
                }
            }
            publishVisibility()
        }

        func stop() {
            pendingUpdate?.cancel()
            pendingUpdate = nil
            observations.removeAll()
        }

        private func publishVisibility() {
            let next = MenuBarWindowVisibility(
                isPresented: MenuBarWindowVisibility.isPresented(
                    attached: window != nil,
                    visible: window?.isVisible == true, occluded: window?.occlusionState.contains(.visible) != true),
                maximumHeight: max(
                    RelayMetrics.Size.control,
                    (window?.screen?.visibleFrame.height ?? RelayMetrics.Size.menuPopoverFallbackHeight)
                        - RelayMetrics.Spacing.xxl))
            guard next != last else { return }
            last = next
            pendingUpdate?.cancel()
            pendingUpdate = Task { @MainActor [weak self] in
                guard !Task.isCancelled else { return }
                self?.update(next)
            }
        }
    }
}

struct MenuBarContentHeight: PreferenceKey {
    static let defaultValue: CGFloat = .zero
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
