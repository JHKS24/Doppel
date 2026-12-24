import AndroidRelayCore
import SwiftUI

enum RecentCallNotice: Equatable {
    case none, emptyList, retry, permission

    static func resolve(_ state: CallListLoadState, hasCalls: Bool, hasRows: Bool, kind: RecentGroup.Kind?) -> Self {
        guard kind?.messageDirection == nil, state != .loaded else { return .none }
        if !hasCalls && !hasRows { return .emptyList }
        if state == .failed { return .retry }
        if state == .permissionRequired { return .permission }
        return .none
    }
}

struct CallListStatus: View {
    static func waitsForPhone(_ state: CallListLoadState, connected: Bool) -> Bool {
        !connected && (state == .notRequested || state == .loading)
    }

    let state: CallListLoadState
    let contacts: Bool
    var service: ProductService? = nil
    let retry: () -> Void
    var body: some View {
        switch state {
        case _ where Self.waitsForPhone(state, connected: service?.isConnected != false):
            ContentUnavailableView(L10n.render("폰이 연결되면 가져올 수 있어요"), systemImage: "iphone.slash")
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
                if let service {
                    PhonePermissionOpenButton(service: service, permission: contacts ? .contacts : .calls)
                } else {
                    Button(L10n.render("기능 켜기")) { SettingsNavigator.open(feature: .calls) }.buttonStyle(
                        RelayActionButtonStyle(prominent: true))
                }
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
