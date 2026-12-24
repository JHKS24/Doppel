import AndroidRelayCore
import Foundation

@MainActor private final class CallDeadlineWaiter<T: Sendable> {
    var continuation: CheckedContinuation<T, Error>?
    var request: Task<Void, Never>?
    var timer: Task<Void, Never>?
    func finish(_ result: Result<T, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        request?.cancel()
        timer?.cancel()
        request = nil
        timer = nil
        continuation.resume(with: result)
    }
}

@MainActor func withCallDeadline<T: Sendable>(
    _ seconds: TimeInterval,
    operation: @escaping @MainActor () async throws -> T
) async throws -> T {
    guard seconds > 0 else { throw ProductError.remote("expired") }
    let waiter = CallDeadlineWaiter<T>()
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
            waiter.continuation = continuation
            waiter.request = Task {
                do { waiter.finish(.success(try await operation())) } catch { waiter.finish(.failure(error)) }
            }
            waiter.timer = Task {
                do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                waiter.finish(.failure(ProductError.remote("expired")))
            }
            if Task.isCancelled { waiter.finish(.failure(CancellationError())) }
        }
    } onCancel: {
        Task { @MainActor in waiter.finish(.failure(CancellationError())) }
    }
}

struct CallCommandReply: Decodable, Sendable {
    let state: ProductCallState?
    let receipt: V2CallActionResult?
    init(from decoder: Decoder) throws {
        if let value = try? V2CallActionResult(from: decoder) {
            receipt = value
            state = nil
        } else {
            state = try ProductCallState(from: decoder)
            receipt = nil
        }
    }
}

@MainActor final class CallOverlayPreferences: ObservableObject {
    @Published var listenOnMac: Bool {
        didSet { defaults?.set(listenOnMac, forKey: "calls.audio.listenOnMac") }
    }
    @Published var pauseMacPlayback: Bool {
        didSet { defaults?.set(pauseMacPlayback, forKey: "calls.audio.pauseMacPlayback") }
    }
    @Published var showForPhoneHandledCalls: Bool {
        didSet { defaults?.set(showForPhoneHandledCalls, forKey: "calls.overlay.phoneHandled") }
    }
    @Published private(set) var hiddenSession: String?
    private let defaults: UserDefaults?
    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        listenOnMac = defaults?.bool(forKey: "calls.audio.listenOnMac") ?? false
        pauseMacPlayback = defaults?.bool(forKey: "calls.audio.pauseMacPlayback") ?? false
        showForPhoneHandledCalls = defaults?.object(forKey: "calls.overlay.phoneHandled") as? Bool ?? true
    }
    func hide(session: String) { hiddenSession = session }
    func clearHiddenCall() { hiddenSession = nil }
    func shouldShow(session: String, explicitlyHandledOnMac: Bool) -> Bool {
        hiddenSession != session && (explicitlyHandledOnMac || showForPhoneHandledCalls)
    }
}
