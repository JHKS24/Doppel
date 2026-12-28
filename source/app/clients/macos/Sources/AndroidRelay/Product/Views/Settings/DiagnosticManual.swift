import AndroidRelayCore
import SwiftUI

struct DiagnosticManual: View {
    let summary: DiagnosticsSummary?
    let loadFailed: Bool
    @State var selected: DiagnosticTopic
    @State var technical: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: RelayMetrics.Spacing.xl) {
                Text(L10n.render("문제 해결 안내")).font(.headline)
                Spacer()
                RelayViewChoice(title: L10n.render("보기"), choices: [false, true], selection: $technical) {
                    $0 ? L10n.render("기술 정보") : L10n.render("해결 방법")
                }
                Button(L10n.render("닫기")) { dismiss() }.relayCancelAction()
            }.padding(RelayMetrics.Spacing.xl)
            Divider()
            if technical {
                DiagnosticTechnicalInfo(summary: summary, loadFailed: loadFailed) { event in
                    let topic = DiagnosticTopic.lookup(event.code, category: event.category)
                    search = event.code > 0 && DiagnosticTopic.lookup(event.code) == topic ? String(event.code) : ""
                    selected = topic
                    technical = false
                }
            } else {
                HStack(spacing: 0) {
                    topics
                    Divider()
                    article
                }
            }
        }.frame(width: 760, height: 512)
    }

    private var matches: [DiagnosticTopic] { DiagnosticTopic.search(search, codes: summary?.events.map(\.code) ?? []) }

    private var topics: some View {
        let matches = matches
        let recent = (summary?.topics ?? []).filter(matches.contains)
        let rest = matches.filter { !recent.contains($0) }
        return VStack(spacing: 0) {
            TextField(L10n.render("증상 또는 오류 코드 검색"), text: $search)
                .textFieldStyle(.roundedBorder).padding(RelayMetrics.Spacing.l)
            List(selection: $selected) {
                if !recent.isEmpty {
                    Section(L10n.render("기록된 문제")) {
                        ForEach(recent) { topic in Text(topic.advice.title).tag(topic) }
                    }
                }
                if !rest.isEmpty {
                    Section(L10n.render("문제별 안내")) {
                        ForEach(rest) { topic in Text(topic.advice.title).tag(topic) }
                    }
                }
            }.listStyle(.sidebar)
        }.frame(width: 240)
            .onChange(of: search) { _, _ in
                if let match = (recent + rest).first, !matches.contains(selected) { selected = match }
            }
    }

    @ViewBuilder private var article: some View {
        if !matches.contains(selected) {
            ContentUnavailableView(L10n.render("일치하는 안내가 없어요."), systemImage: "magnifyingglass")
        } else {
            let advice = selected.advice
            let queried = DiagnosticTopic.code(in: search)
            let codes = queried.map { [$0] } ?? summary?.codes(for: selected) ?? []
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xl) {
                        Text(advice.title).font(.title2.bold())
                        Text(advice.detail).foregroundStyle(.secondary)
                        Divider()
                        Text(L10n.render("확인 순서")).font(.headline)
                        ForEach(Array([advice.first, advice.next].enumerated()), id: \.offset) { index, step in
                            HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.l) {
                                Text(String(index + 1)).monospacedDigit().foregroundStyle(.secondary)
                                Text(step)
                            }
                        }
                        if !codes.isEmpty {
                            Divider()
                            Text(queried == nil ? L10n.render("기록된 오류 코드") : L10n.render("검색한 오류 코드")).font(
                                .subheadline.bold())
                            ForEach(codes, id: \.self) { code in
                                HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.l) {
                                    Text(String(code)).font(.callout.monospaced()).frame(width: 92, alignment: .leading)
                                    if selected != .bluetooth, let reason = DiagnosticTopic.signal(code) {
                                        Text(L10n.render(reason)).font(.callout)
                                    }
                                }.foregroundStyle(.secondary)
                            }
                        }
                    }.lineSpacing(3).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(
                        RelayMetrics.Spacing.xxxl)
                }.id(selected)
                Divider()
                HStack {
                    Spacer()
                    Button(L10n.render("Dopp에 묻기")) {
                        dismiss()
                        Self.ask(summary: summary, topic: selected, query: search)
                    }
                    if selected != .unknown {
                        Button(selected == .clock ? L10n.render("시스템 설정 열기") : L10n.render("관련 설정 열기")) {
                            dismiss()
                            if selected == .messages {
                                SettingsNavigator.open(feature: .messages)
                            } else if selected == .clock {
                                NSWorkspace.shared.open(DiagnosticTopic.dateSettings)
                            } else {
                                SettingsNavigator.open(advice.destination)
                            }
                        }.buttonStyle(RelayActionButtonStyle(prominent: true))
                    }
                }.padding(RelayMetrics.Spacing.xl)
            }.frame(maxWidth: .infinity)
        }
    }

    static func ask(summary: DiagnosticsSummary?, topic: DiagnosticTopic? = nil, query: String = "") {
        let profile = AIConnections.shared
        let native = HelperScreenModel.shared
        let existing = profile.selected == nil ? native.draft : profile.draft
        var draft = L10n.render("최근 진단에서 먼저 확인할 문제와 해결 방법을 알려 주세요.")
        if let topic {
            let info = topic.advice
            draft = L10n.render("‘\(info.title)’ 문제를 어떻게 확인하나요?")
            if let input = DiagnosticTopic.code(in: query) {
                draft += "\n" + L10n.render("검색한 코드 \(input)")
            } else if let codes = summary?.codes(for: topic), !codes.isEmpty {
                let list = codes.prefix(4).map(String.init).joined(separator: ", ")
                draft += "\n" + L10n.render("기록된 코드 \(list)")
            }
        }
        if let summary, topic == nil { draft += "\n" + summary.attachment }
        if profile.selected == nil, let info = topic?.advice {
            draft += "\n\n" + [info.detail, info.first, info.next].joined(separator: "\n")
        }
        if !existing.isEmpty { draft = existing + "\n\n" + draft }
        if profile.selected == nil { native.draft = draft } else { profile.draft = draft }
        APIManagerWindow.shared.openChat()
    }
}

struct DiagnosticTechnicalInfo: View {
    let summary: DiagnosticsSummary?
    let loadFailed: Bool
    let review: (V2Diagnostic) -> Void
    @State private var metrics = ""
    @State private var currentRequests: [V2Diagnostic] = []
    @State private var previous: DiagnosticsSummary?
    @State private var previousRequests: [V2Diagnostic] = []
    @State private var showsPrevious = false
    @State private var confirmsDelete = false
    @State private var deleteFailed = false
    @State private var failed = false
    @State private var raw = false

    private var shown: DiagnosticsSummary? { showsPrevious ? previous : summary }
    private var requests: [V2Diagnostic] { showsPrevious ? previousRequests : currentRequests }

    var body: some View {
        Form {
            if previous != nil {
                Section {
                    HStack {
                        RelayViewChoice(title: L10n.render("보기"), choices: [false, true], selection: $showsPrevious) {
                            $0 ? L10n.render("지난 기록") : L10n.render("지금 기록")
                        }
                        Spacer()
                        if showsPrevious {
                            Button(L10n.render("지난 기록 지우기")) { confirmsDelete = true }
                                .buttonStyle(RelayActionButtonStyle())
                        }
                    }
                    if deleteFailed {
                        Label(L10n.render("지난 기록을 지우지 못했어요."), systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(RelayStatusColor.warning)
                    }
                }
            }
            if let summary = shown {
                Section(summary.period ?? L10n.render("진단 기록")) {
                    ForEach(summary.rows) { row in
                        LabeledContent(row.title) {
                            HStack(spacing: RelayMetrics.Spacing.l) {
                                Text(DiagnosticsSummary.age(row.lastFailureAgeSeconds))
                                Text(L10n.render("\(row.failures.formatted(.number.locale(L10n.language.locale)))회"))
                                    .frame(minWidth: 72, alignment: .trailing)
                            }.monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                    if summary.rows.isEmpty { Text(L10n.render("기록된 오류가 없어요.")) }
                }
                let failures = summary.events.filter { $0.event == .failure }
                let other = summary.events.filter { $0.event != .failure }
                if !failures.isEmpty {
                    Section(L10n.render("오류별 기록")) {
                        ForEach(Array(failures.enumerated()), id: \.offset) { _, event in
                            HStack(spacing: RelayMetrics.Spacing.l) {
                                Text(event.code == 0 ? "-" : String(event.code)).font(.callout.monospaced()).frame(
                                    width: 100, alignment: .leading)
                                Button(DiagnosticsSummary.eventTitle(event)) { review(event) }
                                    .buttonStyle(RelayActionButtonStyle()).help(L10n.render("해결 방법"))
                                Spacer()
                                Text(L10n.render("\(event.count)회")).monospacedDigit().frame(
                                    minWidth: 72, alignment: .trailing)
                            }
                        }
                    }
                }
                if !other.isEmpty {
                    Section {
                        DisclosureGroup(L10n.render("재시도와 집계 기록")) {
                            ForEach(Array(other.enumerated()), id: \.offset) { _, event in
                                HStack(spacing: RelayMetrics.Spacing.l) {
                                    Text(event.code == 0 ? "-" : String(event.code)).font(.callout.monospaced()).frame(
                                        width: 100, alignment: .leading)
                                    Text(DiagnosticsSummary.eventTitle(event)).lineLimit(2)
                                    Spacer()
                                    Text(kind(event.event)).foregroundStyle(.secondary)
                                    Text(L10n.render("\(event.count)회")).monospacedDigit().frame(
                                        minWidth: 72, alignment: .trailing)
                                }
                            }
                        }
                    }
                }
            } else if loadFailed, !showsPrevious {
                Text(L10n.render("진단을 불러오지 못했어요."))
            } else {
                ProgressView().controlSize(.small)
            }
            if let total = requests.first(where: { $0.code == 9_400_000 }) {
                Section {
                    LabeledContent(L10n.render("처리하지 못한 요청"), value: L10n.render("\(total.count)회"))
                    ForEach(requests.filter { $0.code == 9_402_000 || $0.code == 9_402_001 }, id: \.code) { item in
                        LabeledContent(
                            item.code == 9_402_000 ? L10n.render("직접 요청") : L10n.render("자동 요청"),
                            value: L10n.render("\(item.count)회"))
                    }
                } header: {
                    Text(L10n.render("요청별 진단"))
                } footer: {
                    Text(L10n.render("위 기록과 같은 요청이 포함될 수 있어 합산하지 않습니다."))
                }
            }
            if failed { Text(L10n.render("요청별 진단을 읽지 못했습니다.")) }
            Section {
                DisclosureGroup(L10n.render("최근 1시간 측정값"), isExpanded: $raw) {
                    Text(metrics).font(.caption.monospaced()).frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityAction { raw.toggle() }
                HStack {
                    Spacer()
                    Button(L10n.render("측정값 갱신")) { Task { await refresh() } }
                }
            }
        }.formStyle(.grouped).textSelection(.enabled)
            .task { await refresh() }
            .confirmationDialog(L10n.render("지난 기록을 지울까요?"), isPresented: $confirmsDelete, titleVisibility: .visible) {
                Button(L10n.render("지난 기록 지우기"), role: .destructive, action: deletePrevious)
                Button(L10n.render("취소"), role: .cancel) {}
            } message: {
                Text(L10n.render("지운 기록은 되돌릴 수 없어요."))
            }
    }

    private func deletePrevious() {
        Task {
            deleteFailed = !(await ProductDiagnostics.shared.clearArchive())
            await loadPrevious()
        }
    }

    private func loadPrevious() async {
        let archive = await ProductDiagnostics.shared.archive()
        var next = archive?.events.flatMap { try? DiagnosticsSummary.decode($0) }
        next?.since = archive?.from
        next?.until = archive?.to
        previous = next
        previousRequests =
            archive?.requests.flatMap { try? V2JSON.decode(V2DiagnosticExport.self, from: $0).events } ?? []
        if next == nil { showsPrevious = false }
    }

    private func refresh() async {
        metrics = await RelayRuntimeMetrics.shared.summaryAsync()
        await loadPrevious()
        do {
            let data = try await ProductDiagnostics.shared.exportRequestFailureDiagnostics()
            currentRequests = try V2JSON.decode(V2DiagnosticExport.self, from: data).events
            failed = false
        } catch {
            currentRequests = []
            failed = true
        }
    }

    private func kind(_ event: V2DiagnosticEvent) -> String {
        switch event {
        case .failure: L10n.render("실패")
        case .recovered: L10n.render("복구됨")
        case .retry: L10n.render("재시도")
        case .closed: L10n.render("종료|connection")
        case .counter: L10n.render("집계")
        case .dropped: L10n.render("누락")
        }
    }
}
