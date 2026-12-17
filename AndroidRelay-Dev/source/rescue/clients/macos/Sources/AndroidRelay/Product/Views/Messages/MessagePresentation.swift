import AndroidRelayCore
import AppKit
import SwiftUI

enum MessageDateText {
    static func relative(_ milliseconds: Int64, now: Date = Date(), calendar: Calendar = .current) -> String {
        let date = Date(timeIntervalSince1970: Double(milliseconds) / 1_000)
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(.dateTime.hour().minute().locale(L10n.language.locale))
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
            calendar.isDate(date, inSameDayAs: yesterday)
        {
            return L10n.render("어제")
        }
        return date.formatted(.dateTime.year().month().day().locale(L10n.language.locale))
    }
    static func day(_ milliseconds: Int64, now: Date = Date(), calendar: Calendar = .current) -> String {
        let date = Date(timeIntervalSince1970: Double(milliseconds) / 1_000)
        if calendar.isDate(date, inSameDayAs: now) { return L10n.render("오늘") }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
            calendar.isDate(date, inSameDayAs: yesterday)
        {
            return L10n.render("어제")
        }
        return date.formatted(.dateTime.year().month().day().weekday().locale(L10n.language.locale))
    }
    static func startsDay(_ current: Int64, after previous: Int64?, calendar: Calendar = .current) -> Bool {
        guard let previous else { return true }
        return !calendar.isDate(
            Date(timeIntervalSince1970: Double(current) / 1_000),
            inSameDayAs: Date(timeIntervalSince1970: Double(previous) / 1_000))
    }
}

extension RelayFormat {
    static func messageListDate(_ milliseconds: Int64, now: Date = Date(), calendar: Calendar = .current) -> String {
        let date = Date(timeIntervalSince1970: Double(milliseconds) / 1_000)
        if calendar.isDate(date, inSameDayAs: now) { return time(date) }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
            calendar.isDate(date, inSameDayAs: yesterday)
        {
            return L10n.render("어제")
        }
        return day(date)
    }
    static func messageSeparator(_ milliseconds: Int64, now: Date = Date(), calendar: Calendar = .current) -> String {
        let date = Date(timeIntervalSince1970: Double(milliseconds) / 1_000)
        if calendar.isDate(date, inSameDayAs: now) { return L10n.render("오늘") }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
            calendar.isDate(date, inSameDayAs: yesterday)
        {
            return L10n.render("어제")
        }
        let formatter: DateFormatter = cached("messages.separator") { locale in
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.setLocalizedDateFormatFromTemplate("yMMMMEEEEd")
            return formatter
        }
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        return formatter.string(from: date)
    }
}

struct ContactAvatar: View {
    let name: String
    var size: CGFloat = RelayMetrics.Size.avatar
    var body: some View {
        Group {
            switch ContactAvatarContent.resolve(name) {
            case .initial(let initial): Text(initial)
            case .symbol(let symbol): Image(systemName: symbol)
            }
        }.font(size >= 60 ? .title.weight(.semibold) : .callout.weight(.semibold))
            .foregroundStyle(Color.white).frame(width: size, height: size)
            .background(Color(nsColor: .systemGray).opacity(0.65), in: Circle()).accessibilityHidden(true)
    }
}

enum MessagePrivacy {
    static let key = "ui.messages.hidePreviews"
    static var help: String { L10n.render("문자 미리보기와 대화 속 인증번호를 숨깁니다.") }
    static func preview(_ text: String, hidden: Bool) -> String {
        hidden ? L10n.render("내용 숨김") : text
    }
}

struct VerificationCodeChip: View {
    let code: String
    let showCode: Bool
    @State private var copied = false
    var body: some View {
        Button {
            NSPasteboard.relay.clearContents()
            copied = NSPasteboard.relay.setString(code, forType: .string)
        } label: {
            Label(
                copied ? L10n.render("복사됨") : (showCode ? L10n.render("\(code) 복사") : L10n.render("인증번호 복사")),
                systemImage: copied ? "checkmark" : "doc.on.doc"
            )
            .font(.caption.weight(.semibold))
        }.buttonStyle(RelayActionButtonStyle())
            .help(L10n.render("인증번호 복사"))
            .accessibilityLabel(showCode ? L10n.render("\(code) 복사") : L10n.render("인증번호 복사"))
            .task(id: copied) {
                if copied {
                    try? await Task.sleep(for: .seconds(MessagePolicy.codeFeedbackSeconds))
                    guard !Task.isCancelled else { return }
                    copied = false
                }
            }
    }
}

struct OutgoingMessageStatus: View {
    let message: LocalOutgoingMessage
    @ObservedObject var model: ProductPhoneModel
    var linkedToHistory = true
    @State private var confirmingResend = false

    var body: some View {
        let detail = model.sendDetails[message.id]
        let checking = model.checkingMessageIDs.contains(message.id)
        let status = MessageSendStatus.resolve(
            detail,
            sim: MessageSIMAttribution.resolve(
                actual: detail?.actualSubscriptionID, subscriptions: model.subscriptions),
            hasAttachment: message.attachmentName != nil || detail?.receiptAction == "mmsReceipt",
            checking: checking, check: model.messageReceiptCheckResults[message.id], subscriptions: model.subscriptions)
        HStack(spacing: RelayMetrics.Spacing.s) {
            if status.inProgress { ProgressView().controlSize(.mini) }
            Text(status.text).foregroundStyle(color(status.tone)).fixedSize(horizontal: false, vertical: true)
            if !linkedToHistory, let phase = detail?.phase, [.sent, .delivered, .partial].contains(phase) {
                Image(systemName: "info.circle").foregroundStyle(.secondary)
                    .help(L10n.render("전송은 확인했지만 메시지 기록과 연결하지 못했어요"))
                    .accessibilityLabel(L10n.render("전송은 확인했지만 메시지 기록과 연결하지 못했어요"))
            }
            switch status.action {
            case .checkAgain:
                Button(L10n.render("다시 확인")) { Task { await model.checkMessageAgain(message.id) } }
                    .buttonStyle(.link).disabled(checking || model.messageRecordCleanupInProgress)
            case .retry:
                Button(L10n.render("다시 보내기")) { Task { await model.retryMessage(message.id) } }
                    .buttonStyle(.link).disabled(!model.canSend)
            case .resendAll:
                Button(L10n.render("전체 다시 보내기")) { confirmingResend = true }
                    .buttonStyle(.link).disabled(!model.canSend)
            case nil:
                EmptyView()
            }
        }.font(.caption)
            .confirmationDialog(L10n.render("전체를 다시 보낼까요?"), isPresented: $confirmingResend, titleVisibility: .visible)
        {
            Button(L10n.render("전체 다시 보내기")) {
                Task { await model.resendPartialMessage(message.id, duplicatesConfirmed: true) }
            }
            Button(L10n.render("취소"), role: .cancel) {}
        } message: {
            Text(L10n.render("이미 전송된 부분이 있어서 다시 보내면 받는 사람이 같은 내용을 두 번 받을 수 있어요."))
        }
    }

    private func color(_ tone: MessageSendStatus.Tone) -> Color {
        switch tone {
        case .neutral: .secondary
        case .attention: RelayStatusColor.warning
        case .failure: RelayStatusColor.danger
        }
    }
}

struct MessageBubble: View {
    enum Style { case outgoing, incoming, unsent }
    let bodyText: String
    let style: Style
    init(bodyText: String, outgoing: Bool) {
        self.bodyText = bodyText
        style = outgoing ? .outgoing : .incoming
    }
    init(bodyText: String, style: Style) {
        self.bodyText = bodyText
        self.style = style
    }
    var body: some View {
        if !bodyText.isEmpty {
            Text(bodyText).textSelection(.enabled).padding(.horizontal, RelayMetrics.Spacing.l).padding(
                .vertical, RelayMetrics.Spacing.m
            )
            .foregroundStyle(style == .outgoing ? Color.white : .primary)
            .background(background, in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.panel))
            .overlay {
                if style == .incoming {
                    RoundedRectangle(cornerRadius: RelayMetrics.Radius.panel).strokeBorder(Color.primary.opacity(0.14))
                } else if style == .unsent {
                    RoundedRectangle(cornerRadius: RelayMetrics.Radius.panel)
                        .strokeBorder(Color.accentColor.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
            }
        }
    }
    private var background: Color {
        switch style {
        case .outgoing: .accentColor
        case .incoming: Color(nsColor: .controlBackgroundColor)
        case .unsent: .clear
        }
    }
}
