import AndroidRelayCore
import AppKit
import SwiftUI

enum CloseSurface: String, CaseIterable, Sendable {
    case popover, sheet, editedSheet, savingSheet, doppWindow, window, quickDial, codePopup, incomingCall, phone, main
}

enum CloseTrigger: Equatable, Sendable {
    case escape(doppelInFront: Bool)
    case clickInDoppel
    case clickInOtherApp
}

enum CloseOutcome: Equatable, Sendable { case asToday, closes, stays }

enum EscapeTarget: Equatable, Sendable { case composition, popover, search, sheet, window, none }

enum CloseRules {
    static let codePopupGrace: TimeInterval = 1

    static func outcome(_ surface: CloseSurface, _ trigger: CloseTrigger, age: TimeInterval = .infinity) -> CloseOutcome
    {
        switch (surface, trigger) {
        case (.popover, _), (.phone, _), (.main, _): .asToday
        case (.sheet, .escape): .asToday
        case (.sheet, .clickInDoppel): .closes
        case (.sheet, .clickInOtherApp): .stays
        case (.editedSheet, .escape): .asToday
        case (.editedSheet, _): .stays
        case (.savingSheet, _): .stays
        case (.doppWindow, .escape), (.doppWindow, .clickInDoppel): .closes
        case (.doppWindow, .clickInOtherApp): .stays
        case (.window, .escape): .closes
        case (.window, _): .stays
        case (.quickDial, .escape): .asToday
        case (.quickDial, _): .closes
        case (.codePopup, .escape(let front)): front ? .closes : .stays
        case (.codePopup, _): age < codePopupGrace ? .stays : .closes
        case (.incomingCall, .escape): .asToday
        case (.incomingCall, _): .stays
        }
    }

    static func clickPassesThrough(_ surface: CloseSurface, _ trigger: CloseTrigger) -> Bool {
        trigger == .clickInOtherApp || surface == .codePopup
    }

    static func escapeTarget(composing: Bool, popover: Bool, searchHasText: Bool, sheet: Bool, window: Bool)
        -> EscapeTarget
    {
        if composing { return .composition }
        if popover { return .popover }
        if searchHasText { return .search }
        if sheet { return .sheet }
        return window ? .window : .none
    }
}

@MainActor final class CloseCoordinator {
    static let shared = CloseCoordinator()

    private struct Entry {
        weak var window: NSWindow?
        let surface: CloseSurface
        var shownAt: Date
        let close: () -> Void
    }

    private var entries: [ObjectIdentifier: Entry] = [:]
    private var staying: [ObjectIdentifier: (window: Weak, saving: Bool)] = [:]
    private var mouseMonitor: Any?
    private var keyMonitor: Any?
    private var otherAppMonitor: Any?
    var escapeClaim: (() -> Void)?
    var now: () -> Date = Date.init

    final class Weak {
        weak var window: NSWindow?
        init(_ window: NSWindow) { self.window = window }
    }

    func start() {
        guard mouseMonitor == nil else { return }
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
            [weak self] event in
            let swallow = MainActor.assumeIsolated { self?.mouseDown(event) ?? false }
            return swallow ? nil : event
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let swallow = MainActor.assumeIsolated { self?.keyDown(event) ?? false }
            return swallow ? nil : event
        }
    }

    func register(_ window: NSWindow, as surface: CloseSurface, close: (() -> Void)? = nil) {
        let action = close ?? { [weak window] in window?.performClose(nil) }
        entries = entries.filter { $0.value.window != nil }
        entries[ObjectIdentifier(window)] = Entry(window: window, surface: surface, shownAt: now(), close: action)
        watchOtherApps()
    }

    func unregister(_ window: NSWindow) {
        entries[ObjectIdentifier(window)] = nil
        watchOtherApps()
    }

    func shown(_ window: NSWindow) {
        entries[ObjectIdentifier(window)]?.shownAt = now()
        watchOtherApps()
    }

    func hidden(_ window: NSWindow) { watchOtherApps() }

    func setStays(_ window: NSWindow, _ on: Bool, saving: Bool = false) {
        if on {
            staying[ObjectIdentifier(window)] = (Weak(window), saving)
        } else {
            staying[ObjectIdentifier(window)] = nil
        }
    }

    func surface(of window: NSWindow) -> CloseSurface? {
        if let entry = entries[ObjectIdentifier(window)] { return entry.surface }
        guard window.sheetParent != nil, !(window is NSSavePanel) else { return nil }
        guard let stay = staying[ObjectIdentifier(window)], stay.window.window === window else { return .sheet }
        return stay.saving ? .savingSheet : .editedSheet
    }

    private func visible(_ surface: CloseSurface) -> [Entry] {
        entries.values.filter { $0.surface == surface && $0.window?.isVisible == true }
    }

    private func related(_ window: NSWindow?, to owner: NSWindow) -> Bool {
        var current = window
        while let w = current {
            if w === owner { return true }
            current = w.sheetParent ?? w.parent
        }
        return false
    }

    @discardableResult func mouseDown(_ event: NSEvent) -> Bool {
        let target = event.window
        var swallow = false
        if let parent = target, let sheet = parent.attachedSheet, let surface = surface(of: sheet),
            CloseRules.outcome(surface, .clickInDoppel) == .closes
        {
            cancel(sheet)
            swallow = true
        }
        for entry in visible(.codePopup) where entry.window !== target {
            if CloseRules.outcome(.codePopup, .clickInDoppel, age: now().timeIntervalSince(entry.shownAt)) == .closes {
                entry.close()
            }
        }
        for entry in visible(.quickDial) {
            guard let owner = entry.window, !related(target, to: owner), target?.level != .statusBar else { continue }
            entry.close()
            swallow = true
        }
        for entry in visible(.doppWindow) {
            guard let owner = entry.window, owner.attachedSheet == nil, let target, !related(target, to: owner),
                target.styleMask.contains(.titled), !(target is NSPanel)
            else { continue }
            entry.close()
            swallow = true
        }
        return swallow
    }

    func clickInOtherApp() {
        for surface in [CloseSurface.quickDial, .codePopup] {
            for entry in visible(surface) {
                let age = now().timeIntervalSince(entry.shownAt)
                if CloseRules.outcome(surface, .clickInOtherApp, age: age) == .closes { entry.close() }
            }
        }
    }

    private func watchOtherApps() {
        let needed = !visible(.quickDial).isEmpty || !visible(.codePopup).isEmpty
        if needed, otherAppMonitor == nil {
            otherAppMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
                [weak self] _ in
                MainActor.assumeIsolated { self?.clickInOtherApp() }
            }
        } else if !needed, let monitor = otherAppMonitor {
            NSEvent.removeMonitor(monitor)
            otherAppMonitor = nil
        }
    }

    static func isEscape(_ event: NSEvent) -> Bool {
        event.keyCode == 53 && event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
    }

    @discardableResult func keyDown(_ event: NSEvent) -> Bool {
        guard Self.isEscape(event) else { return false }
        if let escapeClaim {
            escapeClaim()
            return true
        }
        let window = event.window ?? NSApp.keyWindow
        let editor = window?.firstResponder as? NSTextView
        if editor?.hasMarkedText() == true { return false }
        if let window, surface(of: window) == .savingSheet { return true }
        for entry in visible(.codePopup) where window.map({ surface(of: $0).map { $0 != .phone } ?? false }) ?? true {
            if CloseRules.outcome(.codePopup, .escape(doppelInFront: NSApp.isActive)) == .closes {
                entry.close()
                return true
            }
        }
        guard let window, let surface = surface(of: window), surface == .window || surface == .doppWindow else {
            return false
        }
        let search = (editor?.delegate as? NSSearchField).map { !$0.stringValue.isEmpty } ?? false
        let popover = window.childWindows?.last { $0.isVisible && $0.contentViewController != nil }
        let target = CloseRules.escapeTarget(
            composing: false, popover: popover != nil, searchHasText: search,
            sheet: window.attachedSheet != nil, window: true)
        if target == .popover {
            popover?.cancelOperation(nil)
            return true
        }
        guard target == .window, CloseRules.outcome(surface, .escape(doppelInFront: true)) == .closes else {
            return false
        }
        entries[ObjectIdentifier(window)]?.close()
        return true
    }

    static func escapeEvent(for window: NSWindow) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}",
            isARepeat: false, keyCode: 53)
    }

    func cancel(_ sheet: NSWindow) {
        guard let escape = Self.escapeEvent(for: sheet) else { return }
        if sheet.performKeyEquivalent(with: escape) { return }
        sheet.sendEvent(escape)
    }
}

private struct CloseStaysRegistration: NSViewRepresentable {
    let stays: Bool
    let saving: Bool

    final class Probe: NSView {
        var stays = false
        var saving = false
        private weak var registered: NSWindow?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }
        func apply() {
            if let registered, registered !== window { CloseCoordinator.shared.setStays(registered, false) }
            registered = window
            if let window { CloseCoordinator.shared.setStays(window, stays || saving, saving: saving) }
        }
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {
        view.stays = stays
        view.saving = saving
        view.apply()
    }
}

private struct CloseStaysWhenChanged<Value: Equatable>: ViewModifier {
    let value: Value
    let saving: Bool
    @State private var first: Value?

    func body(content: Content) -> some View {
        content
            .staysOnOutsideClick(first.map { $0 != value } ?? false, saving: saving)
            .onAppear { if first == nil { first = value } }
    }
}

struct EscapeCloseButton: View {
    let action: () -> Void

    var body: some View {
        Button(L10n.render("닫기"), action: action)
            .keyboardShortcut(.cancelAction)
            .frame(width: 0, height: 0)
            .opacity(0)
            .accessibilityHidden(true)
    }
}

extension View {
    func staysOnOutsideClick(_ stays: Bool, saving: Bool = false) -> some View {
        background(
            CloseStaysRegistration(stays: stays, saving: saving).frame(width: 0, height: 0).accessibilityHidden(true))
    }

    func staysWhenChanged<Value: Equatable>(_ value: Value, saving: Bool = false) -> some View {
        modifier(CloseStaysWhenChanged(value: value, saving: saving))
    }
}
