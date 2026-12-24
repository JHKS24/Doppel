import AndroidRelayCore
import AppKit
import Carbon
import SwiftUI

@MainActor final class HelperPanelPresenter {
    static let shared = HelperPanelPresenter()
    private var panel: HelperPanelWindow?
    private var pasteMonitor: Any?

    func open(root: ProductRoot, from origin: HelperOrigin, near anchor: NSWindow? = nil) {
        let panel = self.panel ?? make(root: root)
        self.panel = panel
        panel.title = L10n.render("도우미")
        HelperScreenModel.shared.opened(from: origin)
        if !panel.isVisible { place(panel, near: anchor) }
        SettingsNavigator.activateForNavigation { NSApp.activate(ignoringOtherApps: true) }
        panel.makeKeyAndOrderFront(nil)
    }

    func toggle(root: ProductRoot, from origin: HelperOrigin, near anchor: NSWindow? = nil) {
        if let panel, panel.isVisible, panel.isKeyWindow {
            close()
        } else {
            open(root: root, from: origin, near: anchor)
        }
    }

    func close() { panel?.orderOut(nil) }

    static func openSettings(_ route: HelperSettingsRoute) {
        HelperScreenModel.shared.settingsRoute = route
        SettingsNavigator.open(location: V4SettingsEntry.helper.location)
    }

    static func openSettings(item: String) {
        SettingsNavigator.open(location: SettingsLocation(page: .privacyHelp, itemID: item))
    }

    private func make(root: ProductRoot) -> HelperPanelWindow {
        let panel = HelperPanelWindow(
            contentRect: NSRect(x: 0, y: 0, width: HelperLook.width, height: HelperLook.height),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            panel.standardWindowButton(button)?.isHidden = true
        }
        panel.isFloatingPanel = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        panel.minSize = NSSize(width: 360, height: 420)
        panel.contentViewController = NSHostingController(
            rootView: HelperPanelRoot(
                prefs: root.preferences,
                close: { [weak self] in self?.close() }))
        pasteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak panel] event in
            let taken = MainActor.assumeIsolated { () -> Bool in
                let model = HelperScreenModel.shared
                guard let panel, event.window === panel, HelperAttachmentIntake.isPaste(event), model.composerShown,
                    model.canAttach, let actions = model.actions
                else { return false }
                return HelperAttachmentIntake.paste(.general, into: actions)
            }
            return taken ? nil : event
        }
        return panel
    }

    private func place(_ panel: NSWindow, near anchor: NSWindow?) {
        let size = panel.frame.size
        let margin = RelayMetrics.Spacing.l
        if let anchor, anchor.isVisible, anchor !== panel {
            let frame = anchor.frame
            let screen = (anchor.screen ?? NSScreen.main)?.visibleFrame ?? frame
            var origin = NSPoint(x: frame.maxX - size.width - margin, y: frame.maxY - size.height - 52 - margin)
            origin.x = min(max(origin.x, screen.minX + margin), screen.maxX - size.width - margin)
            origin.y = min(max(origin.y, screen.minY + margin), screen.maxY - size.height - margin)
            panel.setFrameOrigin(origin)
        } else if let screen = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: screen.maxX - size.width - margin, y: screen.maxY - size.height - margin))
        }
    }
}

private struct HelperPanelRoot: View {
    @ObservedObject var prefs: ProductPreferences
    let close: () -> Void
    var body: some View { styledBody.buttonStyle(RelayActionButtonStyle()) }

    @ViewBuilder private var styledBody: some View {
        HelperPanelView(model: .shared, prefs: prefs, close: close, openSettings: HelperPanelPresenter.openSettings)
            .productAppearance(prefs.policy.appearance, accent: prefs.policy.accentColor)
            .productLocalization()
    }
}

final class HelperPanelWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { orderOut(nil) }
}

struct HelperOpenButton: View {
    let root: ProductRoot
    let origin: HelperOrigin
    @State private var window: NSWindow?

    var body: some View {
        Button {
            HelperPanelPresenter.shared.toggle(root: root, from: origin, near: window)
        } label: {
            Image(systemName: "sparkle")
        }
        .help(L10n.render("도우미에게 묻기"))
        .accessibilityLabel(L10n.render("도우미에게 묻기"))
        .background(HelperWindowReader { window = $0 })
    }
}

struct HelperWhyButton: View {
    let root: ProductRoot
    let problem: String
    @State private var window: NSWindow?

    var body: some View {
        Button(L10n.render("왜 안 돼요?")) {
            HelperPanelPresenter.shared.open(root: root, from: .problem(problem), near: window)
        }
        .help(L10n.render("이 오류를 담아 도우미에게 물어요"))
        .background(HelperWindowReader { window = $0 })
    }
}

private struct HelperWindowReader: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void
    func makeNSView(context: Context) -> NSView { Probe(onWindow: onWindow) }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class Probe: NSView {
        let onWindow: (NSWindow?) -> Void
        init(onWindow: @escaping (NSWindow?) -> Void) {
            self.onWindow = onWindow
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let window = window
            DispatchQueue.main.async { [onWindow] in onWindow(window) }
        }
    }
}

@MainActor final class HelperHotKey {
    static let shared = HelperHotKey()
    static let signature: OSType = 0x4448_4C50
    nonisolated static let shortcutDisplay = "⌥⌘/"
    private var key: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private weak var root: ProductRoot?

    func install(root: ProductRoot) {
        guard handler == nil else { return }
        self.root = root
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ in
                guard HelperHotKey.matches(event, signature: HelperHotKey.signature) else {
                    return OSStatus(eventNotHandledErr)
                }
                Task { @MainActor in
                    guard let root = HelperHotKey.shared.root else { return }
                    HelperPanelPresenter.shared.toggle(root: root, from: .shortcut)
                }
                return noErr
            }, 1, &spec, nil, &handler)
        let id = EventHotKeyID(signature: Self.signature, id: 1)
        RegisterEventHotKey(
            UInt32(kVK_ANSI_Slash), UInt32(cmdKey | optionKey), id, GetApplicationEventTarget(), 0, &key)
    }

    nonisolated static func matches(_ event: EventRef?, signature: OSType) -> Bool {
        guard let event else { return false }
        var hotKey = EventHotKeyID()
        let status = GetEventParameter(
            event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
            MemoryLayout<EventHotKeyID>.size, nil, &hotKey)
        return status == noErr && hotKey.signature == signature
    }
}
