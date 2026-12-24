import AppKit
import Combine

@MainActor final class WindowSight {
    static let shared = WindowSight()
    private(set) var isInSight = true
    private var held: [ObjectIdentifier: ObservableObjectPublisher] = [:]
    private var following = Set<AnyCancellable>()

    func publish(_ publisher: ObservableObjectPublisher) {
        if isInSight { publisher.send() } else { held[ObjectIdentifier(publisher)] = publisher }
    }

    func set(_ inSight: Bool) {
        guard inSight != isInSight else { return }
        isInSight = inSight
        guard inSight else { return }
        let waiting = held.values
        held = [:]
        for publisher in waiting { publisher.send() }
    }

    func follow() {
        guard following.isEmpty else { return }
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification] {
            center.publisher(for: name).sink { [weak self] _ in
                MainActor.assumeIsolated { self?.look() }
            }.store(in: &following)
        }
        for name in [NSWindow.willCloseNotification, NSWindow.didMiniaturizeNotification] {
            center.publisher(for: name).receive(on: DispatchQueue.main).sink { [weak self] _ in
                MainActor.assumeIsolated { self?.look() }
            }.store(in: &following)
        }
        look()
    }

    private func look() {
        set(
            NSApp.windows.contains { window in
                window.isVisible && (window.isKeyWindow || window.occlusionState.contains(.visible))
                    && !window.isStatusItem
            })
    }
}

extension NSWindow {
    var isStatusItem: Bool { level == .statusBar && !(self is NSPanel) }
}
