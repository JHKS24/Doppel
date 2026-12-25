import AndroidRelayCore
import SwiftUI

struct DoppSharingControl: View {
    let root: ProductRoot
    @ObservedObject private var link: DoppConversationLink
    @ObservedObject private var service: ProductService
    @ObservedObject private var settings = HelperScreenModel.shared
    @ObservedObject private var accounts = AIConnections.shared
    @State private var target: String?

    init(root: ProductRoot) {
        self.root = root
        link = root.doppConversation
        service = root.service
    }

    var body: some View {
        Toggle(
            L10n.render("Mac에서 하던 대화를 폰에서도 보기"),
            isOn: Binding(
                get: { link.device != nil },
                set: { on in
                    if on { target = service.mainDeviceID } else { link.share(with: nil) }
                })
        )
        .settingsSwitch()
        .disabled(link.device == nil && service.mainDeviceID == nil)
        .confirmationDialog(
            L10n.render("연결한 폰에서 지금 대화를 열까요?"),
            isPresented: Binding(get: { target != nil }, set: { if !$0 { target = nil } }),
            titleVisibility: .visible, presenting: target
        ) { target in
            Button(L10n.render("대화 공유")) {
                if link.share(confirmed: target, current: service.mainDeviceID), accounts.selected == nil,
                    root.helper?.invocation == nil
                {
                    settings.opened(from: .settings)
                }
            }
            Button(L10n.render("취소"), role: .cancel) {}
        } message: { _ in
            if accounts.selected == nil {
                Text(
                    L10n.render(
                        "폰에서 질문과 답변이 보입니다. 폰에서 보낸 질문에도 Mac의 Dopp 권한(\(link.modeName))이 적용됩니다. 새 대화를 열면 공유가 끝납니다."))
            } else {
                Text(L10n.render("폰에 대화 요약과 최근 문답을 표시합니다. 새 대화를 열거나 API 연결을 바꾸면 공유가 끝납니다."))
            }
        }
        .onChange(of: service.mainDeviceID) { target = nil }
    }
}
