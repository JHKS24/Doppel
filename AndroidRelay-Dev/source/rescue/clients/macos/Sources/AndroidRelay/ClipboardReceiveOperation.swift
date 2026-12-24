import AndroidRelayCore
import Foundation

enum ClipboardReceiveCompletion: Equatable, Sendable {
    case copied, directionOff, sharingOff, disconnected, nothingToReceive, changedOnMac, timeout, cancelled, failed,
        busy

    init(_ result: IncomingClipboardPolicy.Result) {
        switch result.effect {
        case .written, .matched, .duplicate: self = .copied
        case .ignored, .baseline, .obsolete: self = .nothingToReceive
        case .rejectedWrite: self = .failed
        }
    }
    init(error: Error) {
        switch error {
        case is CancellationError: self = .cancelled
        case SharingError.disabled, ProductError.remote("disabled"), ProductError.remote("permission"):
            self = .sharingOff
        case SharingError.disconnected, ProductError.notConnected, ProductError.changedDevice,
            MobileDataError.notConnected:
            self = .disconnected
        case SharingError.clipboardChanged, MobileDataError.clipboardChanged: self = .changedOnMac
        case SharingError.unavailable, MobileDataError.noClipboard: self = .nothingToReceive
        case MobileDataError.clipboardDirectionDisabled: self = .directionOff
        case MobileDataError.timeout: self = .timeout
        default: self = .failed
        }
    }
}

@MainActor final class ClipboardReceiveOperation {
    private var current: (id: UUID, task: Task<ClipboardReceiveCompletion, Never>)?
    private let changed: (Bool) -> Void
    var isRunning: Bool { current != nil }
    init(changed: @escaping (Bool) -> Void = { _ in }) { self.changed = changed }

    @discardableResult func start(_ body: @escaping @MainActor () async throws -> ClipboardReceiveCompletion) -> Task<
        ClipboardReceiveCompletion, Never
    >? {
        guard current == nil else { return nil }
        let id = UUID()
        let task = Task { @MainActor in
            defer {
                if current?.id == id {
                    current = nil
                    changed(false)
                }
            }
            do { return try await body() } catch { return ClipboardReceiveCompletion(error: error) }
        }
        current = (id, task)
        changed(true)
        return task
    }
    func run(
        receiveImage: (@MainActor () async throws -> Bool)? = nil,
        _ body: @escaping @MainActor () async throws -> ClipboardReceiveCompletion
    ) async -> ClipboardReceiveCompletion {
        guard
            let task = start({
                let result: ClipboardReceiveCompletion
                do { result = try await body() } catch { result = ClipboardReceiveCompletion(error: error) }
                try Task.checkCancellation()
                guard result == .nothingToReceive, let receiveImage else { return result }
                let received = try await receiveImage()
                try Task.checkCancellation()
                return received ? .copied : .nothingToReceive
            })
        else { return .busy }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }
    func cancel() {
        guard let current else { return }
        self.current = nil
        current.task.cancel()
        changed(false)
    }
}
