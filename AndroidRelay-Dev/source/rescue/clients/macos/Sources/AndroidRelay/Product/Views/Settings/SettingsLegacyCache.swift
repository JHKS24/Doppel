import AndroidRelayCore
import SwiftUI

enum LegacyCachePresentation: Equatable {
    case hidden
    case deletable(size: String)
    case note(String)

    @MainActor init(state: LocalPrivacyStore.LegacyState?) {
        switch state {
        case nil, .absent?: self = .hidden
        case .confirmationRequired(let bytes)?: self = .deletable(size: RelayFormat.byteCount(Int64(bytes)))
        case .unsupported?: self = .note(L10n.render("이전 버전의 캐시 위치에 일반 파일이 아닌 항목이 있어 삭제하지 않아요."))
        case .failed?: self = .note(L10n.render("이전 버전의 캐시를 확인하지 못했어요."))
        }
    }

    static func outcome(deleted: Bool?) -> String {
        switch deleted {
        case true?: L10n.render("이전 버전의 캐시를 지웠어요.")
        case false?: L10n.render("이전 버전의 캐시가 이미 없어요.")
        case nil: L10n.render("지우지 못했어요. 다시 시도해 주세요.")
        }
    }
}

struct SettingsLegacyCacheRow: View {
    let root: ProductRoot
    @ObservedObject var prefs: ProductPreferences
    @State private var state: LocalPrivacyStore.LegacyState?
    @State private var confirming = false
    @State private var deleting = false
    @State private var outcome: String?

    var body: some View {
        Group {
            switch LegacyCachePresentation(state: state) {
            case .hidden: EmptyView()
            case .deletable(let size):
                SettingsAdaptiveRow {
                    SettingsExplanation(
                        title: L10n.render("이전 버전의 캐시"),
                        detail: L10n.render("이전 버전이 남긴 캐시 파일(\(size))이 있어요. 내용은 열어 보지 않아요."))
                } trailing: {
                    Button(L10n.render("완전히 지우기"), role: .destructive) { confirming = true }
                        .disabled(deleting || !prefs.isAuthority)
                }
            case .note(let text):
                Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let outcome { Text(outcome).font(.caption).foregroundStyle(.secondary) }
        }
        .task { await reload() }
        .confirmationDialog(L10n.render("이전 버전의 캐시를 완전히 지울까요?"), isPresented: $confirming, titleVisibility: .visible) {
            Button(L10n.render("완전히 지우기"), role: .destructive) { delete() }
            Button(L10n.render("취소"), role: .cancel) {}
        } message: {
            Text(L10n.render("연결을 멈추고 캐시를 비운 뒤, 이전 버전의 캐시 파일을 휴지통을 거치지 않고 완전히 지워요. 되돌릴 수 없어요."))
        }
    }

    private func reload() async {
        state = await Task.detached(priority: .utility) { LocalPrivacyStore.legacyState() }.value
    }

    private func delete() {
        deleting = true
        Task {
            defer { deleting = false }
            do {
                outcome = LegacyCachePresentation.outcome(
                    deleted: try await root.clearCachedContent(legacyDeletionConfirmed: true))
            } catch { outcome = LegacyCachePresentation.outcome(deleted: nil) }
            await reload()
            await StorageManagementController.shared.refresh()
        }
    }
}
