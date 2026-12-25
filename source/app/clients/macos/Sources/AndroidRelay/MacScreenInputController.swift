import AndroidRelayCore
import Foundation

enum MacScreenInputError: Error { case busy }

@MainActor final class MacScreenInputController {
    private let display: UInt32
    private var baseline: ReverseScreenInputBounds
    private let owner: ReverseScreenInputOwner
    private let platform: any ReverseScreenInputPlatform
    private let authorized: () -> Bool, clock: () -> TimeInterval
    private var generation: UInt32 = 0, sequence: UInt64 = 0
    private var heldButtons: Set<UInt8> = [], heldKeys: [UInt16: UInt8] = [:]
    private var point: (Double, Double), deadline: TimeInterval = 0, closed = false
    private var active = false, leased = false, captureValid = true
    private let generationAuthorized: (UInt32) -> Bool
    private var watchdog: Task<Void, Never>?
    init(
        owner: ReverseScreenInputOwner, display: UInt32, platform: any ReverseScreenInputPlatform,
        expectedBounds: ReverseScreenInputBounds? = nil, authorized: @escaping () -> Bool,
        generationAuthorized: @escaping (UInt32) -> Bool = { _ in true },
        clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) throws {
        guard authorized(), platform.available(), let bounds = platform.bounds(display: display), bounds.valid,
            expectedBounds == nil || expectedBounds == bounds
        else { throw GatewayError.closed }
        self.owner = owner
        self.generationAuthorized = generationAuthorized
        self.display = display
        self.platform = platform
        self.authorized = authorized
        self.baseline = bounds
        self.clock = clock
        point = (bounds.x, bounds.y)
    }
    func configure(generation next: UInt32) {
        guard !closed else { return }
        if next == 0 {
            captureValid = false
            clearGesture()
            return
        }
        guard next > generation else { return }
        clearGesture()
        generation = next
        captureValid = true
    }
    @discardableResult func execute(_ input: ReverseScreenInput) throws -> ReverseScreenInputDisposition {
        defer { reconcileWatchdog() }
        try input.validate()
        guard !closed, input.sequence == sequence else { throw V2Error.invalid }
        sequence += 1
        if input.action == .begin, input.generation == generation,
            let bounds = platform.bounds(display: display), bounds.valid,
            bounds.width == baseline.width, bounds.height == baseline.height, bounds != baseline
        {
            clearGesture()
            baseline = bounds
        }
        guard safe() else {
            clearGesture()
            return .busy
        }
        if generation == 0 || input.generation > generation {
            clearGesture()
            return .busy
        }
        guard input.generation == generation, generation > 0 else { return .stale }
        if input.action == .cancel {
            releaseHeld()
            releaseLease()
            deadline = clock() + 3
            return .applied
        }
        if input.action == .begin {
            clearGesture()
            active = true
        }
        guard active, input.action == .begin || deadline == 0 || clock() < deadline else {
            clearGesture()
            return .busy
        }
        if input.action != .heartbeat && !leased {
            guard platform.acquire(owner, authorized: { safe() }) else {
                clearGesture()
                throw MacScreenInputError.busy
            }
            leased = true
        }
        if let x = input.x, let y = input.y { point = baseline.point(x: x, y: y) }
        deadline = clock() + 3
        switch input.action {
        case .move: try post(.move(point.0, point.1))
        case .down, .up:
            let button = input.button!
            let down = input.action == .down
            guard down != heldButtons.contains(button) else {
                clearGesture()
                return .busy
            }
            if down { heldButtons.insert(button) } else { heldButtons.remove(button) }
            try post(.button(button, down, point.0, point.1))
        case .scroll: try post(.scroll(input.dx!, input.dy!, point.0, point.1))
        case .key:
            let code = input.keyCode!
            let down = input.down!
            guard down != (heldKeys[code] != nil), !down || heldKeys.count < 16 else {
                clearGesture()
                return .busy
            }
            if down { heldKeys[code] = input.modifiers! } else { heldKeys[code] = nil }
            try post(.key(code, down, input.modifiers!))
        case .text:
            guard heldKeys.isEmpty, heldButtons.isEmpty else { return .busy }
            try post(.text(input.text!))
        case .begin, .cancel, .heartbeat: break
        }
        return .applied
    }
    func poll() { if !closed && (!safe() || deadline > 0 && clock() >= deadline) { clearGesture() } }
    private func reconcileWatchdog() {
        guard !closed, leased else {
            watchdog?.cancel()
            watchdog = nil
            return
        }
        guard watchdog == nil else { return }
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                guard !Task.isCancelled else { return }
                self?.poll()
            }
        }
    }
    private func safe() -> Bool {
        captureValid && generationAuthorized(generation) && authorized() && platform.available()
            && platform.bounds(display: display) == baseline
    }
    func close() {
        guard !closed else { return }
        closed = true
        clearGesture()
        watchdog?.cancel()
        watchdog = nil
    }
    func cancelForRecovery() { clearGesture() }
    private func post(_ effect: ReverseScreenInputEffect) throws {
        guard platform.apply(effect, owner: owner, authorized: { safe() }) else {
            clearGesture()
            throw GatewayError.closed
        }
    }
    private func releaseLease() {
        if leased {
            platform.release(owner)
            leased = false
        }
    }
    private func clearGesture() {
        releaseHeld()
        releaseLease()
        active = false
        watchdog?.cancel()
        watchdog = nil
    }
    private func releaseHeld() {
        for button in heldButtons.sorted() {
            platform.apply(.button(button, false, point.0, point.1), owner: owner, authorized: { true })
        }
        heldButtons.removeAll()
        for code in heldKeys.keys.sorted() { platform.apply(.key(code, false, 0), owner: owner, authorized: { true }) }
        heldKeys.removeAll()
        deadline = 0
    }
}
