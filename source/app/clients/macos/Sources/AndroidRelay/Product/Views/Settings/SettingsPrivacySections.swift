import AndroidRelayCore
import SwiftUI

struct SettingsPrivacySections: View {
    var body: some View {
        Section {
            LabeledContent(L10n.render("개인정보 처리 안내")) {
                Button(L10n.render("열기")) { DoppelPrivacyNotice.open() }
            }.settingsSearchTarget("privacy-data")
        }
    }
}

struct DoppelPrivacyNotice: View {
    @MainActor private static var window: NSWindow?
    @MainActor static func open() {
        if window == nil {
            let panel = NSWindow(contentViewController: NSHostingController(rootView: Self().productLocalization()))
            panel.isReleasedWhenClosed = false
            panel.setContentSize(.init(width: 564, height: 570))
            panel.center()
            window = panel
            CloseCoordinator.shared.register(panel, as: .window)
        }
        window?.title = L10n.render("개인정보 처리 안내")
        window?.makeKeyAndOrderFront(nil)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxl) {
                block(
                    L10n.render("기기 연결"),
                    L10n.render("허용한 폰과 로컬 네트워크 또는 종단 간 암호화된 인터넷으로 연결합니다. 연결 키는 이 Mac과 폰에 각각 암호화해 보관합니다."))
                block(
                    L10n.render("Mac에 저장되는 항목"),
                    L10n.render(
                        "보관한 알림과 문자, 통화, 연락처, 사진과 파일 목록을 암호화해 저장합니다. 받은 문자 본문은 열어 본 대화만 저장합니다. 앱 아이콘, 사진 미리보기와 클립보드 기록도 Mac에 남습니다. Dopp 대화와 첨부는 암호화하지 않고 30일 동안 보관합니다."
                    ))
                block(
                    L10n.render("알림 규칙"),
                    L10n.render(
                        "규칙에 맞는 알림과 요약은 이 Mac에 암호화해 보관합니다. Dopp 알림의 규칙 탭에서 보관 기간을 바꾸거나 모아둔 알림을 비울 수 있습니다. 폰의 알림은 '모아둔 뒤 폰에서도 지우기'를 켠 규칙만 자동으로 지웁니다."
                    ))
                block(
                    L10n.render("보내기 전과 전송 중"),
                    L10n.render(
                        "문자 초안과 미전송 문자는 암호화해 저장합니다. 알림 답장은 전송할 때까지 보관하며, 전송에 실패한 답장은 최대 7일간 남습니다. 파일을 전송할 때는 임시 사본을 만듭니다."
                    ))
                block(
                    L10n.render("진단과 Dopp"),
                    L10n.render(
                        "진단 기록에는 전화번호, 메시지 본문, 키를 넣지 않습니다. Dopp에 질문하면 대화와 선택한 첨부 항목이 연결한 서비스로 전송됩니다. 대화 공유를 켜면 연결한 폰에서도 이전 대화와 요약을 볼 수 있습니다."
                    ))
                block(
                    L10n.render("요약과 외부 전송"),
                    L10n.render(
                        "Mac에서 요약하거나 원문을 발췌할 때는 외부 서비스를 호출하지 않습니다. 외부 요약을 선택하면 이전 대화나 규칙에 맞는 알림 일부를 해당 서비스에 보냅니다. 대화를 계속할 때는 요약도 함께 전송됩니다. 외부 서비스의 보관 정책과 요금이 적용됩니다."
                    ))
                block(
                    L10n.render("기록 삭제"),
                    L10n.render(
                        "저장 공간과 성능에서 캐시를 비우고 Dopp 기록을 지울 수 있습니다. 클립보드 기록은 클립보드의 관리 메뉴에서, API 연결은 Dopp의 API 관리에서 삭제할 수 있습니다."
                    ))
                Text(SettingsPrivacyCopy.cacheClearDetail).font(.callout).foregroundStyle(RelayStatusColor.supporting)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(RelayMetrics.Spacing.xxxl).textSelection(.enabled)
        }.frame(minWidth: 428, minHeight: 340)
    }

    private func block(_ title: String, _ content: String) -> some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
            Text(title).font(.headline)
            Text(content).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct SettingsCacheRemoval: View {
    let root: ProductRoot
    @ObservedObject private var prefs: ProductPreferences
    @ObservedObject private var service: ProductService
    @State private var confirmingCacheClear = false
    @State private var clearingCache = false
    @State private var cacheMessage = ""
    @State private var confirmingHelperErase = false
    @State private var helperMessage = ""

    init(root: ProductRoot) {
        self.root = root
        prefs = root.preferences
        service = root.service
    }

    var body: some View {
        Group {
            Section {
                LabeledContent(L10n.render("기기 데이터 캐시")) {
                    Button(L10n.render("연결 멈추고 캐시 비우기")) { confirmingCacheClear = true }
                        .fixedSize().disabled(!prefs.isAuthority || clearingCache)
                        .settingsSearchTarget("clear-cache").settingsTrailing()
                }
                if !cacheMessage.isEmpty { Text(cacheMessage).font(.caption).foregroundStyle(.secondary) }
                LabeledContent(L10n.render("Dopp 대화와 첨부")) {
                    Button(L10n.render("기록 지우기")) { confirmingHelperErase = true }
                        .disabled(!prefs.isAuthority || root.helper == nil).settingsTrailing()
                }
                if !helperMessage.isEmpty { Text(helperMessage).font(.caption).foregroundStyle(.secondary) }
                SettingsLegacyCacheRow(root: root, prefs: prefs)
            }
        }
        .confirmationDialog(
            L10n.render("연결을 멈추고 캐시를 비울까요?"), isPresented: $confirmingCacheClear, titleVisibility: .visible
        ) {
            Button(L10n.render("멈추고 비우기"), role: .destructive) {
                clearingCache = true
                Task {
                    defer { clearingCache = false }
                    do {
                        _ = try await root.clearCachedContent()
                        await StorageManagementController.shared.refresh()
                        cacheMessage = L10n.render("연결을 멈추고 캐시를 비웠어요.")
                    } catch {
                        service.report(error)
                        cacheMessage = L10n.render("캐시를 비우지 못했어요. 다시 시도해 주세요.")
                    }
                }
            }
            Button(L10n.render("취소"), role: .cancel) {}
        } message: {
            Text(SettingsPrivacyCopy.cacheClearDetail)
        }
        .confirmationDialog(
            L10n.render("Dopp 기록을 지울까요?"), isPresented: $confirmingHelperErase, titleVisibility: .visible
        ) {
            Button(L10n.render("지우기"), role: .destructive) {
                Task {
                    do {
                        try await root.doppConversation.eraseConversations()
                        await StorageManagementController.shared.refresh()
                        helperMessage = L10n.render("Dopp 기록을 지웠어요.")
                    } catch { helperMessage = L10n.render("Dopp 기록을 지우지 못했어요. 다시 시도해 주세요.") }
                }
            }
            Button(L10n.render("취소"), role: .cancel) {}
        } message: {
            Text(L10n.render("이 Mac에 저장된 Dopp 대화와 첨부를 지워요. 되돌릴 수 없어요."))
        }
    }
}
