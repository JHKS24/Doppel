import AndroidRelayCore
@preconcurrency import ApplicationServices
import Carbon
import CoreGraphics
import Foundation

public final class CGReverseScreenInputPlatform: ReverseScreenInputPlatform, @unchecked Sendable {
    private let arbiter: MacPhysicalInputArbiter
    private let safety: @Sendable () -> Bool
    private let keyboardSafety: @Sendable () -> Bool
    private let displayBounds: @Sendable (UInt32) -> ReverseScreenInputBounds?
    private let post: @Sendable (ReverseScreenInputEffect, Set<UInt8>) -> Bool
    private var buttons: Set<UInt8> = [], keys: Set<UInt16> = []
    public init(arbiter: MacPhysicalInputArbiter) {
        self.arbiter = arbiter
        safety = Self.preflight
        keyboardSafety = { !IsSecureEventInputEnabled() }
        displayBounds = Self.systemBounds
        post = Self.postEvent
    }
    init(
        arbiter: MacPhysicalInputArbiter, safety: @escaping @Sendable () -> Bool,
        keyboardSafety: @escaping @Sendable () -> Bool = { true },
        bounds: @escaping @Sendable (UInt32) -> ReverseScreenInputBounds?,
        post: @escaping @Sendable (ReverseScreenInputEffect, Set<UInt8>) -> Void
    ) {
        self.arbiter = arbiter
        self.safety = safety
        self.keyboardSafety = keyboardSafety
        displayBounds = bounds
        self.post = { effect, buttons in
            post(effect, buttons)
            return true
        }
    }
    private func token(_ owner: ReverseScreenInputOwner) -> String {
        "screen:" + owner.peer + ":" + owner.session + ":" + owner.route + ":" + owner.resource
    }
    public func available() -> Bool { safety() }
    public func bounds(display: UInt32) -> ReverseScreenInputBounds? { displayBounds(display) }
    public func acquire(_ owner: ReverseScreenInputOwner, authorized: () -> Bool) -> Bool {
        safety() && authorized() && arbiter.acquire(token(owner))
    }
    public func apply(_ effect: ReverseScreenInputEffect, owner: ReverseScreenInputOwner, authorized: () -> Bool)
        -> Bool
    {
        var posted = false
        arbiter.withOwner(token(owner)) {
            let release: Bool
            switch effect {
            case .button(_, false, _, _), .key(_, false, _): release = true
            default: release = false
            }
            if case .text(let text) = effect {
                guard keys.isEmpty, buttons.isEmpty, let graphemes = ReverseScreenInput.textGraphemes(text) else {
                    return
                }
                for grapheme in graphemes {
                    guard authorized(), safety(), keyboardSafety(), post(.text(grapheme), buttons) else { return }
                }
                posted = true
                return
            }
            guard release || authorized() && safety() else { return }
            if case .key(_, true, _) = effect, !keyboardSafety() { return }
            switch effect {
            case .button(let button, let down, _, _): if down { buttons.insert(button) } else { buttons.remove(button) }
            case .key(let key, let down, _): if down { keys.insert(key) } else { keys.remove(key) }
            default: break
            }
            posted = post(effect, buttons)
        }
        return posted
    }
    public func release(_ owner: ReverseScreenInputOwner) {
        let token = token(owner)
        arbiter.withOwner(token) {
            let point = CGEvent(source: nil)?.location ?? .zero
            for button in buttons.sorted() { _ = post(.button(button, false, point.x, point.y), []) }
            for key in keys.sorted() { _ = post(.key(key, false, 0), []) }
            buttons.removeAll()
            keys.removeAll()
            arbiter.release(token)
        }
    }
    @MainActor public static func requestFromLocalUserAction() {
        _ = CGRequestPostEventAccess()
        _ = AXIsProcessTrustedWithOptions(
            [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }
    private static func preflight() -> Bool {
        safetyAllowsInput(
            session: CGSessionCopyCurrentDictionary() as? [String: Any], secureInput: false,
            accessibility: AXIsProcessTrusted(), postEventAccess: CGPreflightPostEventAccess(), keyboard: false)
    }
    static func safetyAllowsInput(
        session: [String: Any]?, secureInput: Bool, accessibility: Bool, postEventAccess: Bool, keyboard: Bool = true
    ) -> Bool {
        guard let session, session["CGSSessionScreenIsLocked"] as? Bool != true,
            (!keyboard || !secureInput), accessibility, postEventAccess
        else { return false }
        return true
    }
    private static func systemBounds(_ display: UInt32) -> ReverseScreenInputBounds? {
        guard CGDisplayIsActive(display) != 0 else { return nil }
        let rectangle = CGDisplayBounds(display)
        return .init(x: rectangle.minX, y: rectangle.minY, width: rectangle.width, height: rectangle.height)
    }
    static func unicodeEvents(_ text: String) -> [CGEvent]? {
        guard let graphemes = ReverseScreenInput.textGraphemes(text) else { return nil }
        var events: [CGEvent] = []
        for grapheme in graphemes {
            let units = Array(grapheme.utf16)
            for down in [true, false] {
                guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 49, keyDown: down) else { return nil }
                event.flags = []
                units.withUnsafeBufferPointer {
                    event.keyboardSetUnicodeString(stringLength: down ? units.count : 0, unicodeString: $0.baseAddress!)
                }
                events.append(event)
            }
        }
        return events
    }
    static func keyboardFlags(_ existing: CGEventFlags, modifiers: UInt8) -> CGEventFlags {
        let mapping: [(UInt8, CGEventFlags)] = [
            (1, .maskShift), (2, .maskControl), (4, .maskAlternate), (8, .maskCommand),
        ]
        var flags = existing
        for (bit, flag) in mapping {
            if modifiers & bit != 0 { flags.insert(flag) } else { flags.remove(flag) }
        }
        return flags
    }
    private static func postEvent(_ effect: ReverseScreenInputEffect, buttons: Set<UInt8>) -> Bool {
        switch effect {
        case .move(let x, let y):
            let type: CGEventType =
                buttons.contains(0) ? .leftMouseDragged : buttons.contains(1) ? .rightMouseDragged : .mouseMoved
            CGEvent(
                mouseEventSource: nil, mouseType: type, mouseCursorPosition: .init(x: x, y: y),
                mouseButton: buttons.contains(1) ? .right : .left)?.post(tap: .cghidEventTap)
        case .button(let button, let down, let x, let y):
            let type: CGEventType =
                button == 0 ? (down ? .leftMouseDown : .leftMouseUp) : (down ? .rightMouseDown : .rightMouseUp)
            CGEvent(
                mouseEventSource: nil, mouseType: type, mouseCursorPosition: .init(x: x, y: y),
                mouseButton: button == 0 ? .left : .right)?.post(tap: .cghidEventTap)
        case .scroll(let dx, let dy, let x, let y):
            CGEvent(
                mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: .init(x: x, y: y),
                mouseButton: .left)?.post(tap: .cghidEventTap)
            CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0)?
                .post(tap: .cghidEventTap)
        case .key(let code, let down, let modifiers):
            let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
            if let event {
                event.flags = keyboardFlags(event.flags, modifiers: modifiers)
                event.post(tap: .cghidEventTap)
            }
        case .text(let text):
            guard let events = unicodeEvents(text) else { return false }
            for index in stride(from: 0, to: events.count, by: 2) {
                events[index].post(tap: .cghidEventTap)
                events[index + 1].post(tap: .cghidEventTap)
            }
        }
        return true
    }
}
