import AppKit
import Combine
import CoreGraphics

@MainActor enum MacScreenCapturePermission {
    static var permitted: Bool { CGPreflightScreenCaptureAccess() }
    static func requestFromLocalUserAction() -> Bool { CGRequestScreenCaptureAccess() }
}

@MainActor final class MacScreenCapturePermissionState: ObservableObject {
    @Published private(set) var permitted: Bool
    @Published private(set) var accessibilityPermitted: Bool
    private let preflight: () -> Bool
    private let accessibilityPreflight: () -> Bool
    private let request: () -> Bool
    private var activation: AnyCancellable?

    init(
        preflight: @escaping () -> Bool = { MacScreenCapturePermission.permitted },
        request: @escaping () -> Bool = { MacScreenCapturePermission.requestFromLocalUserAction() },
        accessibilityPreflight: @escaping () -> Bool = {
            MacPermissionRequestOSAdapter.currentGrant(.macAccessibility) == true
        },
        notifications: NotificationCenter = .default
    ) {
        self.preflight = preflight
        self.request = request
        self.accessibilityPreflight = accessibilityPreflight
        permitted = preflight()
        accessibilityPermitted = accessibilityPreflight()
        activation = notifications.publisher(for: NSApplication.didBecomeActiveNotification).sink { [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
    }

    func refresh() {
        permitted = preflight()
        accessibilityPermitted = accessibilityPreflight()
    }
    func requestFromLocalUserAction() {
        _ = request()
        refresh()
    }
}
