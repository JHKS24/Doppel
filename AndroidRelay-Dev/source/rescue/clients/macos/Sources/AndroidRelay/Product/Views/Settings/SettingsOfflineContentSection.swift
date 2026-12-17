import AndroidRelayCore
import SwiftUI

struct SettingsOfflineContentSection: View {
    let root: ProductRoot
    @ObservedObject private var prefs: ProductPreferences
    @ObservedObject private var service: ProductService
    @ObservedObject private var root_: ProductRoot

    init(root: ProductRoot) {
        self.root = root
        prefs = root.preferences
        service = root.service
        root_ = root
    }

    private var canUpdateNow: Bool { service.isConnected && !root_.isUpdatingOfflineContent }

    var body: some View {
        Section(L10n.render("콘텐츠 내려받기")) {
            Toggle(
                L10n.render("자동으로 내려받기"),
                isOn: Binding(
                    get: { root.preferences.policy.automaticContentSync }, set: { root.setAutomaticContentSync($0) })
            )
            .disabled(!prefs.isAuthority)
            Toggle(
                L10n.render("모바일 데이터에서도 받기"),
                isOn: Binding(
                    get: { root.preferences.policy.allowCellularContentSync },
                    set: { root.setAllowCellularContentSync($0) })
            )
            .disabled(!prefs.isAuthority || !prefs.policy.automaticContentSync)
            Toggle(
                L10n.render("핫스팟과 데이터 제한 Wi-Fi에서도 받기"),
                isOn: Binding(
                    get: { root.preferences.policy.allowMeteredContentSync },
                    set: { root.setAllowMeteredContentSync($0) })
            )
            .disabled(!prefs.isAuthority || !prefs.policy.automaticContentSync)
            Text(L10n.render("목록과 미리보기를 저장해요. 문자 본문은 열어 본 대화만, 사진과 파일 원본은 직접 받을 때만 저장해요."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !root_.contentSyncSettingsStatus.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.s) {
                    Text(verbatim: root_.contentSyncSettingsStatus)
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if root_.contentSyncSettingsState == .failed || root_.contentSyncSettingsState == .retrying {
                        Button(L10n.render("다시 시도")) { root.contentSyncSettings.retry() }.buttonStyle(.link).font(
                            .caption)
                    }
                }
            }
            SettingsAdaptiveRow {
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                    if !root_.offlineContentStatus.isEmpty { Text(root_.offlineContentStatus) }
                    if let date = root_.lastOfflineUpdate {
                        Text(L10n.render("마지막 업데이트 \(date.formatted(date: .abbreviated, time: .shortened))"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            } trailing: {
                HStack(spacing: RelayMetrics.Spacing.m) {
                    if root_.isUpdatingOfflineContent { ProgressView().controlSize(.small) }
                    Button(L10n.render("지금 업데이트")) { Task { await root.updateOfflineContentNow() } }
                        .disabled(!canUpdateNow)
                }
            }
        }
        .settingsSearchTarget("offline-content")
    }
}

struct SettingsPhoneDataSection: View {
    @ObservedObject var service: ProductService

    var body: some View {
        Section(L10n.render("폰 앱 데이터")) {
            if let usage = service.status?.cellularUsageToday, usage.bytes >= 0 {
                LabeledContent(L10n.render("오늘 쓴 모바일 데이터"), value: RelayFormat.byteCount(usage.bytes))
                LabeledContent(
                    L10n.render("집계 시각"),
                    value: RelayFormat.time(Date(timeIntervalSince1970: Double(usage.measuredAtMilliseconds) / 1000)))
            } else {
                Text(L10n.render("사용량 정보 없음"))
            }
        }.settingsSearchTarget("phone-data")
    }
}
