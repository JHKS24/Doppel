import AndroidRelayCore
import SwiftUI

struct SettingsPrivacySections: View {
  let root: ProductRoot
  @ObservedObject private var prefs: ProductPreferences
  @ObservedObject private var service: ProductService
  @State private var confirmingCacheClear = false
  @State private var cacheMessage = ""

  init(root: ProductRoot) {
    self.root = root
    prefs = root.preferences
    service = root.service
  }

  var body: some View {
    Group {
      Section {
        Text(L10n.render("허용한 폰하고만 연결해요. 이 앱은 내 Mac에 직접 설치해 써요."))
          .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          .settingsSearchTarget("privacy-data")
        Button(L10n.render("연결 멈추고 캐시 비우기")) { confirmingCacheClear = true }
          .disabled(!prefs.isAuthority).settingsSearchTarget("clear-cache").settingsTrailing()
        if !cacheMessage.isEmpty { Text(cacheMessage).font(.caption).foregroundStyle(.secondary) }
        SettingsLegacyCacheRow(root: root, prefs: prefs)
      } header: {
        Text(L10n.render("개인정보 보호"))
      } footer: {
        Text(SettingsPrivacyCopy.storage).font(.caption).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .confirmationDialog(L10n.render("연결을 멈추고 캐시를 비울까요?"), isPresented: $confirmingCacheClear, titleVisibility: .visible) {
      Button(L10n.render("멈추고 비우기"), role: .destructive) {
        Task {
          do {
            _ = try await root.clearCachedContent()
            cacheMessage = L10n.render("연결을 멈추고 캐시를 비웠어요.")
          } catch { service.report(error); cacheMessage = L10n.render("캐시를 비우지 못했어요. 다시 시도해 주세요.") }
        }
      }
    } message: {
      Text(SettingsPrivacyCopy.cacheClearDetail)
    }
  }
}
