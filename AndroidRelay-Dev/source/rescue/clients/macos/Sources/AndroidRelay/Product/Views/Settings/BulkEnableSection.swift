import AndroidRelayCore
import SwiftUI

struct BulkEnableSection: View {
    @ObservedObject private var model: BulkEnableModel

    init(hub: RelayUIControlsHub) { model = hub.bulk }

    var body: some View {
        Section(L10n.render("모든 기능 켜기")) {
            Button(model.running ? L10n.render("켜는 중") : L10n.render("모든 기능 켜기")) { Task { await model.enableAll() } }
                .disabled(model.running || !model.hasFeatures).settingsTrailing()
            if !model.hasFeatures {
                Text(L10n.render("한 번에 켤 수 있는 기능이 아직 연결되지 않았어요.")).font(.caption).foregroundStyle(.secondary)
            }
            if let summary = model.summary {
                Text(Self.headline(summary)).font(.callout.weight(.semibold))
                ForEach(summary.results, id: \.featureID) { result in
                    LabeledContent(result.title) {
                        Text(RelayControlPresentation.message(result.outcome)).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }.settingsSearchTarget("bulk-enable")
    }

    private static func headline(_ summary: BulkEnableSummary) -> String {
        L10n.render(
            "켜짐 \(summary.enabled.count), 대기 \(summary.pending.count), 막힘 \(summary.blocked.count), 권한 필요 \(summary.permissionRequired.count)"
        )
    }
}
