import AndroidRelayCore
import SwiftUI

extension ScreenProtectionStatusPresentation {
    @MainActor static func displayed(
        _ protection: ScreenProtectionController, internet: Bool,
        hasSettingsTarget: Bool
    ) -> Self? {
        let status = resolve(protection, internet: internet, hasSettingsTarget: hasSettingsTarget)
        guard
            protection.hasOwners || status.tone != .idle || status.dismissesStartFailure || status.needsPhoneUpdate
                || protection.needsMacPermission
                || ScreenProtectionPresentation.release(protection.releaseAction) != nil
        else { return nil }
        return status
    }
}

struct ScreenProtectionStatus: View {
    @ObservedObject var protection: ScreenProtectionController
    var compact = false
    var internet = false
    var openSettings: (() -> Void)? = nil
    var openUpdate: (() -> Void)? = nil
    var body: some View {
        if let status = ScreenProtectionStatusPresentation.displayed(
            protection, internet: internet,
            hasSettingsTarget: openSettings != nil)
        {
            let release =
                protection.phase == .preparing || protection.phase == .protected
                ? nil : ScreenProtectionPresentation.release(protection.releaseAction)
            VStack(alignment: .leading, spacing: compact ? RelayMetrics.Spacing.xs : RelayMetrics.Spacing.m) {
                HStack {
                    Label(status.title, systemImage: status.tone == .protected ? "lock.shield" : "iphone")
                    if compact { Spacer() }
                    if status.tone == .progress {
                        ProgressView().controlSize(.small).accessibilityLabel(status.title)
                    }
                }.foregroundStyle(.secondary)
                if let detail = status.detail {
                    Text(detail).font(compact ? .caption : .callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let release {
                    Label(release.text, systemImage: releaseSymbol(release.kind))
                        .font(compact ? .caption : .callout)
                        .foregroundStyle(release.kind == .problem ? RelayStatusColor.warning : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ViewThatFits(in: .horizontal) {
                    HStack {
                        Spacer(minLength: 0)
                        actions(status)
                    }
                    VStack(alignment: .trailing, spacing: RelayMetrics.Spacing.m) { actions(status) }
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }.controlSize(compact ? .small : .regular)
                if let hint = status.settingsHint {
                    Text(hint).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }.accessibilityElement(children: .contain)
        }
    }
    var offersCover: Bool {
        protection.hasOwners && protection.phase != .protected && protection.phase != .restoring
            && (protection.phase != .preparing || protection.openingFailure != nil)
    }
    @ViewBuilder private func actions(_ status: ScreenProtectionStatusPresentation) -> some View {
        if protection.needsMacPermission {
            Button(L10n.render("Mac 권한 확인")) { protection.allowMirrorVerification() }
                .help(L10n.render("Mac의 실제 폰 화면 창에 검은 가림 화면이 보이지 않는지 잠시 확인해요. 화면 파일은 저장하지 않아요."))
        }
        if status.needsPhoneUpdate {
            if let openUpdate { Button(L10n.render("업데이트 설정 열기")) { openUpdate() } }
        } else if protection.phase == .protected {
            Button(L10n.render("가리기 해제")) { protection.releaseForLocalUse() }
        } else {
            if offersCover {
                Button(L10n.render("폰 화면 가리기")) { protection.requestForSession() }
            }
            if protection.canCancelProtection {
                Button(L10n.render("가리기 취소")) { protection.releaseForLocalUse() }
            }
        }
        if status.dismissesStartFailure {
            Button(L10n.render("닫기")) { protection.dismissRemoteStartFailure() }
        }
        if status.opensPhoneSettings, let openSettings {
            Button(L10n.render("폰에서 화면 보호 설정 열기"), action: openSettings)
        }
    }
    private func releaseSymbol(_ kind: ScreenProtectionPresentation.ReleaseLine.Kind) -> String {
        switch kind {
        case .pending: "clock"
        case .confirmed: "checkmark"
        case .problem: "exclamationmark.triangle"
        }
    }
}
