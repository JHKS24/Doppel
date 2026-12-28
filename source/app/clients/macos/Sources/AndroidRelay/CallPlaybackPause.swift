import AndroidRelayCore
import Foundation

@MainActor final class CallPlaybackPause {
    enum Event: Int64 {
        case paused = 9_750_001, resumed, noPlayback, changed, disconnected, disabled, unavailable
    }

    private let playback: MacPlaybackController
    private let delay: @Sendable (Duration) async throws -> Void
    private let record: (Event) -> Void
    private var active = Set<String>()
    private(set) var pause: Task<MacPlaybackController.Paused?, Never>?
    private(set) var resume: Task<Void, Never>?
    var enabled = false {
        didSet { if !enabled { forget(.disabled) } }
    }

    init(
        playback: MacPlaybackController,
        delay: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        record: @escaping (Event) -> Void = { ProductDiagnostics.shared.recordRing(code: $0.rawValue, .mac) }
    ) {
        self.playback = playback
        self.delay = delay
        self.record = record
    }

    deinit {
        pause?.cancel()
        resume?.cancel()
    }

    func observe(_ state: ProductCallState.State, phone: String) {
        switch state {
        case .ringing, .active:
            guard active.insert(phone).inserted, active.count == 1, enabled else { return }
            resume?.cancel()
            resume = nil
            let previous = pause
            pause = Task { [playback, record] in
                if let saved = await previous?.value { return saved }
                guard !Task.isCancelled else { return nil }
                do {
                    let saved = try await playback.pauseForCall()
                    if !Task.isCancelled { record(saved == nil ? .noPlayback : .paused) }
                    return saved
                } catch {
                    if !Task.isCancelled { record(.unavailable) }
                    return nil
                }
            }
        case .idle:
            guard active.remove(phone) != nil, active.isEmpty, let pause else { return }
            pause.cancel()
            resume = Task { [weak self, delay, playback] in
                do { try await delay(.seconds(1)) } catch { return }
                let saved = await pause.value
                guard !Task.isCancelled, let self else { return }
                self.pause = nil
                if let saved {
                    let resumed = await playback.resumeAfterCall(saved)
                    if !Task.isCancelled { record(resumed ? .resumed : .changed) }
                }
                if !Task.isCancelled { self.resume = nil }
            }
        case .unavailable:
            if active.remove(phone) != nil || resume != nil { forget(.disconnected) }
        }
    }

    func disconnect() {
        active.removeAll()
        forget(.disconnected)
    }

    private func forget(_ reason: Event) {
        if pause != nil || resume != nil { record(reason) }
        pause?.cancel()
        pause = nil
        resume?.cancel()
        resume = nil
    }
}
