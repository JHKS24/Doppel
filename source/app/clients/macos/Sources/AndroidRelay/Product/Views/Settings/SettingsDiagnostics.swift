import AndroidRelayCore
import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct DiagnosticsSummary: Equatable {
    struct Row: Equatable, Identifiable {
        let category: V2DiagnosticCategory
        let failures: Int64
        let lastFailureAgeSeconds: Int64
        let codes: [Int64]
        var dopp = false
        var id: String { dopp ? "dopp" : category.rawValue }
        var title: String { dopp ? "Dopp" : DiagnosticsSummary.title(category) }
    }
    let rows: [Row]
    let dropped: Int64

    let events: [V2Diagnostic]
    let topics: [DiagnosticTopic]
    var since: Date?
    var until: Date?

    @MainActor var period: String? {
        guard let since else { return nil }
        let start = RelayFormat.monthDay(since)
        guard let until else { return L10n.render("\(start)부터 모은 기록") }
        return L10n.render("\(start)부터 \(RelayFormat.monthDay(until))까지 모은 기록")
    }

    func codes(for topic: DiagnosticTopic) -> [Int64] {
        var result: [Int64] = []
        for event in events
        where event.event == .failure && event.code != 0
            && DiagnosticTopic.lookup(event.code, category: event.category) == topic
        {
            if !result.contains(event.code) { result.append(event.code) }
        }
        return result
    }

    var attachment: String {
        if topics.isEmpty { return L10n.render("최근 오류 없음") }
        var lines = [L10n.render("지금까지 쌓인 기록입니다. 현재 상태와 다를 수 있어요.")]
        for topic in topics.prefix(5) {
            let list = codes(for: topic).prefix(3).map(String.init).joined(separator: ", ")
            lines.append([topic.advice.title, list].filter { !$0.isEmpty }.joined(separator: "  "))
        }
        return lines.joined(separator: "\n")
    }

    @MainActor static func age(_ seconds: Int64) -> String {
        seconds < 5 ? L10n.render("방금") : RelayFormat.relative(Date().addingTimeInterval(-TimeInterval(seconds)))
    }

    init(export: V2DiagnosticExport) {
        events = export.events
        var found: [DiagnosticTopic] = []
        for event in export.events.sorted(by: { $0.lastFailureAgeSeconds < $1.lastFailureAgeSeconds })
        where event.event == .failure && event.count > 0 {
            let topic = DiagnosticTopic.lookup(event.code, category: event.category)
            if !found.contains(topic) { found.append(topic) }
        }
        topics = found
        var failures: [V2DiagnosticCategory: Int64] = [:]
        var ages: [V2DiagnosticCategory: Int64] = [:]
        var codes: [V2DiagnosticCategory: [Int64]] = [:]
        var dropped: Int64 = 0
        let dopp = export.events.filter { $0.event == .failure && (9_740_001...9_740_021).contains($0.code) }
        for event in export.events {
            switch event.event {
            case .failure where (9_740_001...9_740_021).contains(event.code): break
            case .failure:
                failures[event.category, default: 0] = Self.add(failures[event.category] ?? 0, event.count)
                ages[event.category] = min(ages[event.category] ?? .max, event.lastFailureAgeSeconds)
                if event.code != 0, !(codes[event.category] ?? []).contains(event.code),
                    (codes[event.category] ?? []).count < 3
                {
                    codes[event.category, default: []].append(event.code)
                }
            case .dropped: dropped = Self.add(dropped, event.count)
            case .recovered, .retry, .closed, .counter: break
            }
        }
        rows =
            (failures.filter { $0.value > 0 }.map { category, count in
                Row(
                    category: category, failures: count, lastFailureAgeSeconds: ages[category] ?? 0,
                    codes: codes[category] ?? [])
            }
            + (dopp.isEmpty
                ? []
                : [
                    Row(
                        category: .bridge, failures: dopp.reduce(0) { Self.add($0, $1.count) },
                        lastFailureAgeSeconds: dopp.map(\.lastFailureAgeSeconds).min() ?? 0,
                        codes: Array(dopp.map(\.code).prefix(3)), dopp: true)
                ]))
            .sorted {
                $0.failures == $1.failures ? $0.category.rawValue < $1.category.rawValue : $0.failures > $1.failures
            }
        self.dropped = dropped
    }

    static func decode(_ data: Data) throws -> Self {
        Self(export: try V2JSON.decode(V2DiagnosticExport.self, from: data))
    }

    private static func add(_ lhs: Int64, _ rhs: Int64) -> Int64 {
        let (value, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? .max : value
    }

    static func eventTitle(_ event: V2Diagnostic) -> String {
        if event.category != .bluetooth, let reason = DiagnosticTopic.signal(event.code) { return L10n.render(reason) }
        if event.event == .failure {
            return DiagnosticTopic.lookup(event.code, category: event.category).advice.title
        }
        if event.category == .lifecycle, let step = PairingStartupDiagnostic.Step(rawValue: event.code / 100_000 - 80) {
            switch step {
            case .root: return L10n.render("앱 시작")
            case .loginItem: return L10n.render("로그인 항목")
            case .savedDevices: return L10n.render("등록 기기 불러오기")
            case .legacyConfiguration, .legacyMigration: return L10n.render("이전 설정 가져오기")
            case .protocolFloors: return L10n.render("연결 버전 확인")
            case .publication: return L10n.render("기기 목록 갱신")
            case .cleanup: return L10n.render("기기 기록 정리")
            case .localRoute: return L10n.render("로컬 연결")
            case .internetRoute: return L10n.render("인터넷 연결")
            }
        }
        switch event.category {
        case .authentication: return L10n.render("기기 인증")
        case .replay: return L10n.render("재전송")
        case .format: return L10n.render("데이터 형식")
        case .clock: return L10n.render("날짜와 시간")
        case .transport: return L10n.render("기기 연결")
        case .bridge: return L10n.render("폰 앱 응답")
        case .bluetooth: return "Bluetooth"
        case .storage: return L10n.render("저장 공간")
        case .permission: return L10n.render("접근 권한")
        case .timeout: return L10n.render("응답 대기")
        case .lifecycle: return L10n.render("앱 실행")
        }
    }

    static func title(_ category: V2DiagnosticCategory) -> String {
        switch category {
        case .authentication: L10n.render("인증 오류")
        case .replay: L10n.render("재전송 차단")
        case .format: L10n.render("형식 오류")
        case .clock: L10n.render("시각 불일치")
        case .transport: L10n.render("연결 오류")
        case .bridge: L10n.render("폰 앱 응답 오류")
        case .bluetooth: L10n.render("블루투스 오류")
        case .storage: L10n.render("저장 오류")
        case .permission: L10n.render("권한 오류")
        case .timeout: L10n.render("시간 초과")
        case .lifecycle: L10n.render("앱 실행 오류")
        }
    }
}

extension RelayFormat {
    static func monthDay(_ date: Date) -> String {
        let formatter: DateFormatter = cached("diagnostics.monthDay") { locale in
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.setLocalizedDateFormatFromTemplate("MMMd")
            return formatter
        }
        return formatter.string(from: date)
    }
}

enum DiagnosticsExportState: Equatable {
    case idle, saving, saved, failed
    var message: String? {
        switch self {
        case .idle: nil
        case .saving: L10n.render("진단을 저장하는 중이에요.")
        case .saved: L10n.render("진단을 저장했어요.")
        case .failed: L10n.render("진단을 저장하지 못했어요.")
        }
    }
}

@MainActor final class DiagnosticManualRequest: ObservableObject {
    static let shared = DiagnosticManualRequest()
    @Published var topic: DiagnosticTopic?

    func open(_ topic: DiagnosticTopic) {
        self.topic = topic
        SettingsNavigator.open(.help)
    }
}

struct SettingsDiagnosticsSection: View {
    let isVisible: Bool
    @State private var summary: DiagnosticsSummary?
    @State private var loadFailed = false
    @State private var storageFailed = false
    @State private var exportState = DiagnosticsExportState.idle
    private struct Guide: Identifiable {
        let id = UUID()
        let topic: DiagnosticTopic
        let technical: Bool
    }
    @State private var guide: Guide?
    @State private var clearFailed = false
    @ObservedObject private var request = DiagnosticManualRequest.shared

    var body: some View {
        Section {
            if let summary {
                if summary.topics.isEmpty {
                    Text(L10n.render("기록된 오류가 없어요.")).foregroundStyle(.secondary)
                        .frame(minHeight: RelayMetrics.Size.compactRow)
                }
                ForEach(summary.topics.prefix(4)) { topic in
                    let advice = topic.advice
                    SettingsAdaptiveRow {
                        SettingsExplanation(title: advice.title, detail: advice.detail)
                    } trailing: {
                        Button(L10n.render("해결 방법")) { show(topic) }
                    }
                }
                if summary.topics.count > 4 {
                    LabeledContent(L10n.render("그 밖의 문제 \(summary.topics.count - 4)개")) {
                        Button(L10n.render("모두 보기")) { show(summary.topics[4]) }
                    }
                }
                if summary.dropped > 0 {
                    Text(L10n.render("기록하지 못한 진단 \(summary.dropped)건")).font(.caption).foregroundStyle(.secondary)
                }
            } else if loadFailed {
                Label(L10n.render("진단을 불러오지 못했어요."), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(RelayStatusColor.warning)
            } else {
                SettingsLoadingRow(title: L10n.render("진단 기록을 불러오는 중"))
            }
            if storageFailed {
                Label(L10n.render("진단 기록을 이 Mac에 저장하지 못하고 있어요."), systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(RelayStatusColor.warning)
            }
            if clearFailed {
                Label(L10n.render("지난 기록으로 옮기지 못했어요."), systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(RelayStatusColor.warning)
            }
            HStack {
                Button(L10n.render("지난 기록으로 옮기기"), action: setAside)
                    .disabled(summary?.events.isEmpty != false)
                    .help(L10n.render("지금까지의 기록을 지난 기록으로 옮기고 새로 기록합니다."))
                Spacer()
                Button(L10n.render("기술 정보")) {
                    Task { await reload() }
                    show(nil, technical: true)
                }
                .settingsSearchTarget("connection-metrics")
                Button(L10n.render("문제 해결 안내")) { show(nil) }
                Button(L10n.render("Dopp에 묻기")) { DiagnosticManual.ask(summary: summary) }
            }
        } header: {
            SettingsSectionHeader(title: L10n.render("진단 기록")) {
                RelaySectionReloadButton { Task { await reload() } }
            }
        } footer: {
            if let summary, !summary.topics.isEmpty {
                let note = L10n.render("이미 해결된 문제도 포함됩니다. 같은 문제가 이어지면 1회로 계산합니다.")
                Text(summary.period.map { $0 + ". " + note } ?? note)
            }
        }
        Section {
            SettingsAdaptiveRow {
                SettingsExplanation(
                    title: L10n.render("진단 내보내기"),
                    detail: L10n.render("오류 코드와 횟수, 연결 상태 기록을 저장합니다. 전화번호, 메시지 내용, 키는 제외합니다."))
            } trailing: {
                Button(L10n.render("내보내기"), action: export).disabled(exportState == .saving)
            }.settingsSearchTarget("diagnostics")
            if let message = exportState.message {
                Text(message).font(.caption).foregroundStyle(
                    exportState == .failed ? RelayStatusColor.danger : Color.secondary)
            }
        }
        .task(id: isVisible) { if isVisible { await reload() } }
        .onChange(of: request.topic, initial: true) { _, topic in
            guard let topic else { return }
            request.topic = nil
            show(topic)
        }
        .sheet(item: $guide) { destination in
            DiagnosticManual(
                summary: summary, loadFailed: loadFailed,
                selected: destination.topic, technical: destination.technical
            ).buttonStyle(RelayActionButtonStyle())
        }
    }

    private func show(_ topic: DiagnosticTopic?, technical: Bool = false) {
        guide = Guide(topic: topic ?? summary?.topics.first ?? .link, technical: technical)
    }

    private func reload() async {
        do {
            var next = try DiagnosticsSummary.decode(await ProductDiagnostics.shared.exportBluetoothDiagnostics())
            next.since = await ProductDiagnostics.shared.recordedSince()
            summary = next
            loadFailed = false
        } catch {
            summary = nil
            loadFailed = true
        }
        storageFailed = await ProductDiagnostics.shared.storageFailed
    }

    private func setAside() {
        Task {
            clearFailed = !(await ProductDiagnostics.shared.setAside())
            await reload()
        }
    }

    private func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = ProductName.app + " Diagnostics.json"
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        exportState = .saving
        Task {
            do {
                try await ProductDiagnostics.shared.writeExport(to: url)
                exportState = .saved
            } catch { exportState = .failed }
            await reload()
        }
    }
}
