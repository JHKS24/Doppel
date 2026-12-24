import AndroidRelayCore
import AppKit
import Combine
import Intents
import SwiftUI

@MainActor final class IncomingCallPanelController {
    private var panel: IncomingCallPanel?
    private let model = IncomingCallCardModel()
    private let hud = InCallHUDController()
    private var answer: (() -> Void)?
    private var reject: (() -> Void)?
    private var demoDismiss: Task<Void, Never>?
    private var quietDismiss: Task<Void, Never>?
    private var endingDismiss: Task<Void, Never>?
    private var observations = Set<AnyCancellable>()
    private var tracker = CallPanelSessionTracker()
    private var shownSessionID: String?
    var session: CallPanelSession { tracker.session }
    private(set) var isPreview = false

    func trackCalls(from phone: ProductPhoneModel) {
        tracker = phone.callPanelTracker
        if model.phone !== phone { model.phone = phone }
    }

    var isTrackingIncoming: Bool { session.state == .ringing }

    func observe(phone: ProductPhoneModel, service: ProductService, changed: @escaping () -> Void) {
        trackCalls(from: phone)
        guard observations.isEmpty else { return }
        phone.$preparingMacAudio.removeDuplicates()
            .combineLatest(phone.$callActionPending.removeDuplicates(), phone.$callAudioOutcome.removeDuplicates())
            .combineLatest(phone.$subscriptionRosterState.removeDuplicates(), phone.$subscriptions.removeDuplicates())
            .sink { _ in Task { @MainActor in changed() } }.store(in: &observations)
        phone.overlayPreferences.$showForPhoneHandledCalls.removeDuplicates()
            .combineLatest(phone.overlayPreferences.$listenOnMac.removeDuplicates()).dropFirst()
            .sink { _ in Task { @MainActor in changed() } }.store(in: &observations)
        service.$status.removeDuplicates().sink { _ in
            Task { @MainActor in changed() }
        }.store(in: &observations)
    }

    func reconcile(
        state: ProductCallState, context: String, name: String?, number: String?,
        route: CallPanelAudioRoute, callsAllowed: Bool, actionPending: Bool,
        activeCallStartedAt: Date? = nil, activeAudio: CallActiveAudio? = nil,
        showOverlay: Bool = true, hideOverlay: (() -> Void)? = nil,
        message: @escaping () -> Void, end: @escaping () -> Void
    ) -> MissedCallTrace? {
        let missed = tracker.observe(
            state.state, context: context, name: name, number: number,
            phoneSession: model.phone?.callSessionID)
        if (state.isRinging && state.fieldsV2?.identityKnown == false)
            || (state.state == .active && model.phone != nil && number == nil)
        {
            tracker.session.forgetCaller()
        }
        if missed != nil { showEnded() }
        if state.state == .active, callsAllowed, showOverlay {
            hud.show(
                phone: model.phone, name: session.name, number: session.number, startedAt: activeCallStartedAt,
                audio: activeAudio ?? CallActiveAudio(route: route),
                ready: state.controlReady && !actionPending, pending: actionPending, message: message, end: end,
                hide: hideOverlay.map { hideOverlay in
                    { [weak self] in
                        hideOverlay()
                        self?.hud.dismiss()
                    }
                })
        } else {
            hud.dismiss()
        }
        return missed
    }

    func show(
        name: String?, number: String?, photo: Data?, ready: Bool,
        answer: @escaping () -> Void, reject: @escaping () -> Void
    ) {
        show(
            name: name, number: number, photo: photo,
            presentation: IncomingCallPresentation(route: .mac, callsAllowed: true, controlReady: ready),
            answer: answer, reject: reject)
    }

    func show(
        name: String?, number: String?, photo: Data?, presentation: IncomingCallPresentation,
        answer: @escaping () -> Void, reject: @escaping () -> Void
    ) {
        demoDismiss?.cancel()
        demoDismiss = nil
        isPreview = false
        endingDismiss?.cancel()
        endingDismiss = nil
        if model.ended { model.ended = false }
        self.answer = answer
        self.reject = reject
        if session.state == .ringing {
            _ = tracker.observe(.ringing, context: session.context, name: name, number: number)
            if presentation.fields?.identityKnown == false { tracker.session.forgetCaller() }
        }
        if model.name != name { model.name = name }
        if model.number != number { model.number = number }
        if model.photoData != photo {
            model.photoData = photo
            model.photo = photo.flatMap(NSImage.init(data:))
        }
        if model.presentation != presentation { model.presentation = presentation }
        guard session.state != .ringing || !session.ignored else { return }
        let window: IncomingCallPanel
        if let panel {
            window = panel
        } else {
            window = IncomingCallPanel(
                contentRect: NSRect(
                    x: 0, y: 0, width: RelayMetrics.Size.incomingCallIdealWidth, height: RelayMetrics.Size.largeRow),
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            window.isFloatingPanel = true
            window.worksWhenModal = true
            window.hidesOnDeactivate = false
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = true
            window.isReleasedWhenClosed = false
            CallPanelLayout.host(
                IncomingCallCard(
                    model: model, notifications: .shared,
                    answer: { [weak self] in self?.answer?() },
                    reject: { [weak self] in self?.reject?() },
                    ignore: { [weak self] in self?.ignore() }
                ).productLocalization(), in: window,
                minWidth: RelayMetrics.Size.incomingCallMinWidth, idealWidth: RelayMetrics.Size.incomingCallIdealWidth,
                maxWidth: RelayMetrics.Size.incomingCallMaxWidth, anchor: .topRight)
            panel = window
        }
        window.title = L10n.render("수신 전화")
        let showing = CallPanelShowing.decide(
            visible: window.isVisible, shownSession: shownSessionID,
            current: session.sessionID)
        guard showing != .none else { return }
        let quiet = focusIsActive
        window.level = quiet ? .floating : .statusBar
        window.collectionBehavior = quiet ? [.moveToActiveSpace] : [.canJoinAllSpaces, .fullScreenAuxiliary]
        if showing == .present {
            CallPanelLayout.place(window, at: .topRight)
            window.orderFront(nil)
        }
        if session.state == .ringing {
            tracker.session.markShown()
            shownSessionID = session.sessionID
        }
        quietDismiss?.cancel()
        if quiet {
            quietDismiss = Task { [weak self, id = session.sessionID] in
                do { try await Task.sleep(for: CallPanelTiming.focusDismiss) } catch { return }
                guard let self, session.sessionID == id, focusIsActive else { return }
                ignore()
            }
        }
    }

    private var focusIsActive: Bool {
        INFocusStatusCenter.default.authorizationStatus == .authorized
            && INFocusStatusCenter.default.focusStatus.isFocused == true
    }

    private func ignore() {
        if !isPreview { tracker.session.ignore() }
        close()
    }

    func dismiss() {
        guard endingDismiss == nil else { return }
        close()
    }

    private func close() {
        demoDismiss?.cancel()
        demoDismiss = nil
        isPreview = false
        quietDismiss?.cancel()
        quietDismiss = nil
        endingDismiss?.cancel()
        endingDismiss = nil
        panel?.orderOut(nil)
        answer = nil
        reject = nil
    }

    private func showEnded() {
        guard let panel, panel.isVisible, !isPreview else { return }
        answer = nil
        reject = nil
        quietDismiss?.cancel()
        quietDismiss = nil
        if !model.ended { model.ended = true }
        endingDismiss?.cancel()
        endingDismiss = Task { [weak self] in
            do { try await Task.sleep(for: CallEndPresentation.linger) } catch { return }
            self?.endingDismiss = nil
            self?.close()
        }
    }

    func preview() {
        guard session.state != .ringing, session.state != .active else { return }
        show(
            name: L10n.render("통화 상대"), number: nil, photo: nil,
            presentation: IncomingCallPresentation(route: .phone, callsAllowed: true, controlReady: true),
            answer: { [weak self] in self?.dismiss() }, reject: { [weak self] in self?.dismiss() })
        isPreview = true
        demoDismiss = Task { [weak self] in
            do { try await Task.sleep(for: CallPanelTiming.previewDismiss) } catch { return }
            self?.dismiss()
        }
    }
}

@MainActor private final class IncomingCallCardModel: ObservableObject {
    @Published var name: String?
    @Published var number: String?
    @Published var photo: NSImage?
    var photoData: Data?
    @Published var presentation = IncomingCallPresentation(route: .phone, callsAllowed: true, controlReady: false)
    @Published var ended = false
    @Published var phone: ProductPhoneModel?
    var headline: CallHeadline {
        CallHeadline.incoming(name: name, number: number, fields: presentation.fields, simLabel: presentation.simLabel)
    }
    var initial: String? {
        presentation.fields?.identityKnown == false ? nil : name?.callPanelNonEmpty.map { String($0.prefix(1)) }
    }
}

private struct IncomingCallCard: View {
    @ObservedObject var model: IncomingCallCardModel
    @ObservedObject var notifications: RelayUserNotifications
    let answer: () -> Void
    let reject: () -> Void
    let ignore: () -> Void

    var body: some View {
        let headline = model.headline
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.l) {
            HStack(spacing: RelayMetrics.Spacing.l) {
                Group {
                    if let photo = model.photo {
                        Image(nsImage: photo).resizable().scaledToFill()
                    } else {
                        Text(model.initial ?? "")
                            .font(.title3.weight(.semibold)).foregroundStyle(Color.accentColor)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color.accentColor.opacity(0.12))
                            .overlay {
                                if model.initial == nil {
                                    Image(systemName: "person.fill").foregroundStyle(Color.accentColor)
                                }
                            }
                    }
                }.frame(width: RelayMetrics.Size.largeRow, height: RelayMetrics.Size.largeRow).clipShape(Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                    Text(headline.title).font(.headline).fixedSize(horizontal: false, vertical: true)
                    Text(model.ended ? CallEndPresentation.neutral : headline.detail)
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if !model.ended, let note = model.presentation.sim.note {
                        Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(
                            horizontal: false, vertical: true)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                if !model.ended, model.presentation.showsControls {
                    callButton(
                        L10n.render("거절"), symbol: "phone.down.fill", color: RelayStatusColor.danger,
                        enabled: model.presentation.canReject, busy: false, action: reject)
                    callButton(
                        model.presentation.route.answerLabel, symbol: "phone.fill", color: RelayStatusColor.success,
                        enabled: model.presentation.canAnswer, busy: model.presentation.isAnswering, action: answer)
                }
            }
            if !model.ended {
                Divider()
                HStack(alignment: .center, spacing: RelayMetrics.Spacing.m) {
                    if model.presentation.showsControls {
                        Label(model.presentation.incomingLine, systemImage: model.presentation.route.symbol)
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Button(L10n.render("무시"), action: ignore).controlSize(.small)
                        .help(L10n.render("패널만 닫아요. 폰은 계속 울려요."))
                        .keyboardShortcut(.cancelAction)
                }
                if let reason = model.presentation.disabledReason {
                    Text(reason).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let phone = model.phone { CallCommandStatusLine(model: phone, showsProgress: false) }
                if notifications.incomingDelivery == .permissionRequired,
                    let issue = IncomingCallNotificationIssue.current(
                        delivery: .permissionRequired,
                        authorization: notifications.authorization)
                {
                    HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.m) {
                        Image(systemName: "bell.slash").foregroundStyle(.secondary).accessibilityHidden(true)
                        Text(issue.message).font(.caption).foregroundStyle(.secondary).fixedSize(
                            horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button(issue.actionTitle) { IncomingCallNotificationSettings.perform(issue) }.controlSize(
                            .small)
                    }
                }
            }
        }.padding(RelayMetrics.Spacing.xl)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.panel))
            .overlay(RoundedRectangle(cornerRadius: RelayMetrics.Radius.panel).strokeBorder(.primary.opacity(0.1)))
    }

    private func callButton(
        _ title: String, symbol: String, color: Color, enabled: Bool,
        busy: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: RelayMetrics.Spacing.xs) {
                ZStack {
                    Circle().fill(
                        IncomingCallButtonLook.usable(enabled: enabled, busy: busy)
                            ? color : Color.secondary.opacity(0.25))
                    if busy {
                        ProgressView().controlSize(.small).tint(.white)
                    } else {
                        Image(systemName: symbol)
                            .foregroundStyle(
                                IncomingCallButtonLook.usable(enabled: enabled, busy: busy)
                                    ? Color.white : Color.secondary)
                    }
                }.frame(width: RelayMetrics.Size.largeRow, height: RelayMetrics.Size.largeRow)
                Text(title).font(.caption).foregroundStyle(.secondary)
            }.frame(minWidth: RelayMetrics.Size.thumbnail)
        }.buttonStyle(.plain).disabled(!enabled).accessibilityLabel(title).help(title)
    }
}

enum IncomingCallButtonLook {
    static func usable(enabled: Bool, busy: Bool) -> Bool { enabled || busy }
}

@MainActor private final class IncomingCallPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor enum IncomingCallNotificationSettings {
    static func perform(_ issue: IncomingCallNotificationIssue) {
        switch issue {
        case .askPermission:
            Task {
                _ = await RelayUserNotifications.shared.requestAuthorization()
                await RelayUserNotifications.shared.refreshAuthorization()
            }
        case .openSettings:
            let id = Bundle.main.bundleIdentifier ?? RelayIdentity.current.scoped("local.androidrelay.app")
            if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)") {
                NSWorkspace.shared.open(url)
            }
        }
    }
}

enum CallPanelShowing: Equatable {
    case present
    case record
    case none

    static func decide(visible: Bool, shownSession: String?, current: String) -> Self {
        if !visible { return .present }
        return shownSession == current ? .none : .record
    }
}
