import AndroidRelayCore
import SwiftUI

struct GuideSettingsSection: View {
    @ObservedObject var guides: GuidePreferences

    var body: some View {
        Section {
            Toggle(L10n.render("단계별 안내 보이기"), isOn: Binding(get: { guides.guidesOn }, set: { guides.setGuidesOn($0) }))
        } header: {
            Text(L10n.render("단계별 안내"))
        } footer: {
            Text(L10n.render("설정이 필요할 때 화면 오른쪽에 단계별 안내를 보여 줘요. ‘다시 알리지 않음’으로 숨긴 안내도 다시 켜면 보여요."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
