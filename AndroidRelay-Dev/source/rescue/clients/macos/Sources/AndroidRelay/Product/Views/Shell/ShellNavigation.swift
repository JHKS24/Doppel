import AndroidRelayCore
import Combine
import Foundation

@MainActor public final class ShellNavigation: ObservableObject {
  public static let shared = ShellNavigation()
  @Published public var selection: ShellSection {
    didSet { defaults.set(selection.rawValue, forKey: "shell.selection.v1") }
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

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    selection = ShellSection.restored(defaults.string(forKey: "shell.selection.v1")
      ?? defaults.string(forKey: "parent.selection"))
    sidebarVisible = defaults.object(forKey: "shell.sidebarVisible.v1") as? Bool ?? true
  }

  func bindMainWindow(_ action: @escaping () -> Void) {
    presentMain = action
    if pendingPresentation {
      pendingPresentation = false
      Task { @MainActor in action() }
    }
  }
  private func bringMainForward() {
    if let presentMain { presentMain() }
    else { pendingPresentation = true }
  }
  public func select(_ section: ShellSection, bringForward: Bool = true) {
    selection = section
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

  public func openMessages(number: String? = nil) {
    if let number, !number.isEmpty { phone.beginMessage(to: number) }
    showMainSection(.messages)
  }
}
