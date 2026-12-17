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
    @State private var customText = ""
    @State private var customIssue = false

    private static let choices = [16, 32, 64, 128, 256, 512, 1_024, 2_048, 4_096]
    private static let range = ClipboardHistoryStore.payloadLimitMiBRange

    private var limit: Int { preferences.clipboardHistoryLimitMiB }
    private var options: [Int] { Self.choices.contains(limit) ? Self.choices : (Self.choices + [limit]).sorted() }

    var body: some View {
        Section {
            LabeledContent(L10n.render("선택한 기기의 기록 용량"), value: usage)
                .settingsSearchTarget("clipboard-history-storage")
            Picker(
                L10n.render("기기별 기록 상한"),
                selection: Binding(
                    get: { limit }, set: { preferences.setClipboardHistoryLimitMiB($0) })
            ) {
                ForEach(options, id: \.self) { Text("\($0) MiB").tag($0) }
            }.disabled(!preferences.isAuthority)
            LabeledContent(L10n.render("직접 입력 (MiB)")) {
                HStack(alignment: .center, spacing: RelayMetrics.Spacing.m) {
                    TextField("", text: $customText).labelsHidden().frame(width: SettingsNumberField.width).onSubmit(
                        apply
                    )
                    .accessibilityLabel(L10n.render("직접 입력 (MiB)"))
                    Button(L10n.render("적용"), action: apply).disabled(!preferences.isAuthority || customText.isEmpty)
                }
            }
            if customIssue {
                Text(L10n.render("1에서 4096 사이로 입력해 주세요")).font(.caption).foregroundStyle(RelayStatusColor.warning)
            }
        } header: {
            Text(L10n.render("기록 용량"))
        } footer: {
            Text(L10n.render("선택한 기기의 내용 용량이에요. 암호화와 관리 데이터 용량은 제외돼요. 상한을 낮춰도 기존 기록은 유지해요."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .onAppear {
            customText = String(limit)
            customIssue = false
        }
        .onChange(of: preferences.clipboardHistoryLimitMiB) { _, value in
            customText = String(value)
            customIssue = false
        }
    }

    private var usage: String {
        let limitText = "\(Int(history.payloadLimitBytes / ClipboardHistoryStore.bytesPerMiB)) MiB"
        switch history.loadState {
        case .ready:
            return "\(Self.mebibytes(history.retainedPayloadBytes)) / \(limitText)"
        case .partial:
            return L10n.render("최소") + " " + Self.mebibytes(history.retainedPayloadBytes)
        case .loading: return L10n.render("확인 중")
        case .locked: return L10n.render("기록이 잠겨 있어요")
        case .failed: return L10n.render("읽지 못했어요")
        }
    }

    private static func mebibytes(_ bytes: Int64) -> String {
        let value = Double(bytes) / Double(ClipboardHistoryStore.bytesPerMiB)
        return value < 10 && bytes > 0 ? String(format: "%.1f MiB", value) : String(format: "%.0f MiB", value)
    }

    private func apply() {
        guard let value = Int(customText.trimmingCharacters(in: .whitespaces)), Self.range.contains(value) else {
            customIssue = true
            return
        }
        customIssue = false
        preferences.setClipboardHistoryLimitMiB(value)
    }
}
