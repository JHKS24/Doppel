import AndroidRelayCore
import SwiftUI

struct DoppPlanReview: View {
    @State var plan: DoppPlan
    var add: (DoppPlan) async throws -> Void = { try await $0.add() }
    let added: (DoppPlan) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(plan.isEvent ? L10n.render("일정 추가") : L10n.render("미리 알림 추가")).font(.title3.bold())
                Spacer()
                Text(plan.isEvent ? L10n.render("기본 캘린더") : L10n.render("기본 미리 알림 목록")).foregroundStyle(.secondary)
            }.padding(RelayMetrics.Spacing.xxl)
            Divider()
            Form {
                Section {
                    TextField(L10n.render("제목"), text: $plan.title)
                    DatePicker(
                        plan.isEvent ? L10n.render("시작") : L10n.render("기한"),
                        selection: $plan.start, displayedComponents: [.date, .hourAndMinute]
                    )
                    .onChange(of: plan.start) { old, new in
                        if plan.end > old { plan.end = plan.end.addingTimeInterval(new.timeIntervalSince(old)) }
                        plan.dateConfirmed = true
                    }
                    if plan.isEvent {
                        DatePicker(
                            L10n.render("종료|time"), selection: $plan.end, displayedComponents: [.date, .hourAndMinute])
                        TextField(L10n.render("장소"), text: $plan.place)
                    }
                    let alarm = plan.alarmDate()
                    Toggle(
                        alarm < plan.start
                            ? L10n.render("\(RelayFormat.time(alarm))에 알림")
                            : plan.isEvent ? L10n.render("시작할 때 알림") : L10n.render("기한에 알림"), isOn: $plan.notify)
                }
                if !plan.dateConfirmed {
                    Toggle(L10n.render("이 날짜와 시간으로 추가"), isOn: $plan.dateConfirmed).toggleStyle(.checkbox)
                }
                if plan.isEvent && plan.end <= plan.start {
                    Text(L10n.render("종료 시각은 시작 시각보다 늦어야 해요.")).foregroundStyle(RelayStatusColor.warning)
                }
                if !plan.evidence.isEmpty {
                    Section(L10n.render("참고한 내용")) {
                        Text(verbatim: plan.evidence).lineLimit(4).textSelection(.enabled)
                    }
                }
            }.formStyle(.grouped).textFieldStyle(.roundedBorder)
            if let error {
                Text(error).foregroundStyle(RelayStatusColor.danger).padding(.horizontal, RelayMetrics.Spacing.xxl)
                    .padding(.bottom, RelayMetrics.Spacing.l)
            }
            Divider()
            HStack {
                if saving { ProgressView().controlSize(.small) }
                Spacer()
                Button(L10n.render("취소")) { dismiss() }.relayCancelAction()
                Button(L10n.render("추가"), systemImage: "plus") {
                    guard !saving else { return }
                    saving = true
                    error = nil
                    Task { await save() }
                }.relayDefaultAction().disabled(!plan.valid)
            }.padding(RelayMetrics.Spacing.xl)
        }
        .frame(width: 480, height: plan.isEvent ? 484 : 416)
        .disabled(saving).interactiveDismissDisabled(saving)
        .staysWhenChanged(
            [
                plan.title, plan.place, "\(plan.start.timeIntervalSince1970)", "\(plan.end.timeIntervalSince1970)",
                "\(plan.notify)",
            ], saving: saving)
    }

    private func save() async {
        defer { saving = false }
        do {
            try await add(plan)
            added(plan)
            dismiss()
        } catch DoppPlan.Failure.denied {
            let failure: DoppNoticeFailure = plan.isEvent ? .calendarAccess : .access
            ProductDiagnostics.shared.recordDopp(failure)
            error = failure.message(
                plan.isEvent
                    ? L10n.render("시스템 설정의 캘린더에서 일정 추가를 허용해 주세요.")
                    : L10n.render("시스템 설정에서 미리 알림 접근을 허용해 주세요."))
        } catch DoppPlan.Failure.noDestination {
            let failure: DoppNoticeFailure = plan.isEvent ? .calendarWrite : .add
            ProductDiagnostics.shared.recordDopp(failure)
            error = failure.message(
                plan.isEvent
                    ? L10n.render("캘린더 앱에서 기본 캘린더를 선택해 주세요.")
                    : L10n.render("미리 알림 앱에서 기본 목록을 선택해 주세요."))
        } catch {
            let message = L10n.render("추가하지 못했어요. 날짜와 계정 설정을 확인해 주세요.")
            self.error =
                ProductDiagnostics.shared.recordDopp(plan.isEvent ? .calendarWrite : .add, error: error)?.message(
                    message) ?? message
        }
    }
}
