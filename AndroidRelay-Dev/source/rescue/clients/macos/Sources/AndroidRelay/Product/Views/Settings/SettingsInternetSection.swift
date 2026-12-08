import AndroidRelayCore
import SwiftUI

@MainActor final class TunnelSwitchModel: ObservableObject {
  @Published private(set) var state: RelayHostInstallation.TunnelSwitch?
  @Published private(set) var pending: Bool?
  @Published private(set) var failure: String?
  @Published private(set) var checked = false
  private let installation: RelayHostInstallation
  private let changed: @MainActor () -> Void

  init(installation: RelayHostInstallation = .current, changed: @escaping @MainActor () -> Void = {}) {
    self.installation = installation; self.changed = changed
  }

  func refresh() async {
    let installation = installation
    state = try? await installation.tunnelSwitch()
    checked = true
  }

  func set(on: Bool) {
    guard pending == nil, state != nil, state != .notInstalled else { return }
    pending = on; failure = nil
    let installation = installation
    Task {
      let done = (try? await installation.setTunnel(on: on)) == true
      await refresh()
      pending = nil
      if !done {
        failure = on ? L10n.render("터널을 켜지 못했어요. 터널 설정 안내에서 상태를 확인해 주세요.")
          : L10n.render("터널을 끄지 못했어요. 다시 시도해 주세요.")
      }
      changed()
    }
  }

  var isOn: Bool { pending ?? (state == .on) }
  var canSwitch: Bool { pending == nil && state != nil && state != .notInstalled }

  var detail: String {
    if let pending { return pending ? L10n.render("켜는 중") : L10n.render("끄는 중") }
    guard checked else { return L10n.render("확인 중") }
    return switch state {
    case .on: L10n.render("켜져 있어요. 폰이 다른 네트워크에 있어도 이 Mac에 연결할 수 있어요.")
    case .off: L10n.render("꺼 두었어요. 폰이 다른 네트워크에 있으면 이 Mac에 연결할 수 없어요.")
    case .stopped: L10n.render("실행 중이 아니에요. 켜면 다시 시작해요.")
    case .notInstalled: L10n.render("이 Mac에 터널이 설치되어 있지 않아요. 터널 설정 안내를 따라 설치할 수 있어요.")
    case nil: L10n.render("터널 상태를 확인하지 못했어요.")
    }
  }
}

struct SettingsInternetSection: View {
  let root: ProductRoot
  @ObservedObject private var prefs: ProductPreferences
  @ObservedObject private var mobile: MobileDataController
  @ObservedObject private var service: ProductService
  @StateObject private var tunnel: TunnelSwitchModel

  init(root: ProductRoot) {
    self.root = root
    prefs = root.preferences
    mobile = root.mobileData
    service = root.service
    _tunnel = StateObject(wrappedValue: TunnelSwitchModel(changed: { [weak root] in
      Task { @MainActor in await root?.tunnelGuide.source.refresh() }
    }))
  }

  var body: some View {
    Section {
      if !root.isPhone {
        Toggle(isOn: Binding(get: { tunnel.isOn }, set: { tunnel.set(on: $0) })) {
          VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
            Text(L10n.render("Cloudflare 터널"))
            Text(tunnel.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          }
        }
        .disabled(!prefs.isAuthority || !tunnel.canSwitch)
        .settingsSearchTarget("internet-tunnel")
        if let failure = tunnel.failure {
          Text(failure).font(.caption).foregroundStyle(RelayStatusColor.warning).fixedSize(horizontal: false, vertical: true)
        }
        HStack {
          Spacer(minLength: 0)
          Button(L10n.render("터널 설정 안내 열기")) { root.tunnelGuide.openManually() }
        }
      }
      LabeledContent(L10n.render("연결 상태"), value: mobile.internetConnectionSuspended
        ? L10n.render("쉬는 중, Mac이 폰 핫스팟에 연결됨") : mobile.state.label)
      if mobile.phoneUpdateRequired { Text(L10n.render("폰 앱을 업데이트해 주세요. 현재 인터넷 연결은 이전 프로토콜을 써요.")) }
      RelayEnrollmentNotice(mobile: mobile, enrollment: root.isPhone ? nil : root.relayEnrollment, showsReady: true)
      SettingsConnectionButton(service: service).disabled(mobile.isBusy && !mobile.isReceivingClipboard)
    } header: {
      Text(L10n.render("인터넷 연결"))
    } footer: {
      if !root.isPhone {
        Text(L10n.render("폰이 밖에 있을 때 이 터널로 연결해요. 꺼도 USB, 같은 Wi-Fi, 폰 핫스팟 연결은 그대로예요."))
          .font(.caption).foregroundStyle(.secondary)
      }
    }
    .task { if !root.isPhone { await tunnel.refresh() } }
  }
}
