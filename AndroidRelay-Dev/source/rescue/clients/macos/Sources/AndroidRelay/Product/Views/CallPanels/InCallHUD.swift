import AndroidRelayCore
import AppKit
import Combine
import SwiftUI

@MainActor final class InCallHUDController {
    private var panel: NSPanel?
    private let model = InCallHUDModel()
    private var message: (() -> Void)?
    private var end: (() -> Void)?
    private var hide: (() -> Void)?

    func show(
        phone: ProductPhoneModel?, name: String?, number: String?, startedAt: Date?, audio: CallActiveAudio,
        ready: Bool, pending: Bool, message: @escaping () -> Void, end: @escaping () -> Void,
        hide: (() -> Void)? = nil
    ) {
        if model.phone !== phone { model.phone = phone }
        if !model.isVisible { model.isVisible = true }
        if model.name != name { model.name = name }
        if model.number != number { model.number = number }
        if model.startedAt != startedAt { model.startedAt = startedAt }
        if model.audio != audio { model.audio = audio }
        if model.canHide != (hide != nil) { model.canHide = hide != nil }
        if model.ready != ready { model.ready = ready }
        if model.pending != pending { model.pending = pending }
        self.message = message
        self.end = end
        self.hide = hide
        let window: NSPanel
        if let panel {
            window = panel
        } else {
            window = NSPanel(
                contentRect: NSRect(
                    x: 0, y: 0, width: RelayMetrics.Size.callHUDIdealWidth, height: RelayMetrics.Size.largeRow),
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            window.level = .floating
            window.isFloatingPanel = true
            window.worksWhenModal = true
            window.hidesOnDeactivate = false
            window.isReleasedWhenClosed = false
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = true
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window.isMovableByWindowBackground = true
            CallPanelLayout.host(
                InCallHUD(
                    model: model,
                    message: { [weak self] in self?.message?() }, end: { [weak self] in self?.end?() },
                    hide: { [weak self] in self?.hide?() }
                )
                .productLocalization(), in: window, minWidth: RelayMetrics.Size.callHUDMinWidth,
                idealWidth: RelayMetrics.Size.callHUDIdealWidth, maxWidth: RelayMetrics.Size.callHUDMaxWidth,
                anchor: .bottomRight)
            panel = window
        }
        window.title = L10n.render("통화 중")
        if !window.isVisible {
            CallPanelLayout.place(window, at: .bottomRight)
            window.orderFront(nil)
        }
    }

    func dismiss() {
        if model.isVisible { model.isVisible = false }
        panel?.orderOut(nil)
        message = nil
        end = nil
        hide = nil
    }
}

@MainActor private final class InCallHUDModel: ObservableObject {
    @Published var phone: ProductPhoneModel?
    @Published var isVisible = false
    @Published var name: String?
    @Published var number: String?
    @Published var startedAt: Date?
    @Published var audio = CallActiveAudio.phone
    @Published var canHide = false
    @Published var ready = false
    @Published var pending = false
}

private struct InCallHUD: View {
    @ObservedObject var model: InCallHUDModel
    let message: () -> Void
    let end: () -> Void
    let hide: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
            HStack(spacing: RelayMetrics.Spacing.xs) {
                Circle().fill(RelayStatusColor.success).frame(
                    width: RelayMetrics.Size.callStatusDot, height: RelayMetrics.Size.callStatusDot
                ).accessibilityHidden(true)
                Text(model.startedAt == nil ? L10n.render("폰에서 통화 진행 중") : L10n.render("통화 중")).font(.headline)
                Spacer()
                if model.isVisible, let startedAt = model.startedAt {
                    TimelineView(.periodic(from: startedAt, by: CallPanelTiming.elapsedInterval)) { context in
                        Text(RelayFormat.duration(context.date.timeIntervalSince(startedAt)))
                            .monospacedDigit().foregroundStyle(.secondary)
                            .accessibilityLabel(L10n.render("통화 시간"))
                            .accessibilityValue(RelayFormat.duration(context.date.timeIntervalSince(startedAt)))
                    }
                }
                if model.canHide {
                    Button(action: hide) { Image(systemName: "eye.slash") }
                        .buttonStyle(.borderless).foregroundStyle(.secondary)
                        .help(L10n.render("이 전화 숨기기")).accessibilityLabel(L10n.render("이 전화 숨기기"))
                }
            }
            Text(
                model.name?.callPanelNonEmpty ?? model.number?.callPanelNonEmpty.map {
                    RecentGroup.displayNumber($0, country: nil)
                } ?? L10n.render("통화 상대")
            )
            .font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            Label(model.audio.line, systemImage: model.audio.symbol)
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: RelayMetrics.Spacing.m) {
                let hasRecipient = CallPanelSession.messageNumber(model.number) != nil
                Button(L10n.render("문자 보내기"), action: message).frame(maxWidth: .infinity)
                    .disabled(!hasRecipient)
                    .help(hasRecipient ? L10n.render("문자 보내기") : L10n.render("문자를 보낼 전화번호가 없어요"))
                Button(action: end) {
                    HStack {
                        if model.pending { ProgressView().controlSize(.small) }
                        Text(L10n.render("통화 종료"))
                    }.frame(maxWidth: .infinity)
                }.buttonStyle(RelayActionButtonStyle(prominent: true)).environment(
                    \.relayActionFill, RelayStatusColor.dangerFill
                ).disabled(!model.ready)
            }.controlSize(.regular)
            if model.isVisible, let phone = model.phone {
                CallCommandStatusLine(
                    model: phone, showsProgress: false,
                    fallback: !model.ready && !model.pending ? L10n.render("폰에서 통화를 종료할 수 있어요.") : nil)
            }
        }.padding(RelayMetrics.Spacing.xl)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.panel))
    }
}
