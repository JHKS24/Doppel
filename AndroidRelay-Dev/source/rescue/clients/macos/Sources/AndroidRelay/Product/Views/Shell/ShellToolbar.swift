import AndroidRelayCore
import SwiftUI

public struct ShellToolbar: ToolbarContent {
  private let root: ProductRoot
  public init(root: ProductRoot) { self.root = root }
  public var body: some ToolbarContent {
    ToolbarItem(placement: .primaryAction) { ShellScreenButton(root: root) }.productToolbarBackground()
    ToolbarItem(placement: .primaryAction) { HelperOpenButton(root: root, origin: .mainWindow) }
  }
}

public struct ShellScreenButton: View {
  private let root: ProductRoot
  @ObservedObject private var mirror: MirroringController
  @ObservedObject private var service: ProductService
  @ObservedObject private var pairings: PairedDeviceStore
  public init(root: ProductRoot) {
    self.root = root; mirror = root.mirror; service = root.service; pairings = root.pairings
  }
  private var connectAction: PhoneConnectAction? {
    service.isConnected ? nil : PhoneConnectAction.resolve(paired: pairings.hasSavedDevice, phase: service.phase)
  }
  private var requested: Bool { mirror.wantsScreen || mirror.state.isActive }
  private var presentation: ShellScreenPresentation {
    ShellScreenPresentation(requested: requested,
      status: MirrorSessionSummary.resolve(state: mirror.state, wantsScreen: mirror.wantsScreen),
      connectAction: connectAction)
  }
  private var title: String { presentation.primaryTitle }
  public var body: some View {
    HStack(spacing: RelayMetrics.Spacing.xxs) {
      Button {
        root.showPhoneScreen()
      } label: {
        Label(title, systemImage: "iphone")
      }
      .buttonStyle(.borderedProminent)
      .disabled(!presentation.isEnabled)
      .help(presentation.primaryHelp)
      .accessibilityLabel(title)
      .accessibilityValue(presentation.status?.text ?? "")
      if requested {
        Menu {
          Button(L10n.render("닫기")) { Task { await root.toggleScreen() } }
        } label: { Image(systemName: "chevron.down") }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help(L10n.render("폰 화면 동작"))
        .accessibilityLabel(L10n.render("폰 화면 동작"))
      }
    }
  }
}
