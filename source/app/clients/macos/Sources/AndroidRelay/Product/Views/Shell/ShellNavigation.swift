import AndroidRelayCore
import AppKit
import Combine

@MainActor public final class ShellNavigation: ObservableObject {
    public static let shared = ShellNavigation()
    @Published public var selection: ShellSection {
        didSet {
            guard oldValue != selection else { return }
            defaults.set(selection.rawValue, forKey: "shell.selection.v1")
            if history[index] != selection {
                history.removeSubrange((index + 1)...)
                history.append(selection)
                index += 1
            }
        }
    }
    private var history: [ShellSection] = []
    private var index = 0
    var canGoBack: Bool { index > 0 }
    var canGoForward: Bool { index + 1 < history.count }
    func goBack() {
        guard canGoBack else { return }
        index -= 1
        selection = history[index]
    }
    func goForward() {
        guard canGoForward else { return }
        index += 1
        selection = history[index]
    }

    @Published public var sidebarVisible: Bool {
        didSet { defaults.set(sidebarVisible, forKey: "shell.sidebarVisible.v1") }
    }
    @Published var setupPresented = false
    @Published var setupPreviouslyConnected = false
    @Published var shortcutsPresented = false
    private let defaults: UserDefaults
    private var presentMain: (() -> Void)?
    private var pendingPresentation = false
    weak var mainWindow: NSWindow?
    private var sheetEnd: AnyCancellable?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        selection = ShellSection.restored(
            defaults.string(forKey: "shell.selection.v1")
                ?? defaults.string(forKey: "parent.selection"))
        sidebarVisible = defaults.object(forKey: "shell.sidebarVisible.v1") as? Bool ?? true
        history = [selection]
    }

    func bindMainWindow(_ action: @escaping () -> Void) {
        presentMain = action
        if pendingPresentation {
            pendingPresentation = false
            Task { @MainActor in action() }
        }
    }
    private func bringMainForward() {
        if let presentMain { presentMain() } else { pendingPresentation = true }
    }
    public func select(_ section: ShellSection, bringForward: Bool = true) {
        sheetEnd = nil
        if section != selection, let mainWindow, let sheet = mainWindow.attachedSheet,
            [.editedSheet, .savingSheet].contains(CloseCoordinator.shared.surface(of: sheet))
        {
            sheetEnd = NotificationCenter.default.publisher(for: NSWindow.didEndSheetNotification, object: mainWindow)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.select(section, bringForward: false) }
        } else {
            selection = section
        }
        if bringForward { bringMainForward() }
    }
    public func connectPhone(previouslyConnected: Bool = false) {
        setupPreviouslyConnected = previouslyConnected
        setupPresented = true
        bringMainForward()
    }
    public func showShortcuts() {
        shortcutsPresented = true
        bringMainForward()
    }
}

extension ProductRoot {
    public func showMainSection(_ section: ShellSection) {
        if section == .calls { phoneSection = "최근 통화" }
        if section == .messages { phoneSection = "문자" }
        ShellNavigation.shared.select(section)
    }

    func showContact(_ number: String) {
        phone.revealedContact = number
        phoneSection = "연락처"
        ShellNavigation.shared.select(.calls)
    }

    func showNotification(_ id: String) {
        collections.revealedNotification.send(id)
        showMainSection(.notifications)
    }

    public func openMessages(number: String? = nil) {
        if let number, !number.isEmpty { phone.beginMessage(to: number) }
        showMainSection(.messages)
    }
}
