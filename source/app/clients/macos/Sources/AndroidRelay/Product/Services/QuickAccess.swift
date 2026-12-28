import AndroidRelayCore
import AppKit
import Carbon
import Combine
import SwiftUI

@MainActor public final class QuickAccess: ObservableObject {
    @Published private(set) var registrationProblem: String?
    private var key: EventHotKeyRef?
    private var doppKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var observer: NSObjectProtocol?
    private let root: ProductRoot
    private var panel: NSPanel?
    private let input = QuickDialInput()
    private var registeredPreset: String?
    public init(root: ProductRoot) { self.root = root }
    static let signature: OSType = 0x4152_4C59

    public static var shortcutDisplay: String {
        displayString(for: UserDefaults.standard.string(forKey: "quick.modifier") ?? "controlOption")
    }
    static func displayString(for preset: String) -> String { preset == "commandShift" ? "⌘⇧Space" : "⌃⌥Space" }

    public func install() {
        guard !root.isPhone, handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let pointer = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, context in
                guard let context else { return OSStatus(eventNotHandledErr) }
                let access = Unmanaged<QuickAccess>.fromOpaque(context).takeUnretainedValue()
                if HelperHotKey.matches(event, signature: QuickAccess.signature) {
                    Task { @MainActor in access.toggle() }
                } else if HelperHotKey.matches(event, signature: HelperHotKey.signature) {
                    Task { @MainActor in HelperPanelPresenter.shared.toggle(root: access.root, from: .shortcut) }
                } else {
                    return OSStatus(eventNotHandledErr)
                }
                return noErr
            }, 1, &spec, pointer, &handler)
        let dopp = EventHotKeyID(signature: HelperHotKey.signature, id: 1)
        RegisterEventHotKey(
            UInt32(kVK_ANSI_Slash), UInt32(cmdKey | optionKey), dopp, GetApplicationEventTarget(), 0, &doppKey)
        register()
        observer = Self.observePreferenceChanges { [weak self] in self?.register() }
    }

    static func observePreferenceChanges(
        in center: NotificationCenter = .default,
        perform action: @escaping @MainActor @Sendable () -> Void
    ) -> NSObjectProtocol {
        center.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: nil) { _ in
            Task { @MainActor in action() }
        }
    }

    func register() {
        let preset = UserDefaults.standard.string(forKey: "quick.modifier") ?? "controlOption"
        guard registeredPreset != preset else { return }
        if let key { UnregisterEventHotKey(key) }
        key = nil
        registeredPreset = preset
        let modifiers: UInt32 = preset == "commandShift" ? UInt32(cmdKey | shiftKey) : UInt32(controlKey | optionKey)
        let id = EventHotKeyID(signature: Self.signature, id: 1)
        let status = RegisterEventHotKey(UInt32(kVK_Space), modifiers, id, GetApplicationEventTarget(), 0, &key)
        registrationProblem = status == noErr ? nil : L10n.render("‘전화 또는 문자’ 단축키를 등록하지 못했어요. 설정에서 다른 조합을 선택해 주세요.")
    }

    func toggle() {
        if let panel, panel.isVisible { panel.orderOut(nil) } else { showPanel() }
    }

    public func showPanel(query: String = "") {
        if root.externalPhoneLinks.pendingDial?.number != query { root.externalPhoneLinks.discardPendingDial() }
        input.query = query
        input.presentationID += 1
        input.isPresented = true
        if let panel {
            panel.title = L10n.render("전화 또는 문자")
            CallPanelLayout.place(panel, at: .center, on: NSScreen.main)
            panel.makeKeyAndOrderFront(nil)
            CloseCoordinator.shared.shown(panel)
            return
        }
        let value = QuickPanel(
            contentRect: NSRect(
                x: 0, y: 0, width: RelayMetrics.Size.quickDialIdealWidth, height: RelayMetrics.Size.largeRow),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        value.title = L10n.render("전화 또는 문자")
        value.isFloatingPanel = true
        value.level = .floating
        value.hidesOnDeactivate = false
        value.isReleasedWhenClosed = false
        value.isOpaque = false
        value.backgroundColor = .clear
        value.hasShadow = true
        value.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        value.commandReturn = { [weak input] in input?.messageRequest += 1 }
        value.didHide = { [weak input, weak root, weak value] in
            input?.isPresented = false
            if let value { CloseCoordinator.shared.hidden(value) }
            root?.externalPhoneLinks.discardPendingDial()
        }
        CallPanelLayout.host(
            QuickPanelContent(
                root: root, input: input,
                close: { [weak value] in value?.orderOut(nil) }
            ).environmentObject(root.preferences).productLocalization(),
            in: value, minWidth: RelayMetrics.Size.quickDialMinWidth, idealWidth: RelayMetrics.Size.quickDialIdealWidth,
            maxWidth: RelayMetrics.Size.quickDialMaxWidth, anchor: .center)
        CallPanelLayout.place(value, at: .center, on: NSScreen.main)
        panel = value
        value.makeKeyAndOrderFront(nil)
        CloseCoordinator.shared.register(value, as: .quickDial) { [weak value] in value?.orderOut(nil) }
    }
}

@MainActor private final class QuickDialInput: ObservableObject {
    @Published var isPresented = false
    @Published var query = ""
    @Published var presentationID = 0
    @Published var messageRequest = 0
}

@MainActor private final class QuickPanel: NSPanel {
    var commandReturn: (() -> Void)?
    var didHide: (() -> Void)?
    override func orderOut(_ sender: Any?) {
        super.orderOut(sender)
        didHide?()
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { orderOut(nil) }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if [36, 76].contains(event.keyCode),
            event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
            (firstResponder as? NSTextView)?.hasMarkedText() != true
        {
            commandReturn?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

private struct QuickPanelContent: View {
    let root: ProductRoot
    @ObservedObject var input: QuickDialInput
    let close: () -> Void
    var body: some View { styledBody.buttonStyle(RelayActionButtonStyle()) }

    @ViewBuilder private var styledBody: some View {
        if input.isPresented { QuickView(root: root, input: input, close: close) }
    }
}

private struct QuickView: View {
    let root: ProductRoot
    @ObservedObject var input: QuickDialInput
    let close: () -> Void
    @ObservedObject private var model: ProductPhoneModel
    @ObservedObject private var service: ProductService
    @ObservedObject private var links: ExternalPhoneLinks
    @State private var resultsHeight = RelayMetrics.Size.quickDialEmptyHeight
    @State private var selection = QuickDialSelection()
    @State private var feedback = QuickDialFeedback()
    @AppStorage("quick.modifier") private var modifier = "controlOption"

    init(root: ProductRoot, input: QuickDialInput, close: @escaping () -> Void) {
        self.root = root
        self.input = input
        self.close = close
        model = root.phone
        service = root.service
        links = root.externalPhoneLinks
    }

    private var candidates: [QuickDialCandidate] {
        model.quickDialCandidates(query: input.query)
    }
    private var disabledReason: String? {
        if !service.allows(.calls) { return L10n.render("휴대폰을 연결하고 전화 기능을 켜 주세요.") }
        if model.callState.hasLiveCall { return L10n.render("통화가 끝나면 다시 걸 수 있어요.") }
        if model.callState.dialReady != true {
            return CallReadinessNotice.current(
                callsAllowed: true, state: model.callState, capabilities: service.status?.callCapabilities)?.message
                ?? L10n.render("휴대폰에서 '전화 걸기' 권한을 켜 주세요.")
        }
        if feedback.waitingForCall { return L10n.render("휴대폰에서 전화 연결을 기다리는 중이에요.") }
        if model.callActionPending || model.preparingMacAudio { return L10n.render("전화 응답을 기다리는 중") }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: RelayMetrics.Spacing.l) {
                Image(systemName: "phone").font(.title3).foregroundStyle(.secondary).accessibilityHidden(true)
                QuickDialSearchField(
                    text: $input.query, focusRevision: input.presentationID,
                    move: { selection.move($0, in: candidates) }, submit: submit, close: close
                )
                .frame(minHeight: RelayMetrics.Size.compactRow)
                if links.pendingDial == nil {
                    Text(L10n.render("↩ 휴대폰으로 걸기")).font(.caption).foregroundStyle(.secondary)
                }
            }.padding(.horizontal, RelayMetrics.Spacing.xl).padding(.vertical, RelayMetrics.Spacing.xl)
            Divider()
            ScrollViewReader { proxy in
                let rows = candidates
                let selectedID = selection.selected(in: rows)?.id
                ScrollView {
                    LazyVStack(spacing: RelayMetrics.Spacing.xxs) {
                        ForEach(rows) { candidate in
                            row(candidate, selected: candidate.id == selectedID).id(candidate.id)
                        }
                        if rows.isEmpty {
                            Text(
                                input.query.isEmpty
                                    ? L10n.render("이름이나 번호를 입력해 전화를 걸거나 문자를 보낼 수 있어요.")
                                    : L10n.render("일치하는 연락처가 없어요. 번호를 입력해 주세요.")
                            )
                            .foregroundStyle(.secondary).frame(
                                maxWidth: .infinity, minHeight: RelayMetrics.Size.quickDialEmptyHeight)
                        }
                    }.padding(RelayMetrics.Spacing.m)
                        .background {
                            GeometryReader { proxy in
                                Color.clear.preference(key: QuickDialResultsSize.self, value: proxy.size)
                            }
                        }
                }.frame(height: min(resultsHeight, RelayMetrics.Size.quickDialResultsMaxHeight))
                    .onPreferenceChange(QuickDialResultsSize.self) { size in
                        if size.height > 0 { resultsHeight = size.height }
                    }
                    .onChange(of: selection.selectedID) { _, id in if let id { proxy.scrollTo(id) } }
            }
            if let intent = links.pendingDial {
                Divider()
                QuickDialLinkConfirmation(
                    state: linkState(intent), busy: feedback.isBusy,
                    cancel: { links.discardPendingDial() }, call: { confirmLink(intent, number: $0) })
            }
            if let confirmation = selection.confirmation {
                Divider()
                HStack(spacing: RelayMetrics.Spacing.l) {
                    Text(confirmation.confirmation).font(.callout).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button(L10n.render("취소")) { selection.cancelConfirmation() }
                    Button(L10n.render("휴대폰으로 걸기")) { dial(confirmation) }
                        .buttonStyle(RelayActionButtonStyle(prominent: true)).disabled(
                            feedback.isBusy || disabledReason != nil)
                }.padding(RelayMetrics.Spacing.l)
            }
            if let message = feedback.error ?? feedback.status ?? disabledReason {
                HStack(spacing: RelayMetrics.Spacing.m) {
                    if feedback.isBusy || feedback.isChecking {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: feedback.error == nil ? "info.circle" : "exclamationmark.circle")
                    }
                    Text(message).font(.caption).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if let requestID = feedback.checkableRequestID, !feedback.isChecking {
                        Button(L10n.render("결과 확인")) { checkDial(requestID) }.controlSize(.small)
                    }
                }.foregroundStyle(feedback.error == nil ? Color.secondary : RelayStatusColor.danger).padding(
                    .horizontal, RelayMetrics.Spacing.xl
                ).padding(.vertical, RelayMetrics.Spacing.m)
            }
            Divider()
            HStack(spacing: RelayMetrics.Spacing.m) {
                Image(systemName: "headphones").accessibilityHidden(true)
                Text(L10n.render("전화는 휴대폰이 걸어요. 통화 소리는 휴대폰의 통화 오디오 설정을 따라요."))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(QuickAccess.displayString(for: modifier)).fixedSize().padding(.horizontal, RelayMetrics.Spacing.xs)
                    .overlay(RoundedRectangle(cornerRadius: RelayMetrics.Radius.small).stroke(.secondary.opacity(0.3)))
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, RelayMetrics.Spacing.xl).padding(
                .vertical, RelayMetrics.Spacing.l)
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.panel))
        .overlay(RoundedRectangle(cornerRadius: RelayMetrics.Radius.panel).strokeBorder(.primary.opacity(0.1)))
        .task(id: input.presentationID) {
            feedback = QuickDialFeedback()
            selection.update(candidates, reset: true)
            await model.refreshContacts()
            guard !Task.isCancelled else { return }
            if service.allows(.calls) { await model.refreshCalls() }
        }
        .onChange(of: input.query) { _, _ in
            feedback.clearMessage(keepingLookup: true)
            selection.update(candidates, reset: true)
        }
        .onChange(of: candidates) { _, rows in selection.update(rows) }
        .onChange(of: input.messageRequest) { _, _ in submit(true) }
        .onChange(of: service.identityEpoch) { _, _ in
            feedback = QuickDialFeedback()
            selection.update(candidates, reset: true)
        }
        .onChange(of: model.callState.state) { _, state in
            if feedback.waitingForCall, state == .active {
                feedback = QuickDialFeedback()
                close()
            }
        }
    }

    private func row(_ candidate: QuickDialCandidate, selected: Bool) -> some View {
        HStack(spacing: RelayMetrics.Spacing.l) {
            Button {
                selection.select(candidate)
            } label: {
                HStack(spacing: RelayMetrics.Spacing.l) {
                    ZStack {
                        Circle().fill(selected ? Color.white.opacity(0.2) : Color.accentColor.opacity(0.12))
                        if let name = candidate.name?.callPanelNonEmpty {
                            Text(String(name.prefix(1))).fontWeight(.semibold)
                        } else {
                            Image(systemName: candidate.source == .missed ? "phone.arrow.down.left" : "phone")
                        }
                    }.frame(width: RelayMetrics.Size.avatar, height: RelayMetrics.Size.avatar).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                        Text(candidate.title).font(.body.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                        Text(candidate.detail).font(.caption).opacity(0.85).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
            Button(L10n.render("전화")) { requestCall(candidate) }.disabled(disabledReason != nil || feedback.isBusy)
                .help(L10n.render("휴대폰으로 걸기"))
            Button(L10n.render("문자")) { message(candidate) }.help(L10n.render("문자 보내기 (⌘Return)"))
        }.buttonStyle(RelayActionButtonStyle()).controlSize(.small)
            .foregroundStyle(selected ? Color.white : Color.primary).padding(.horizontal, RelayMetrics.Spacing.l)
            .padding(.vertical, RelayMetrics.Spacing.m)
            .background(
                selected ? Color.accentColor : Color.clear,
                in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium)
            )
            .contextMenu {
                Button(L10n.render("휴대폰으로 걸기")) { requestCall(candidate) }.disabled(
                    disabledReason != nil || feedback.isBusy)
                Button(L10n.render("문자 보내기")) { message(candidate) }
            }
    }

    private func submit(_ asMessage: Bool) {
        if asMessage {
            guard let candidate = selection.selected(in: candidates) else {
                feedback.error = L10n.render("연락처를 선택하거나 전화번호를 입력해 주세요.")
                return
            }
            message(candidate)
            return
        }
        guard !feedback.isBusy else { return }
        if let confirmation = selection.confirmation {
            dial(confirmation)
            return
        }
        if links.pendingDial != nil { return }
        guard let candidate = selection.selected(in: candidates) else {
            feedback.error = L10n.render("연락처를 선택하거나 전화번호를 입력해 주세요.")
            return
        }
        requestCall(candidate)
    }
    private func requestCall(_ candidate: QuickDialCandidate) {
        guard !feedback.isBusy else { return }
        guard disabledReason == nil else {
            feedback.error = nil
            return
        }
        guard CallDialGrammar.normalize(candidate.number) != nil else {
            feedback.error = L10n.render("전화번호를 확인해 주세요.")
            return
        }
        links.discardPendingDial()
        selection.confirm(candidate)
        feedback.clearMessage()
    }
    private func message(_ candidate: QuickDialCandidate) {
        guard PhoneRecipient.validated(candidate.number) != nil else {
            feedback.error = L10n.render("이름을 선택하거나 올바른 전화번호를 입력해 주세요.")
            return
        }
        guard service.allows(.messages) else {
            feedback.error = L10n.render("문자를 쓰려면 폰과 연결돼 있고 문자 기능이 켜져 있어야 해요.")
            return
        }
        root.openMessages(number: candidate.number)
        close()
    }
    private func linkState(_ intent: ExternalPhoneLinks.Dial) -> QuickDialLinkIntent {
        .state(
            intentDevice: intent.device, currentDevice: root.pairings.main?.id, query: input.query,
            blockedReason: disabledReason)
    }
    private func confirmLink(_ intent: ExternalPhoneLinks.Dial, number: String) {
        guard !feedback.isBusy, links.pendingDial == intent else { return }
        let epoch = service.identityEpoch
        let presentationID = input.presentationID
        feedback.begin()
        selection.cancelConfirmation()
        Task { @MainActor in
            guard await links.confirmDial(intent, editedNumber: number) else {
                guard service.identityEpoch == epoch, input.presentationID == presentationID else { return }
                feedback.finish(error: L10n.render("전화를 걸지 않았어요. 번호와 휴대폰을 확인해 주세요."), state: model.callState.state)
                return
            }
            let error = model.callActionError
            guard service.identityEpoch == epoch, input.presentationID == presentationID else { return }
            feedback.finish(
                error: error, state: model.callState.state, outcome: model.callCommandOutcome,
                requestID: model.callCommandRequestID, receiptsAvailable: service.status?.actionReceiptsAvailable)
            if feedback.shouldClose { close() }
        }
    }
    private func checkDial(_ requestID: String) {
        let epoch = service.identityEpoch
        let presentationID = input.presentationID
        feedback.beginCheck()
        Task { @MainActor in
            let result = await model.checkCallCommandReceipt(requestID)
            guard service.identityEpoch == epoch, input.presentationID == presentationID else { return }
            guard model.callCommandRequestID == requestID else {
                if feedback.checkableRequestID == requestID { feedback.clearMessage() }
                return
            }
            feedback.finishCheck(
                result, requestID: requestID, outcome: model.callCommandOutcome, state: model.callState.state)
            if feedback.shouldClose { close() }
        }
    }
    private func dial(_ candidate: QuickDialCandidate) {
        guard !feedback.isBusy else { return }
        guard disabledReason == nil else {
            feedback.error = nil
            return
        }
        guard let number = CallDialGrammar.normalize(candidate.number) else {
            feedback.error = L10n.render("전화번호를 확인해 주세요.")
            return
        }
        let epoch = service.identityEpoch
        let presentationID = input.presentationID
        feedback.begin()
        selection.cancelConfirmation()
        Task { @MainActor in
            guard service.identityEpoch == epoch else { return }
            await model.dial(number: number, name: candidate.name)
            let error = model.callCommandOutcome == .unknown ? nil : model.callActionError
            guard service.identityEpoch == epoch, input.presentationID == presentationID else { return }
            feedback.finish(
                error: error, state: model.callState.state, outcome: model.callCommandOutcome,
                requestID: model.callCommandRequestID, receiptsAvailable: service.status?.actionReceiptsAvailable)
            if feedback.shouldClose { close() }
        }
    }
}

struct HotkeyPreference: View {
    let quickAccess: QuickAccess?
    @AppStorage("quick.modifier") private var modifier = "controlOption"
    var body: some View {
        Picker(L10n.render("전화 또는 문자"), selection: $modifier) {
            Text("⌃⌥Space").tag("controlOption")
            Text("⌘⇧Space").tag("commandShift")
        }
        if let quickAccess { HotkeyRegistrationProblem(quickAccess: quickAccess) }
    }
}

private struct HotkeyRegistrationProblem: View {
    @ObservedObject var quickAccess: QuickAccess
    var body: some View {
        if let problem = quickAccess.registrationProblem {
            Label(problem, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(
                RelayStatusColor.warning)
        }
    }
}

private struct QuickDialResultsSize: PreferenceKey {
    static let defaultValue = CGSize.zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) { value = nextValue() }
}
