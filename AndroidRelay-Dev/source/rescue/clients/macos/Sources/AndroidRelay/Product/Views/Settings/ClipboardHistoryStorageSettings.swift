import AndroidRelayCore
import SwiftUI

struct ClipboardHistoryStorageSettings: View {
    @ObservedObject var root: ProductRoot

    var body: some View {
        ClipboardHistoryStorageSection(preferences: root.preferences, history: root.clipboardHistory)
            .id(ObjectIdentifier(root.clipboardHistory))
    }
}

private struct ClipboardHistoryStorageSection: View {
    @ObservedObject var preferences: ProductPreferences
    @ObservedObject var history: ClipboardHistoryStore
    private static let choices = [16, 32, 64, 128, 256, 512, 1_024, 2_048, 4_096]

    var body: some View {
        Section {
            Picker(
                L10n.render("보관 개수"),
                selection: Binding(
                    get: { ClipboardRetentionChoices.normalized(preferences.policy.clipboardHistoryLimit) },
                    set: { preferences.setClipboardHistoryLimit($0) })
            ) {
                ForEach(
                    SettingsControlChoices.clipboardRetention(including: preferences.policy.clipboardHistoryLimit),
                    id: \.self
                ) {
                    Text(ClipboardRetentionLabel.title($0)).tag($0)
                }
            }.settingsPopUp().disabled(!preferences.canEdit).settingsSearchTarget("clipboard-history")
            LabeledContent(L10n.render("선택한 기기의 기록 용량"), value: usage)
            SettingsStorageLimitPicker(
                title: L10n.render("기기별 기록 상한"), limit: preferences.clipboardHistoryLimitMiB,
                choices: Self.choices, range: ClipboardHistoryStore.payloadLimitMiBRange,
                rangeMessage: L10n.render("1에서 4096 사이로 입력해 주세요"), setLimit: preferences.setClipboardHistoryLimitMiB
            )
            .disabled(!preferences.canEdit)
            .settingsSearchTarget("clipboard-history-storage")
        } header: {
            Text(L10n.render("기록 보관"))
        } footer: {
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                Text(L10n.render("고정 항목을 포함해 최대 50개까지 보관해요"))
                Text(L10n.render("선택한 기기의 내용 용량이에요. 암호화와 관리 데이터 용량은 제외돼요. 상한을 낮춰도 기존 기록은 유지해요."))
            }.font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var usage: String {
        let limitText = StorageSizeFormat.limit(Int(history.payloadLimitBytes / ClipboardHistoryStore.bytesPerMiB))
        switch history.loadState {
        case .ready:
            return "\(Self.mebibytes(history.retainedPayloadBytes)) / \(limitText)"
        case .partial:
            return L10n.render("최소 \(Self.mebibytes(history.retainedPayloadBytes))")
        case .loading: return L10n.render("확인 중")
        case .locked: return L10n.render("기록이 잠겨 있어요")
        case .failed: return L10n.render("읽지 못했어요")
        }
    }

    private static func mebibytes(_ bytes: Int64) -> String {
        let value = Double(bytes) / Double(ClipboardHistoryStore.bytesPerMiB)
        return value < 10 && bytes > 0 ? String(format: "%.1f MB", value) : String(format: "%.0f MB", value)
    }
}
