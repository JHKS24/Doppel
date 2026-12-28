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

    private var automatic: Bool {
        root.contentSyncSettings.displayedValue(.automaticContentSync, fallback: prefs.policy.automaticContentSync)
    }

    private var canUpdateNow: Bool { service.isConnected && !root_.isUpdatingOfflineContent }

    var body: some View {
        Section(L10n.render("콘텐츠 내려받기")) {
            Toggle(
                L10n.render("자동으로 내려받기"),
                isOn: Binding(
                    get: { automatic }, set: { root.setAutomaticContentSync($0) })
            )
            .disabled(!prefs.canEdit)
            Toggle(
                L10n.render("모바일 데이터에서도 받기"),
                isOn: Binding(
                    get: {
                        root.contentSyncSettings.displayedValue(
                            .allowCellularContentSync, fallback: prefs.policy.allowCellularContentSync)
                    },
                    set: { root.setAllowCellularContentSync($0) })
            )
            .disabled(!prefs.canEdit || !automatic)
            Toggle(
                L10n.render("핫스팟과 데이터 제한 Wi-Fi에서도 받기"),
                isOn: Binding(
                    get: {
                        root.contentSyncSettings.displayedValue(
                            .allowMeteredContentSync, fallback: prefs.policy.allowMeteredContentSync)
                    },
                    set: { root.setAllowMeteredContentSync($0) })
            )
            .disabled(!prefs.canEdit || !automatic)
            if !root_.contentSyncSettingsStatus.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.xs) {
                    Text(verbatim: root_.contentSyncSettingsStatus)
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if root_.contentSyncSettingsState == .failed || root_.contentSyncSettingsState == .retrying {
                        Button(L10n.render("다시 시도")) { root.contentSyncSettings.retry() }.buttonStyle(
                            RelayActionButtonStyle())
                    }
                }
            }
            SettingsAdaptiveRow {
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                    Text(L10n.render("목록과 미리보기를 저장해요. 문자 본문은 열어 본 대화만, 사진과 파일 원본은 직접 받을 때만 저장해요."))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if !root_.offlineContentStatus.isEmpty { Text(root_.offlineContentStatus) }
                    if let date = root_.lastOfflineUpdate {
                        Text(L10n.render("마지막 업데이트 \(RelayFormat.dayAndTime(date))"))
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
            TimelineView(.periodic(from: .now, by: 60)) { tick in
                if let usage = service.status?.cellularUsageToday, usage.bytes >= 0,
                    let measured = Self.measuredToday(usage.measuredAtMilliseconds, now: tick.date)
                {
                    LabeledContent(L10n.render("오늘 쓴 모바일 데이터"), value: RelayFormat.byteCount(usage.bytes))
                    LabeledContent(L10n.render("집계 시각"), value: RelayFormat.time(measured))
                } else {
                    Text(L10n.render("사용량 정보 없음")).foregroundStyle(.secondary).frame(
                        minHeight: RelayMetrics.Size.compactRow)
                }
            }
        }.settingsSearchTarget("phone-data")
    }

    static func measuredToday(_ milliseconds: Int64, now: Date) -> Date? {
        let measured = Date(timeIntervalSince1970: Double(milliseconds) / 1000)
        return Calendar.current.isDate(measured, inSameDayAs: now) ? measured : nil
    }
}
