import AndroidRelayCore
import AppKit
import ApplicationServices
import Carbon
import CoreGraphics
import Foundation
import RelayInteractionCore

enum MacTrackpadEffect: Equatable, Sendable {
    case move(Double, Double), buttons(UInt16), scroll(Double, Double, MacTrackpadInput.Phase)
}
protocol MacTrackpadPlatform: Sendable {
    func unavailable() -> MacControlErrorCode?
    func apply(_ effect: MacTrackpadEffect, owner: String)
}

actor MacTrackpadExecutor {
    private let arbiter: MacPhysicalInputArbiter
    private let platform: any MacTrackpadPlatform
    private let clock: @Sendable () -> TimeInterval
    private let epochMilliseconds: @Sendable () -> Int64
    private var commandExpiry: Int64 = .max
    private var pointerFraction = (x: 0.0, y: 0.0), scrollFraction = (x: 0.0, y: 0.0)
    private var owner: MacTrackpadOwner?
    private var interruption: (owner: MacTrackpadOwner, reason: MacControlErrorCode)?
    private var authorized: (@Sendable () -> Bool)?
    private var deadline: TimeInterval = 0
    private var held: UInt16 = 0
    private var scrolling = false
    private var pointerSender = ic_sender(), pointerReceiver = ic_receiver()
    private var scrollSender = ic_sender(), scrollReceiver = ic_receiver()
    private var watchdog: Task<Void, Never>?
    init(
        arbiter: MacPhysicalInputArbiter = MacPhysicalInputArbiter(), platform: (any MacTrackpadPlatform)? = nil,
        clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        epochMilliseconds: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    ) {
        self.arbiter = arbiter
        self.platform = platform ?? CGTrackpadPlatform(arbiter: arbiter)
        self.clock = clock
        self.epochMilliseconds = epochMilliseconds
    }
    func capability() -> MacControlState {
        let error = platform.unavailable()
        return .init(trackpadSupported: error != .unsupported, trackpadError: error)
    }
    func execute(
        _ input: MacTrackpadInput, owner candidate: MacTrackpadOwner, expiresAtEpochMilliseconds: Int64 = .max,
        authorized authorization: @escaping @Sendable () -> Bool
    ) throws -> MacControlState {
        commandExpiry = expiresAtEpochMilliseconds
        defer { commandExpiry = .max }
        do { return try executeInput(input, owner: candidate, authorized: authorization) } catch {
            if owner == candidate, (error as? MacControlErrorCode) != .leaseBusy { clear() }
            throw error
        }
    }
    private func executeInput(
        _ input: MacTrackpadInput, owner candidate: MacTrackpadOwner,
        authorized authorization: @escaping @Sendable () -> Bool
    ) throws -> MacControlState {
        try input.validate()
        poll(checkPlatform: false)
        if let interruption, interruption.owner == candidate {
            self.interruption = nil
            if input.operation != .begin { throw interruption.reason }
        }
        if input.operation == .end || input.operation == .cancel {
            guard owner == candidate else { throw MacControlErrorCode.stale }
            if input.operation == .end {
                clear()
            } else {
                releasePhysicalInput()
                deadline = clock() + 3
            }
            return .init(trackpadSupported: true)
        }
        guard epochMilliseconds() <= commandExpiry else { throw MacControlErrorCode.stale }
        guard authorization() else {
            if owner == candidate { clear() }
            throw MacControlErrorCode.stale
        }
        if input.operation == .begin {
            guard owner == nil || owner == candidate else { throw MacControlErrorCode.leaseBusy }
            try withPhysicalInput(candidate, authorized: authorization, renew: true) {
                if owner == candidate { releaseEffects() }
                if owner == nil {
                    owner = candidate
                    resetCore(candidate)
                    watchdog = Task { [weak self] in
                        while !Task.isCancelled {
                            try? await Task.sleep(for: .milliseconds(100))
                            guard !Task.isCancelled else { break }
                            await self?.poll(expectedOwner: candidate)
                        }
                    }
                }
                authorized = authorization
                deadline = clock() + 3
            }
            return .init(trackpadSupported: true)
        }
        guard owner == candidate else { throw MacControlErrorCode.stale }
        guard authorization() else {
            clear()
            throw MacControlErrorCode.stale
        }
        if input.operation == .heartbeat || (input.operation == .scroll && !scrolling && input.phase != .begin) {
            if let error = platform.unavailable() {
                clear()
                throw error
            }
            guard clock() < deadline, epochMilliseconds() <= commandExpiry else { throw MacControlErrorCode.stale }
            authorized = authorization
            deadline = clock() + 3
            return .init(trackpadSupported: true)
        }
        try withPhysicalInput(candidate, authorized: authorization, renew: false) {
            authorized = authorization
            deadline = clock() + 3
            switch input.operation {
            case .move: try motion(input.dx!, input.dy!, scroll: false)
            case .scroll:
                if scrolling && input.phase != .change {
                    try critical(IC_SCROLL_END, button: 0, scroll: true)
                    return
                }
                if input.phase == .begin { try critical(IC_SCROLL_BEGIN, button: 0, scroll: true) }
                try motion(input.dx!, input.dy!, scroll: true)
            case .button:
                let bit: UInt16 = input.button == .left ? UInt16(IC_BUTTON_LEFT) : UInt16(IC_BUTTON_RIGHT)
                if input.down! != (held & bit != 0) {
                    try critical(input.down! ? IC_DOWN : IC_UP, button: bit, scroll: false)
                }
            case .click:
                let bit: UInt16 = input.button == .left ? UInt16(IC_BUTTON_LEFT) : UInt16(IC_BUTTON_RIGHT)
                guard held & bit == 0 else { throw MacControlErrorCode.invalidRequest }
                try critical(IC_DOWN, button: bit, scroll: false)
                try critical(IC_UP, button: bit, scroll: false)
            default: throw MacControlErrorCode.invalidRequest
            }
        }
        return .init(trackpadSupported: true)
    }
    func release(route: String) {
        if interruption?.owner.route == route { interruption = nil }
        if owner?.route == route { clear() }
    }
    func poll() { poll(checkPlatform: true) }
    private func poll(checkPlatform: Bool) {
        guard let owner else { return }
        if clock() >= deadline || authorized?() != true {
            clear()
        } else if checkPlatform, let reason = platform.unavailable() {
            interruption = (owner, reason)
            clear()
        }
    }
    func poll(expectedOwner: MacTrackpadOwner) {
        guard owner == expectedOwner else { return }
        poll()
    }
    private func physicalToken(_ owner: MacTrackpadOwner) -> String {
        "trackpad:" + owner.principal + ":" + owner.session + ":" + owner.route + ":" + owner.token
    }
    private func withPhysicalInput(
        _ candidate: MacTrackpadOwner, authorized authorization: () -> Bool,
        renew: Bool, effect: () throws -> Void
    ) throws {
        let token = physicalToken(candidate)
        guard arbiter.acquire(token) else { throw MacControlErrorCode.leaseBusy }
        var outcome: Result<Void, Error>?
        let current = arbiter.withOwner(token) {
            outcome = Result {
                guard authorization(), epochMilliseconds() <= commandExpiry, renew || clock() < deadline else {
                    throw MacControlErrorCode.stale
                }
                if renew, let error = platform.unavailable() { throw error }
                try effect()
            }
        }
        guard current, let outcome else { throw MacControlErrorCode.stale }
        do { try outcome.get() } catch {
            arbiter.withOwner(token) {
                if owner == candidate { releaseEffects() }
                arbiter.release(token)
            }
            throw error
        }
    }
    private func apply(_ effect: MacTrackpadEffect) throws {
        guard let owner else { throw MacControlErrorCode.stale }
        let token = physicalToken(owner)
        var failure: MacControlErrorCode? = .stale
        let current = arbiter.withOwner(token) {
            guard authorized?() == true, clock() < deadline, epochMilliseconds() <= commandExpiry else { return }
            failure = platform.unavailable()
            if failure == nil { platform.apply(effect, owner: token) }
        }
        guard current else { throw MacControlErrorCode.stale }
        if let failure { throw failure }
    }
    private func resetCore(_ candidate: MacTrackpadOwner) {
        let uuid = UUID(uuidString: candidate.token)!.uuid
        let bytes = withUnsafeBytes(of: uuid) { Array($0) }
        let session = ic_session(
            high: bytes.prefix(8).reduce(0) { ($0 << 8) | UInt64($1) },
            low: bytes.suffix(8).reduce(0) { ($0 << 8) | UInt64($1) })
        let config = ic_config(coordinate_limit: 1 << 52)
        let pointer = ic_binding(session: session, epoch: 1, geometry: 1, mode: IC_RELATIVE)
        let scroll = ic_binding(session: session, epoch: 1, geometry: 1, mode: IC_SCROLL)
        _ = ic_sender_init(&pointerSender, pointer, config)
        _ = ic_receiver_init(&pointerReceiver, pointer, config)
        _ = ic_sender_init(&scrollSender, scroll, config)
        _ = ic_receiver_init(&scrollReceiver, scroll, config)
        pointerFraction = (0, 0)
        scrollFraction = (0, 0)
    }
    private func motion(_ dx: Double, _ dy: Double, scroll: Bool) throws {
        let remainder = scroll ? scrollFraction : pointerFraction
        let exactX = dx * Double(IC_UNITS_PER_POINT) + remainder.x
        let exactY = dy * Double(IC_UNITS_PER_POINT) + remainder.y
        let x = Int64(exactX.rounded())
        let y = Int64(exactY.rounded())
        if scroll {
            scrollFraction = (exactX - Double(x), exactY - Double(y))
        } else {
            pointerFraction = (exactX - Double(x), exactY - Double(y))
        }
        var packet = ic_packet()
        let result: ic_result
        if scroll {
            result = ic_sender_relative(&scrollSender, x, y)
            _ = ic_sender_pop_motion(&scrollSender, &packet)
        } else {
            result = ic_sender_relative(&pointerSender, x, y)
            _ = ic_sender_pop_motion(&pointerSender, &packet)
        }
        guard result == IC_OK else {
            clear()
            throw MacControlErrorCode.executionFailed
        }
        try accept(&packet, scroll: scroll)
    }
    private func critical(_ kind: ic_kind, button: UInt16, scroll: Bool) throws {
        var packet = ic_packet()
        let result =
            scroll
            ? ic_sender_critical(&scrollSender, kind, button, &packet)
            : ic_sender_critical(&pointerSender, kind, button, &packet)
        guard result == IC_OK else {
            clear()
            throw MacControlErrorCode.executionFailed
        }
        try accept(&packet, scroll: scroll)
    }
    private func accept(_ packet: inout ic_packet, scroll: Bool) throws {
        var effects = ic_effects()
        let result =
            scroll
            ? ic_receiver_accept(&scrollReceiver, &packet, &effects)
            : ic_receiver_accept(&pointerReceiver, &packet, &effects)
        guard result == IC_OK || result == IC_DUPLICATE else {
            clear()
            throw MacControlErrorCode.executionFailed
        }
        let count = effects.count
        try withUnsafeBytes(of: effects.items) { raw in
            for effect in raw.bindMemory(to: ic_effect.self).prefix(count) {
                switch effect.kind {
                case IC_EFFECT_RELATIVE:
                    let x = Double(effect.x) / Double(IC_UNITS_PER_POINT)
                    let y = Double(effect.y) / Double(IC_UNITS_PER_POINT)
                    try apply(scroll ? .scroll(x, y, .change) : .move(x, y))
                case IC_EFFECT_BUTTONS:
                    try apply(.buttons(effect.buttons))
                    held = effect.buttons
                case IC_EFFECT_SCROLL_BEGIN:
                    try apply(.scroll(0, 0, .begin))
                    scrolling = true
                case IC_EFFECT_SCROLL_END:
                    try apply(.scroll(0, 0, .end))
                    scrolling = false
                case IC_EFFECT_RELEASE_ALL: releaseEffects()
                default: break
                }
            }
        }
    }
    private func releaseEffects() {
        if let owner {
            let token = physicalToken(owner)
            arbiter.withOwner(token) {
                if held != 0 { platform.apply(.buttons(0), owner: token) }
                if scrolling { platform.apply(.scroll(0, 0, .end), owner: token) }
            }
        }
        held = 0
        scrolling = false
        ic_sender_disconnect(&pointerSender)
        ic_sender_disconnect(&scrollSender)
        if let owner { resetCore(owner) }
    }
    private func releasePhysicalInput() {
        guard let owner else { return }
        let token = physicalToken(owner)
        arbiter.withOwner(token) {
            releaseEffects()
            arbiter.release(token)
        }
        held = 0
        scrolling = false
    }
    private func clear() {
        releasePhysicalInput()
        owner = nil
        authorized = nil
        watchdog?.cancel()
        watchdog = nil
    }
}

struct TrackpadClickSequence {
    private var button: UInt16 = 0
    private var location = CGPoint.zero
    private var time = -TimeInterval.infinity
    private var count: Int64 = 0
    mutating func press(button: UInt16, at location: CGPoint, time: TimeInterval, interval: TimeInterval) -> Int64 {
        let nearby = hypot(location.x - self.location.x, location.y - self.location.y) <= 4
        count = self.button == button && nearby && time - self.time <= interval ? count + 1 : 1
        self.button = button
        self.location = location
        self.time = time
        return count
    }
}

struct TrackpadPointerMotion {
    private var clipped = CGPoint.zero

    mutating func move(from location: CGPoint, dx: Double, dy: Double, held: UInt16, bounds: [CGRect])
        -> (point: CGPoint, type: CGEventType, button: CGMouseButton)
    {
        let point = CGPoint(
            x: location.x + dx + (dx * clipped.x > 0 ? clipped.x : 0),
            y: location.y + dy + (dy * clipped.y > 0 ? clipped.y : 0))
        let candidates = bounds.map {
            CGPoint(x: min(max(point.x, $0.minX), $0.maxX - 1), y: min(max(point.y, $0.minY), $0.maxY - 1))
        }
        let target =
            candidates.min { hypot($0.x - point.x, $0.y - point.y) < hypot($1.x - point.x, $1.y - point.y) } ?? location
        clipped = CGPoint(
            x: (point.x - target.x).truncatingRemainder(dividingBy: 1),
            y: (point.y - target.y).truncatingRemainder(dividingBy: 1))
        let type: CGEventType = held & 1 != 0 ? .leftMouseDragged : held & 2 != 0 ? .rightMouseDragged : .mouseMoved
        return (target, type, type == .rightMouseDragged ? .right : .left)
    }
}

final class CGTrackpadPlatform: MacTrackpadPlatform, @unchecked Sendable {
    private let arbiter: MacPhysicalInputArbiter
    private var held: UInt16 = 0
    private var scrollRemainderX: Double = 0, scrollRemainderY: Double = 0
    private var pointer = TrackpadPointerMotion()
    private var clickSequence = TrackpadClickSequence()
    private var clickCounts: [UInt16: Int64] = [:]
    private var clickOwner: String?
    init(arbiter: MacPhysicalInputArbiter) { self.arbiter = arbiter }
    func unavailable() -> MacControlErrorCode? {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return .unsupported }
        if session["CGSSessionScreenIsLocked"] as? Bool == true { return .locked }
        if IsSecureEventInputEnabled() { return .secureInput }
        guard AXIsProcessTrusted(), CGPreflightPostEventAccess() else { return .permissionDenied }
        return nil
    }
    func apply(_ effect: MacTrackpadEffect, owner: String) {
        arbiter.withOwner(owner) {
            if clickOwner != owner {
                pointer = TrackpadPointerMotion()
                clickSequence = TrackpadClickSequence()
                clickCounts = [:]
                clickOwner = owner
            }
            post(effect)
        }
    }
    private func post(_ effect: MacTrackpadEffect) {
        let location = CGEvent(source: nil)?.location ?? .zero
        switch effect {
        case .move(let dx, let dy):
            var displays = [CGDirectDisplayID](repeating: 0, count: 32)
            var count: UInt32 = 0
            _ = CGGetActiveDisplayList(32, &displays, &count)
            let movement = pointer.move(
                from: location, dx: dx, dy: dy, held: held,
                bounds: displays.prefix(Int(count)).map { CGDisplayBounds($0) })
            CGEvent(
                mouseEventSource: nil, mouseType: movement.type, mouseCursorPosition: movement.point,
                mouseButton: movement.button)?.post(tap: .cghidEventTap)
        case .buttons(let bits):
            for (bit, button, down, up): (UInt16, CGMouseButton, CGEventType, CGEventType) in [
                (1, .left, .leftMouseDown, .leftMouseUp), (2, .right, .rightMouseDown, .rightMouseUp),
            ] {
                if (held & bit != 0) != (bits & bit != 0) {
                    if bits & bit != 0 {
                        clickCounts[bit] = clickSequence.press(
                            button: bit, at: location,
                            time: ProcessInfo.processInfo.systemUptime, interval: NSEvent.doubleClickInterval)
                    }
                    let event = CGEvent(
                        mouseEventSource: nil, mouseType: bits & bit != 0 ? down : up,
                        mouseCursorPosition: location, mouseButton: button)
                    event?.setIntegerValueField(.mouseEventClickState, value: clickCounts[bit] ?? 1)
                    event?.post(tap: .cghidEventTap)
                }
            }
            held = bits
        case .scroll(let dx, let dy, let phase):
            if phase == .begin {
                scrollRemainderX = 0
                scrollRemainderY = 0
            }
            scrollRemainderX += dx
            scrollRemainderY += dy
            let x = scrollRemainderX.rounded(.towardZero)
            let y = scrollRemainderY.rounded(.towardZero)
            scrollRemainderX -= x
            scrollRemainderY -= y
            let event = CGEvent(
                scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(y), wheel2: Int32(x),
                wheel3: 0)
            event?.setIntegerValueField(
                .scrollWheelEventScrollPhase, value: phase == .begin ? 1 : phase == .end ? 4 : 2)
            event?.post(tap: .cghidEventTap)
            if phase == .end {
                scrollRemainderX = 0
                scrollRemainderY = 0
            }
        }
    }
}
