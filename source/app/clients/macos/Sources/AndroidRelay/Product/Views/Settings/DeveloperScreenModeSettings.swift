import AndroidRelayCore
import SwiftUI

struct DeveloperScreenModeSettings: View {
    @ObservedObject var prefs: ProductPreferences

    var body: some View {
        Picker(
            L10n.render("화면 연결 방식"),
            selection: Binding(get: { prefs.developerScreenMode }, set: { prefs.setDeveloperScreenMode($0) })
        ) {
            Text(L10n.render("자동")).tag(DeveloperScreenMode.automatic)
            Text(L10n.render("무선 ADB 직결")).tag(DeveloperScreenMode.wirelessADB)
        }.settingsPopUp().disabled(!prefs.canEdit)
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
            if prefs.developerScreenMode == .wirelessADB {
                Text(L10n.render("같은 Wi-Fi의 무선 디버깅으로 연결해요. 연결할 수 없으면 이 모드에서 기다려요."))
            }
            Text(L10n.render("모드를 바꾸면 화면 연결이 다시 시작돼요."))
        }.font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
