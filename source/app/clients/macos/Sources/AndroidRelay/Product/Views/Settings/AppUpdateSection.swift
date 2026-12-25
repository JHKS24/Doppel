import AndroidRelayCore
import SwiftUI

struct AppUpdateSection: View {
    let root: ProductRoot
    @ObservedObject var update: AppUpdateController

    var body: some View {
        Section(L10n.render("앱 정보와 업데이트")) {
            LabeledContent(L10n.render("Mac 앱 버전")) {
                HStack {
                    Text(MacAppVersion.display)
                    Link(
                        L10n.render("변경점"),
                        destination: AppUpdateController.notesURL(AppUpdateController.current?.name ?? "")
                    ).buttonStyle(RelayActionButtonStyle())
                }
            }.textSelection(.enabled).settingsSearchTarget("app-version")
            Picker(L10n.render("업데이트 채널"), selection: $update.channel) {
                Text(L10n.render("안정")).tag(AppUpdateChannel.stable)
                Text(L10n.render("최신")).tag(AppUpdateChannel.latest)
            }.settingsPopUp().settingsSearchTarget("update-channel")
            Picker(L10n.render("업데이트 방식"), selection: $update.automatic) {
                Text(L10n.render("묻고 업데이트")).tag(false)
                Text(L10n.render("자동으로 업데이트")).tag(true)
            }.settingsPopUp().settingsSearchTarget("update-automatic")
            SettingsAdaptiveRow {
                SettingsExplanation(title: L10n.render("Mac 앱 업데이트"), detail: status + "\n" + updateDetail)
            } trailing: {
                switch update.state {
                case .ready:
                    Button(AppUpdateController.actionTitle) { update.update() }
                case .available(let version):
                    HStack {
                        Link(L10n.render("변경점"), destination: AppUpdateController.notesURL(version)).buttonStyle(
                            RelayActionButtonStyle())
                        Button(AppUpdateController.actionTitle) { update.update() }
                    }
                default:
                    Button(L10n.render("업데이트 확인")) { update.checkNow() }.disabled(busy)
                }
            }.settingsSearchTarget("mac-update")
            CompanionUpdateSection(root: root)
        }
    }

    private var updateDetail: String {
        let channel =
            update.channel == .stable
            ? L10n.render("안정은 충분히 써 본 버전만 받아요.")
            : L10n.render("최신은 새 기능을 먼저 받아요. 아직 덜 다듬어졌을 수 있어요.")
        let schedule =
            update.automatic
            ? L10n.render("하루에 한 번 확인해 미리 받아 둬요. 버튼을 누르거나 앱을 끄면 설치돼요.")
            : L10n.render("하루에 한 번 확인하고, 새 버전이 있으면 업데이트할지 물어봐요.")
        return channel + " " + schedule
    }

    private var busy: Bool {
        switch update.state {
        case .checking, .downloading: true
        default: false
        }
    }

    private var status: String {
        switch update.state {
        case .idle:
            update.lastCheckedAt.map { L10n.render("마지막 확인 \(RelayFormat.dayAndTime($0))") }
                ?? L10n.render("아직 확인하지 않았어요")
        case .checking: L10n.render("확인하는 중")
        case .upToDate: L10n.render("최신 버전이에요")
        case .available(let version): L10n.render("\(version)이 나왔어요")
        case .downloading(let fraction): L10n.render("받는 중 \(Int(fraction * 100))%")
        case .ready(let version): L10n.render("\(version)을 받았어요. 다시 시작하면 설치돼요")
        case .failed(let failure): failure.message
        }
    }
}
