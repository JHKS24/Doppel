import AndroidRelayCore
import SwiftUI

struct SettingsInternetQualitySection: View {
    @ObservedObject var prefs: ProductPreferences
    var openQuality: MirrorStreamQuality? = nil

    var body: some View {
        Section(L10n.render("인터넷 화질")) {
            Picker(
                L10n.render("화면 전송"),
                selection: Binding(
                    get: { prefs.policy.mobileScreenProfile },
                    set: { prefs.setMobileScreenProfile($0) }
                )
            ) {
                ForEach(MobileScreenProfile.allCases, id: \.self) { profile in
                    Text(profile.title).tag(profile)
                }
            }.settingsPopUp()
                .settingsSearchTarget("internet-profile")
            if prefs.policy.mobileScreenProfile != .custom {
                LabeledContent(
                    L10n.render(prefs.policy.mobileScreenProfile == .automatic ? "최대 품질" : "적용값"),
                    value:
                        "\(prefs.policy.mobileScreenMaxSize) px, \(prefs.policy.mobileScreenBitRateMbps) Mbps, \(prefs.policy.mobileScreenMaxFPS) fps"
                ).help(prefs.policy.mobileScreenCodec.label)
            } else {
                Picker(
                    L10n.render("영상 해상도"),
                    selection: Binding(
                        get: { prefs.policy.mobileScreenMaxSize },
                        set: { prefs.setMobileScreenMaxSize($0) }
                    )
                ) {
                    Text(L10n.render("절약, 960 px")).tag(960)
                    Text(L10n.render("균형, 1280 px")).tag(1280)
                    Text(L10n.render("선명, 1600 px")).tag(1600)
                    Text(L10n.render("고화질, 1920 px")).tag(1920)
                }.settingsPopUp().settingsSearchTarget("internet-size")
                Picker(
                    L10n.render("데이터 상한"),
                    selection: Binding(
                        get: { prefs.policy.mobileScreenBitRateMbps },
                        set: { prefs.setMobileScreenBitRate($0) }
                    )
                ) {
                    Text("1 Mbps").tag(1)
                    Text("2 Mbps").tag(2)
                    Text("4 Mbps").tag(4)
                    Text("8 Mbps").tag(8)
                    Text("12 Mbps").tag(12)
                    Text("16 Mbps").tag(16)
                    Text("20 Mbps").tag(20)
                }.settingsPopUp().settingsSearchTarget("internet-bitrate")
                Picker(
                    L10n.render("프레임"),
                    selection: Binding(
                        get: { prefs.policy.mobileScreenMaxFPS },
                        set: { prefs.setMobileScreenMaxFPS($0) }
                    )
                ) {
                    Text("10 fps").tag(10)
                    Text("15 fps").tag(15)
                    Text("30 fps").tag(30)
                    Text("60 fps").tag(60)
                }.settingsPopUp().settingsSearchTarget("internet-fps")
                Picker(
                    L10n.render("코덱"),
                    selection: Binding(
                        get: { prefs.policy.mobileScreenCodec },
                        set: { prefs.setMobileScreenCodec($0) }
                    )
                ) {
                    ForEach(ScrcpyVideoCodec.allCases, id: \.self) { codec in
                        Text(codec.label).tag(codec)
                    }
                }.settingsPopUp().settingsSearchTarget("internet-codec")
            }
            OpenScreenQualityRows(active: openQuality)
        }
        .disabled(!prefs.canEdit)
        .help(L10n.render("화면은 열 때만 전송해요. 화질을 바꿔도 알림, 전화, 파일 연결은 유지돼요."))
    }
}
