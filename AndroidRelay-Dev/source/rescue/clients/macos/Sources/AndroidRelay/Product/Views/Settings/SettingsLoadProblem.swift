import AndroidRelayCore
import SwiftUI

struct SettingsLoadProblemNotice: View {
    @ObservedObject var prefs: ProductPreferences
    let reset: () -> Void
    @State private var confirming = false

    var body: some View {
        if prefs.loadState == .invalid {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: RelayMetrics.Spacing.l) {
                    message
                    Spacer(minLength: RelayMetrics.Spacing.m)
                    action
                }
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
                    message
                    action
                }
            }
            .padding(.horizontal, RelayMetrics.Spacing.xxxl).padding(.vertical, RelayMetrics.Spacing.l)
            .background(.regularMaterial)
            .confirmationDialog(L10n.render("설정을 초기화할까요?"), isPresented: $confirming, titleVisibility: .visible) {
                Button(L10n.render("설정 초기화"), role: .destructive, action: reset)
                Button(L10n.render("취소"), role: .cancel) {}
            } message: {
                Text(L10n.render("모든 설정을 기본값으로 되돌려요. 읽지 못한 원래 설정은 따로 보관해요."))
            }
        }
    }

    private var message: some View {
        HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.m) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(RelayStatusColor.warning).accessibilityHidden(
                true)
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                Text(L10n.render("설정을 읽지 못했어요")).font(.callout.weight(.semibold))
                Text(L10n.render("저장된 설정은 그대로 보관했어요. 초기화하기 전까지는 설정을 바꿀 수 없고 폰 연결도 멈춰 있어요."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var action: some View {
        Button(L10n.render("설정 초기화")) { confirming = true }
            .disabled(!prefs.isAuthority)
            .fixedSize()
    }
}
