import AndroidRelayCore
import SwiftUI

enum ApplicationTrafficPresentation {
    static func displayedValues(_ snapshot: ApplicationTrafficSnapshot?) -> [String] {
        [
            volume(snapshot?.totals?.sentBytes), volume(snapshot?.totals?.receivedBytes),
            rate(snapshot?.sentBytesPerSecond), rate(snapshot?.receivedBytesPerSecond),
        ]
            + (snapshot?.rows ?? []).flatMap { row in
                [
                    row.ownerID.uuidString, route(row.route), volume(row.totals?.sentBytes),
                    volume(row.totals?.receivedBytes),
                    rate(row.sentBytesPerSecond), rate(row.receivedBytesPerSecond),
                ]
            }
    }
    static func volume(_ bytes: UInt64?) -> String {
        bytes.map { String(format: "%.2f MB", Double($0) / 1_000_000) } ?? "--"
    }
    static func rate(_ bytesPerSecond: Double?) -> String {
        guard let value = bytesPerSecond, value.isFinite, value >= 0 else { return "--" }
        return String(format: "%.2f Mbps", value * 8 / 1_000_000)
    }
    static func route(_ route: ApplicationTrafficRoute) -> String {
        switch route {
        case .adbLocal: "ADB"
        case .nativeLAN: "LAN"
        case .webSocket: L10n.render("릴레이")
        case .nativePeer: "UDP"
        case .googleVideo: "WebRTC"
        }
    }
}

struct ApplicationTrafficSection: View {
    @ObservedObject private var monitor = ResourceMonitorController.shared
    var body: some View {
        Section {
            Toggle(
                L10n.render("송수신량과 속도 표시"),
                isOn: Binding(
                    get: { monitor.trafficEnabled }, set: { monitor.setTrafficEnabled($0) })
            )
            .settingsSearchTarget("application-traffic")
            if monitor.trafficEnabled {
                Grid(alignment: .leading, horizontalSpacing: RelayMetrics.Spacing.xl) {
                    GridRow {
                        Text("")
                        Text(L10n.render("연결 누적"))
                        Text(L10n.render("현재 속도"))
                    }.font(.caption).foregroundStyle(.secondary)
                    GridRow {
                        Text(L10n.render("송신"))
                        Text(ApplicationTrafficPresentation.volume(monitor.trafficSnapshot?.totals?.sentBytes))
                        Text(ApplicationTrafficPresentation.rate(monitor.trafficSnapshot?.sentBytesPerSecond))
                    }
                    GridRow {
                        Text(L10n.render("수신"))
                        Text(ApplicationTrafficPresentation.volume(monitor.trafficSnapshot?.totals?.receivedBytes))
                        Text(ApplicationTrafficPresentation.rate(monitor.trafficSnapshot?.receivedBytesPerSecond))
                    }
                }.monospacedDigit()
                if let snapshot = monitor.trafficSnapshot, !snapshot.rows.isEmpty {
                    DisclosureGroup(L10n.render("경로별 데이터")) {
                        ForEach(snapshot.rows, id: \.ownerID) { row in
                            LabeledContent(ApplicationTrafficPresentation.route(row.route)) {
                                Text(
                                    "↑ \(ApplicationTrafficPresentation.volume(row.totals?.sentBytes)), \(ApplicationTrafficPresentation.rate(row.sentBytesPerSecond))   ↓ \(ApplicationTrafficPresentation.volume(row.totals?.receivedBytes)), \(ApplicationTrafficPresentation.rate(row.receivedBytesPerSecond))"
                                )
                                .font(.caption).monospacedDigit().textSelection(.enabled)
                            }
                        }
                    }
                }
                Text(L10n.render("현재 앱 연결 데이터예요. 도우미와 별도 시험 창은 제외돼요."))
                    .font(.caption).foregroundStyle(.secondary)
                    .help(L10n.render("연결별 누적값이며 연결이 끝나면 합계가 줄 수 있어요. 네트워크 전체 사용량과는 달라요. 1MB는 1,000,000바이트예요."))
            }
        } header: {
            Text(L10n.render("앱 데이터"))
        }
    }
}
