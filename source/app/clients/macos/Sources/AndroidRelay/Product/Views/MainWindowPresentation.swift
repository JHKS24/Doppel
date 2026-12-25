import AppKit
import SwiftUI

@MainActor public final class RelayMainWindowPresenter {
    private weak var window: NSWindow?
    private var openScene: (() -> Void)?
    private var fallbackOpenScene: (() -> Void)?
    private var fallbackTried = false
    private let navigation: ShellNavigation
    private var waitingForSceneOpener = false
    private var wantsWindow = false

    public init() { navigation = .shared }
    init(navigation: ShellNavigation) { self.navigation = navigation }

    public var hidesFirstWindow = false

    func bind(window: NSWindow?, openScene: @escaping () -> Void) {
        if let window {
            if hidesFirstWindow {
                hidesFirstWindow = false
                window.orderOut(nil)
            }
            self.window = window
            navigation.mainWindow = window
            CloseCoordinator.shared.register(window, as: .main)
        }
        bindSceneOpener(openScene)
        if wantsWindow {
            DispatchQueue.main.async { [weak self] in self?.restoreWindow() }
        }
    }

    func bindSceneOpener(_ openScene: @escaping () -> Void) {
        self.openScene = openScene
        navigation.bindMainWindow { [weak self] in self?.show() }
        if waitingForSceneOpener {
            waitingForSceneOpener = false
            fallbackTried = false
            DispatchQueue.main.async { [weak self] in self?.show() }
        }
    }

    func bindFallbackSceneOpener(_ open: @escaping () -> Void) {
        fallbackOpenScene = open
        guard openScene == nil else { return }
        navigation.bindMainWindow { [weak self] in self?.show() }
        if waitingForSceneOpener, !fallbackTried {
            fallbackTried = true
            DispatchQueue.main.async { [weak self] in self?.show() }
        }
    }

    public func show() {
        wantsWindow = true
        if let openScene {
            waitingForSceneOpener = false
            openScene()
        } else {
            waitingForSceneOpener = true
            if let fallbackOpenScene {
                fallbackTried = true
                fallbackOpenScene()
            }
        }
        restoreWindow()
        DispatchQueue.main.async { [weak self] in self?.restoreWindow() }
    }

    private func restoreWindow() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        guard let window else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        wantsWindow = false
    }
}

public struct RelayMainSceneRegistration: NSViewRepresentable {
    private let presenter: RelayMainWindowPresenter
    @Environment(\.openWindow) private var openWindow

    public init(presenter: RelayMainWindowPresenter) { self.presenter = presenter }
    public func makeNSView(context: Context) -> NSView { NSView() }
    public func updateNSView(_ nsView: NSView, context: Context) {
        let open = openWindow
        presenter.bindSceneOpener { open(id: "main") }
    }
}

public struct RelayMainWindowOpenerCommands: Commands {
    private let presenter: RelayMainWindowPresenter
    @Environment(\.openWindow) private var openWindow

    public init(presenter: RelayMainWindowPresenter) { self.presenter = presenter }

    public var body: some Commands {
        let open = openWindow
        let _ = presenter.bindFallbackSceneOpener { open(id: "main") }
        EmptyCommands()
    }
}

public struct RelayMainWindowRegistration: NSViewRepresentable {
    private let presenter: RelayMainWindowPresenter
    @Environment(\.openWindow) private var openWindow

    public init(presenter: RelayMainWindowPresenter) { self.presenter = presenter }

    public func makeNSView(context: Context) -> NSView { WindowProbe() }

    public func updateNSView(_ nsView: NSView, context: Context) {
        guard let probe = nsView as? WindowProbe else { return }
        let open = openWindow
        probe.onWindow = { [weak presenter] window in
            presenter?.bind(window: window, openScene: { open(id: "main") })
        }
        probe.onWindow?(probe.window)
    }
}

@MainActor private final class WindowProbe: NSView {
    var onWindow: ((NSWindow?) -> Void)?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindow?(window)
    }
}
