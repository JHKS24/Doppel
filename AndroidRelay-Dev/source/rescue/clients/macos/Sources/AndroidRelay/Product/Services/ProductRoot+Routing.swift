import AndroidRelayCore
import AppKit
import Combine
import Foundation
import SwiftUI

extension ProductRoot {
  public func openPhone() { showMainSection(.calls) }

  func presentPhoneWindow() {
    guard !isPhone else { return }
    showMainSection(.calls)
  }

  public func startDesktopHooks() {
    if isPhone {
      if ProcessInfo.processInfo.arguments.contains("--quick") {
        Task { [weak self] in self?.phone.helperHandoffResult = await PhoneLauncher.forward(URL(string: "\(RelayIdentity.current.phoneURLScheme)://quick")!) }
      }
      return
    }
    guard quickAccess == nil else { return }
    if !isPhone {
      NotificationCenter.default.publisher(for: Notification.Name("AndroidRelay.shell.navigate"))
        .receive(on: RunLoop.main)
        .sink { [weak self] note in
          guard let self, let id = note.userInfo?["section"] as? String,
            let section = ShellSection(rawValue: id) else { return }
          if section == .messages { self.openMessages(number: note.userInfo?["number"] as? String) }
          else { self.showMainSection(section) }
        }.store(in: &subscriptions)
      NotificationCenter.default.publisher(for: Notification.Name("AndroidRelay.shell.openScreen"))
        .receive(on: RunLoop.main)
        .sink { [weak self] _ in
          guard let self else { return }
          Task { await self.service.refresh(force: true); self.showPhoneScreen() }
        }.store(in: &subscriptions)
    }
    let access = QuickAccess(root: self)
    quickAccess = access
    quickAction = { [weak access] in access?.showPanel() }
    access.install()
    HelperHotKey.shared.install(root: self)
    HelperEngineAdapter.install(root: self)
    collections.startMonitoring()
    startClipboardAutomation()
    let images = ImageClipboardController(service: service, preferences: preferences)
    images.onApplied = { [weak self] in
      self?.didApplyClipboardFromPhone()
    }
    imageClipboard = images
    images.start()
    updateBluetoothLifecycle(createIfEnabled: true)
  }

  public func showQuickAccess(query: String = "") { quickAccess?.showPanel(query: query) }

  public func route(_ url: URL) {
    if isPhone, PhoneURLRoute.parse(url) != nil {
      Task { [weak self] in self?.phone.helperHandoffResult = await PhoneLauncher.forward(url) }
      return
    }
    if SettingsNavigator.handle(url) { return }
    if externalPhoneLinks.route(url) { return }
    guard let destination = ShellURLDestination.parse(url) else { return }
    if !isPhone { showMainSection(destination.section) }
  }
}
