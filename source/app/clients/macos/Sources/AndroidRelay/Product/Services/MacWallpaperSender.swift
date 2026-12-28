import AndroidRelayCore
import AppKit
import Combine

@MainActor final class MacWallpaperSender {
    private let read: @MainActor (MacWallpaperReader.Event) async -> MacWallpaperImage?
    private var subscriptions = Set<AnyCancellable>()
    private var offer: ProductMacWallpaper?
    private var presentation: Int64 = 0
    private var send: (@MainActor (MacWallpaperImage) async throws -> Void)?
    private var pending: MacWallpaperReader.Event?
    private(set) var delivery: Task<Void, Never>?

    init(read: (@MainActor (MacWallpaperReader.Event) async -> MacWallpaperImage?)? = nil) {
        let reader = MacWallpaperReader()
        self.read = read ?? { await reader.image(for: MacWallpaperSource.current(), event: $0) }
    }

    func observeDesktop(connected: @escaping @MainActor () -> Bool) {
        let workspace = NSWorkspace.shared.notificationCenter
        let application = NotificationCenter.default
        for (center, name) in [
            (workspace, NSWorkspace.activeSpaceDidChangeNotification),
            (application, NSApplication.didChangeScreenParametersNotification),
            (application, NSApplication.didBecomeActiveNotification),
            (application, NSColor.systemColorsDidChangeNotification),
        ] {
            center.publisher(for: name).sink { [weak self] _ in
                Task { @MainActor in if connected() { self?.schedule(.desktop) } }
            }.store(in: &subscriptions)
        }
    }

    func reset() {
        delivery?.cancel()
        delivery = nil
        pending = nil
        offer = nil
        presentation = 0
        send = nil
    }

    func update(
        _ status: ProductStatus, sessionID: String?, send: @escaping @MainActor (ProductRequest) async throws -> Void
    ) {
        guard status.connected, let offer = status.macWallpaper, let sessionID, offer.sessionID == sessionID else {
            reset()
            return
        }
        guard self.offer != offer else { return }
        let newSession = self.offer?.sessionID != sessionID
        if newSession { reset() }
        self.offer = offer
        var saved = offer.sha256
        self.send = { [deviceID = status.deviceID] image in
            guard image.sha256 != saved else { return }
            let parameters: [String: String]
            if let jpeg = image.jpeg {
                parameters = ["jpeg": jpeg.base64EncodedString(), "sha256": image.sha256]
            } else if offer.canClear == true {
                parameters = ["clear": "true"]
            } else {
                return
            }
            try await send(ProductRequest(action: "macWallpaper", parameters: parameters, target: deviceID))
            saved = image.sha256
        }
        if offer.request > presentation {
            presentation = offer.request
            schedule(.home)
        } else if newSession {
            schedule(.connected)
        }
    }

    func schedule(_ event: MacWallpaperReader.Event) {
        guard send != nil else { return }
        if pending == nil || event == .home { pending = event }
        guard delivery == nil else { return }
        delivery = Task {
            while let event = pending, !Task.isCancelled {
                pending = nil
                guard let image = await read(event), !Task.isCancelled, pending == nil else { continue }
                try? await send?(image)
            }
            if !Task.isCancelled { delivery = nil }
        }
    }
}
