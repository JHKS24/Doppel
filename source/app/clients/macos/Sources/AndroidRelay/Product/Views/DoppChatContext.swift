import AndroidRelayCore
import SwiftUI

struct DoppMemoryPanel: View {
    @ObservedObject var accounts: AIConnections
    @Environment(\.dismiss) private var dismiss

    private func option(_ method: DoppSummaryMethod, _ note: String, unavailable: Bool = false) -> some View {
        let selected = accounts.summaryMethod == method
        return Button {
            accounts.summaryMethod = method
        } label: {
            HStack(alignment: .top, spacing: RelayMetrics.Spacing.m) {
                Image(systemName: selected ? "circle.inset.filled" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : .secondary).frame(width: 16, height: 18)
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                    Text(method.title).fontWeight(.medium)
                    Text(note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }.padding(.horizontal, RelayMetrics.Spacing.l).padding(.vertical, RelayMetrics.Spacing.l)
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(unavailable || accounts.running)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.l) {
            let provider = accounts.selected?.title ?? "Dopp"
            HStack {
                Text(L10n.render("대화 맥락")).font(.title3.bold())
                Spacer()
                Button(L10n.render("닫기")) { dismiss() }.relayCancelAction()
            }
            Divider()
            Toggle(isOn: $accounts.automaticCompaction) {
                Text(L10n.render("자동 압축")).frame(maxWidth: .infinity, alignment: .leading)
            }
            VStack(spacing: 0) {
                let reason = DoppSummaryMethod.deviceIssue
                option(
                    .device, reason ?? L10n.render("Apple Intelligence가 이 Mac에서 처리합니다. 요약용 API 호출은 없습니다."),
                    unavailable: reason != nil)
                Divider().padding(.horizontal, RelayMetrics.Spacing.l)
                option(.extract, L10n.render("모델을 쓰지 않고 이전 문답에서 일부 문장만 남깁니다."))
                Divider().padding(.horizontal, RelayMetrics.Spacing.l)
                option(.provider, L10n.render("압축할 때마다 \(provider) API를 한 번 더 호출합니다. 사용료가 발생할 수 있어요."))
            }.background(.quaternary, in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.card))
            Text(
                accounts.automaticCompaction
                    ? L10n.render("자동 압축은 최근 문답을 최대 4개 남깁니다. 지금 압축하면 완료된 문답 전체를 압축합니다.")
                    : L10n.render("지금 압축하면 완료된 문답 전체를 압축합니다.")
            )
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text(L10n.render("다음 질문에는 압축한 내용도 함께 전송되며 대화 요금이 적용됩니다."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !accounts.context.summary.isEmpty {
                Divider()
                Text(accounts.context.method.title).font(.headline)
                let summary = Text(verbatim: accounts.context.summary).font(.callout).lineSpacing(3).textSelection(
                    .enabled
                )
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                ViewThatFits(in: .vertical) {
                    summary
                    ScrollView { summary }.frame(height: 135)
                }.frame(maxHeight: 135, alignment: .top).fixedSize(horizontal: false, vertical: true)
                if accounts.context.usedLocalFallback {
                    Text(L10n.render("요약에 실패해 원문 일부를 발췌했습니다.")).font(.callout).foregroundStyle(.secondary)
                }
            }
            HStack {
                Text(L10n.render("원문으로 보낼 문답 \((accounts.messages.count - accounts.context.through) / 2)개"))
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button(accounts.summaryMethod == .provider ? L10n.render("API로 압축") : L10n.render("지금 압축")) {
                    accounts.compactNow()
                }
                .disabled(accounts.messages.count == accounts.context.through || accounts.running)
            }
        }.toggleStyle(.switch).controlSize(.small).padding(RelayMetrics.Spacing.xxl).frame(width: 424)
    }
}

struct DoppAttachments: View {
    let root: ProductRoot
    @ObservedObject var accounts: AIConnections
    @ObservedObject private var service: ProductService
    @ObservedObject private var navigation = ShellNavigation.shared
    @State private var loading: Task<Void, Never>?
    @State private var failed = false
    @Environment(\.dismiss) private var dismiss

    init(accounts: AIConnections, root: ProductRoot) {
        self.root = root
        self.accounts = accounts
        service = root.service
    }

    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.l) {
            Text(L10n.render("이번 질문에 포함")).font(.title3.bold())
            Divider()
            Toggle(isOn: $accounts.includeManual) {
                Text(L10n.render("Doppel 사용 안내")).frame(maxWidth: .infinity, alignment: .leading)
            }
            Toggle(isOn: $accounts.includeScreenName) {
                LabeledContent(L10n.render("화면 이름"), value: navigation.selection.title)
            }
            Toggle(isOn: $accounts.includePhoneState) {
                LabeledContent(L10n.render("폰 연결 상태"), value: root.connectionLine())
            }
            Toggle(
                isOn: Binding(
                    get: { loading != nil || accounts.diagnosticsAttachment != nil },
                    set: { on in
                        failed = false
                        accounts.diagnosticsAttachment = nil
                        loading?.cancel()
                        loading = on ? Task { await load() } : nil
                    })
            ) { Text(L10n.render("진단 요약")).frame(maxWidth: .infinity, alignment: .leading) }
            if let text = accounts.diagnosticsAttachment {
                Text(verbatim: text).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            } else if failed {
                Text(L10n.render("진단 기록을 불러오지 못했어요.")).foregroundStyle(RelayStatusColor.warning)
            }
            Divider()
            Text(L10n.render("화면 이미지와 알림 원문은 보내지 않아요.")).font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(L10n.render("완료")) { dismiss() }.relayDefaultAction().disabled(loading != nil)
            }
        }.toggleStyle(.switch).controlSize(.small).padding(RelayMetrics.Spacing.xxl).frame(width: 366)
            .onDisappear {
                loading?.cancel()
                loading = nil
            }
    }

    private func load() async {
        let attachment: String?
        do {
            let data = try await ProductDiagnostics.shared.exportBluetoothDiagnostics()
            attachment = try DiagnosticsSummary.decode(data).attachment
        } catch { attachment = nil }
        guard !Task.isCancelled else { return }
        loading = nil
        failed = attachment == nil
        accounts.diagnosticsAttachment = attachment
    }
}
