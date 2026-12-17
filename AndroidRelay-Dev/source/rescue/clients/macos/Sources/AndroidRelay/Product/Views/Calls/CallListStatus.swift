import AndroidRelayCore
import SwiftUI

struct CallListStatus: View {
    let state: CallListLoadState
    let contacts: Bool
    let retry: () -> Void
    var body: some View {
        switch state {
        case .notRequested, .loading:
            ProgressView(contacts ? L10n.render("연락처를 불러오는 중") : L10n.render("최근 통화를 불러오는 중"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed:
            ContentUnavailableView {
                Label(
                    contacts ? L10n.render("연락처를 불러오지 못했어요") : L10n.render("최근 통화를 불러오지 못했어요"),
                    systemImage: "exclamationmark.circle")
            } actions: {
                Button(L10n.render("다시 시도"), action: retry)
            }
        case .permissionRequired:
            ContentUnavailableView {
                Label(
                    contacts ? L10n.render("연락처 권한을 허용해 주세요") : L10n.render("통화 기록 권한을 허용해 주세요"),
                    systemImage: contacts ? "person.crop.circle" : "phone")
            } actions: {
                Button(L10n.render("기능 켜기")) { SettingsNavigator.open(feature: .calls) }
            }
        case .loaded: EmptyView()
        }
    }
}

struct CallListRetry: View {
    let contacts: Bool
    let retry: () -> Void
    var body: some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            Text(contacts ? L10n.render("연락처를 불러오지 못했어요") : L10n.render("최근 통화를 불러오지 못했어요"))
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button(L10n.render("다시 시도"), action: retry)
        }.padding(RelayMetrics.Spacing.l)
    }
}
