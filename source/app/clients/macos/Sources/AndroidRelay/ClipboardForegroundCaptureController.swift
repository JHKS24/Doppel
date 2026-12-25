import AndroidRelayCore
import Combine
import Foundation

enum ClipboardForegroundCaptureState: Equatable, Sendable {
    case idle, openingPhone, waitingForCopy, offered
    case unavailable(ClipboardForegroundCaptureReason)
}
enum ClipboardForegroundCaptureReason: Equatable, Sendable {
    case localConnectionRequired, backgroundAvailable, policyDisabled, changedDevice, timeout, failed, cancelled
}

@MainActor final class ClipboardForegroundCaptureController: ObservableObject {
    @Published private(set) var state: ClipboardForegroundCaptureState = .idle
    private let runner: any CommandRunning
    private let timeout: Duration
    private let pollInterval: Duration
    private var generation = UUID()
    enum Item: Equatable { case text(Int64), image(String) }
    private var offered: Item?
    private var received: Item?

    func didReceive(_ item: Item) {
        if state == .openingPhone || state == .waitingForCopy { received = item }
        if state == .offered, offered == item { state = .idle }
    }
    init(
        runner: any CommandRunning = LiveCommandRunner(), timeout: Duration = .seconds(10),
        pollInterval: Duration = .milliseconds(500)
    ) {
        self.runner = runner
        self.timeout = timeout
        self.pollInterval = pollInterval
    }
    func cancel() {
        generation = UUID()
        state = .unavailable(.cancelled)
    }
    func request(service: ProductService) async -> ClipboardForegroundCaptureState {
        guard state != .openingPhone && state != .waitingForCopy else { return state }
        let token = UUID()
        generation = token
        offered = nil
        guard service.activeTransport == .local, service.isConnected,
            let device = service.status?.deviceID, let context = service.connection.adbSnapshot
        else {
            state = .unavailable(.localConnectionRequired)
            return state
        }
        guard service.allows(.clipboard) else {
            state = .unavailable(.policyDisabled)
            return state
        }
        guard service.status?.clipboardBackground?.active != true else {
            state = .unavailable(.backgroundAvailable)
            return state
        }
        state = .openingPhone
        let epoch = service.identityEpoch
        func deviceIsCurrent() -> Bool {
            service.identityEpoch == epoch && service.status?.deviceID == device && service.activeTransport == .local
                && service.isConnected && service.connection.adbSnapshot?.device.serial == context.device.serial
        }
        let adb = ADBClient(executableURL: context.executableURL, runner: runner)
        do {
            let identity: ProductStatus = try await adb.product(
                ProductRequest(action: "status", target: device), serial: context.device.serial)
            guard token == generation else { return .unavailable(.cancelled) }
            try Task.checkCancellation()
            guard identity.deviceID == device, deviceIsCurrent() else {
                state = .unavailable(.changedDevice)
                return state
            }
            guard identity.clipboardBackground?.active != true else {
                state = .unavailable(.backgroundAvailable)
                return state
            }
            let before: ProductClipboard = try await service.request(
                "clipboardGet", feature: .clipboard, target: device, as: ProductClipboard.self)
            guard token == generation else { return .unavailable(.cancelled) }
            try Task.checkCancellation()
            let beforeImage: ProductClipboardImageOffer = try await service.request(
                "clipboardImageGet", feature: .clipboard, target: device, as: ProductClipboardImageOffer.self)
            guard token == generation else { return .unavailable(.cancelled) }
            try Task.checkCancellation()
            guard deviceIsCurrent() else {
                state = .unavailable(.changedDevice)
                return state
            }
            received = nil
            _ = try await adb.requestClipboardCapture(serial: context.device.serial)
            guard token == generation else { return .unavailable(.cancelled) }
            try Task.checkCancellation()
            guard deviceIsCurrent() else {
                state = .unavailable(.changedDevice)
                return state
            }
            state = .waitingForCopy
            let deadline = ContinuousClock.now + timeout
            while true {
                try Task.checkCancellation()
                guard token == generation else { return .unavailable(.cancelled) }
                guard deviceIsCurrent() else {
                    state = .unavailable(.changedDevice)
                    return state
                }
                if let received, received != .text(before.revision),
                    received != beforeImage.image.map({ Item.image($0.id) })
                {
                    state = .idle
                    return state
                }
                if ContinuousClock.now >= deadline { break }
                let text: ProductClipboard = try await service.request(
                    "clipboardGet", feature: .clipboard, target: device, as: ProductClipboard.self)
                guard token == generation else { return .unavailable(.cancelled) }
                try Task.checkCancellation()
                let image: ProductClipboardImageOffer = try await service.request(
                    "clipboardImageGet", feature: .clipboard, target: device, as: ProductClipboardImageOffer.self)
                guard token == generation else { return .unavailable(.cancelled) }
                try Task.checkCancellation()
                guard deviceIsCurrent() else {
                    state = .unavailable(.changedDevice)
                    return state
                }
                if !text.text.isEmpty && text.revision != before.revision {
                    offered = .text(text.revision)
                } else if let id = image.image?.id, id != beforeImage.image?.id {
                    offered = .image(id)
                }
                if let offered {
                    state = received == offered ? .idle : .offered
                    return state
                }
                try await Task.sleep(until: min(deadline, ContinuousClock.now + pollInterval), clock: .continuous)
            }
            guard token == generation else { return .unavailable(.cancelled) }
            state = .unavailable(.timeout)
        } catch { if token == generation { state = .unavailable(Task.isCancelled ? .cancelled : .failed) } }
        return token == generation ? state : .unavailable(.cancelled)
    }
}
