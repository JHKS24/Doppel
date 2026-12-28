import AndroidRelayCore
import AppKit
import SwiftUI

extension RelayMetrics.Size {
    static let guidePanelMinWidth: CGFloat = 320
    static let guidePanelIdealWidth: CGFloat = 340
    static let guidePanelMaxWidth: CGFloat = 380
    static let guideStepIndicator: CGFloat = 20
    static let guidePanelChromeHeight: CGFloat = 220
}

struct GuideOverlayActions {
    let later: () -> Void
    let suppress: (() -> Void)?
    let close: () -> Void
    let openSettings: () -> Void
}

@MainActor protocol GuideOverlayPresenting: AnyObject {
    func show(_ model: GuideOverlayModel, activate: Bool, actions: GuideOverlayActions)
    func hide()
}

@MainActor func announceGuide(_ text: String) {
    NSAccessibility.post(
        element: NSApp as Any, notification: .announcementRequested,
        userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
}

@MainActor @discardableResult
func clearPasteboard(ifStillHolding value: String, pasteboard: NSPasteboard = .relay) -> Bool {
    guard pasteboard.string(forType: .string) == value else { return false }
    pasteboard.clearContents()
    return true
}

@MainActor final class GuidePanelSpace: ObservableObject {
    @Published var stepsMaxHeight: CGFloat = 480
}

@MainActor final class GuideOverlayPresenter: GuideOverlayPresenting {
    private var panel: GuideOverlayPanel?
    private var shownModel: ObjectIdentifier?
    private let preferences: ProductPreferences
    private let space = GuidePanelSpace()
    private var screenObserver: NSObjectProtocol?
    init(preferences: ProductPreferences) { self.preferences = preferences }

    func show(_ model: GuideOverlayModel, activate: Bool, actions: GuideOverlayActions) {
        let panel = panel ?? makePanel()
        let appearing = !panel.isVisible
        if shownModel != ObjectIdentifier(model) {
            shownModel = ObjectIdentifier(model)
            panel.title = model.title
            panel.onCancel = actions.close
            measure(panel)
            CallPanelLayout.host(
                GuideOverlayView(model: model, actions: actions, prefs: preferences, space: space)
                    .productLocalization(),
                in: panel, minWidth: RelayMetrics.Size.guidePanelMinWidth,
                idealWidth: RelayMetrics.Size.guidePanelIdealWidth,
                maxWidth: RelayMetrics.Size.guidePanelMaxWidth, anchor: .topRight)
            CallPanelLayout.place(panel, at: .topRight)
        }
        if activate { panel.makeKeyAndOrderFront(nil) } else if appearing { panel.orderFrontRegardless() }
        if appearing { announceGuide(model.title + ". " + model.summary) }
    }

    func hide() { panel?.orderOut(nil) }

    private func redock() {
        guard let panel else { return }
        measure(panel)
        CallPanelLayout.place(panel, at: .topRight)
    }

    private func measure(_ panel: NSPanel) {
        guard let visible = (panel.screen ?? NSScreen.main)?.visibleFrame else { return }
        space.stepsMaxHeight = max(
            1,
            visible.height - 2 * RelayMetrics.Spacing.xxl - RelayMetrics.Size.guidePanelChromeHeight)
    }

    private func makePanel() -> GuideOverlayPanel {
        let value = GuideOverlayPanel(
            contentRect: NSRect(
                x: 0, y: 0, width: RelayMetrics.Size.guidePanelIdealWidth,
                height: RelayMetrics.Size.largeRow), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
            defer: false)
        value.isFloatingPanel = true
        value.level = .floating
        value.hidesOnDeactivate = false
        value.isReleasedWhenClosed = false
        value.isOpaque = false
        value.backgroundColor = .clear
        value.hasShadow = true
        value.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel = value
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.redock() }
        }
        return value
    }
}

@MainActor final class GuideOverlayPanel: NSPanel {
    var onCancel: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
            let selector: Selector? =
                switch event.charactersIgnoringModifiers {
                case "v": #selector(NSText.paste(_:))
                case "c": #selector(NSText.copy(_:))
                case "x": #selector(NSText.cut(_:))
                case "a": #selector(NSText.selectAll(_:))
                default: nil
                }
            if let selector, NSApp.sendAction(selector, to: nil, from: self) { return true }
        }
        return super.performKeyEquivalent(with: event)
    }
}

struct GuideOverlayView: View {
    @ObservedObject var model: GuideOverlayModel
    let actions: GuideOverlayActions
    @ObservedObject var prefs: ProductPreferences
    @ObservedObject var space: GuidePanelSpace
    @State private var expanded: String?

    var body: some View { styledBody.buttonStyle(RelayActionButtonStyle()) }

    @ViewBuilder private var styledBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(RelayMetrics.Spacing.xl)
            Divider()
            stepsList
                .frame(maxHeight: space.stepsMaxHeight)
                .hidden()
                .accessibilityHidden(true)
                .overlay { ScrollView { stepsList }.scrollBounceBehavior(.basedOnSize) }
            Divider()
            footer.padding(.horizontal, RelayMetrics.Spacing.xl).padding(.vertical, RelayMetrics.Spacing.l)
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.panel))
        .overlay(RoundedRectangle(cornerRadius: RelayMetrics.Radius.panel).strokeBorder(.primary.opacity(0.1)))
        .accentColor(prefs.policy.accentColor.color)
        .onChange(of: model.currentStep?.id) { _, _ in expanded = nil }
    }

    private var stepsList: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
            ForEach(model.numberedSteps, id: \.step.id) { number, step in
                GuideStepRow(
                    number: number, step: step, expanded: isExpanded(step),
                    toggle: {
                        expanded = isExpanded(step) && step.id != model.currentStep?.id ? nil : step.id
                        announceGuide(
                            step.spokenTitle(number: number) + ", "
                                + (isExpanded(step) ? L10n.render("펼쳐짐") : L10n.render("접힘")))
                    },
                    perform: { model.perform(step.id, $0) }, submit: { model.submit(step.id, $0, $1) })
            }
        }.padding(RelayMetrics.Spacing.m)
    }

    private func isExpanded(_ step: GuideStep) -> Bool {
        expanded.map { $0 == step.id } ?? (step.id == model.currentStep?.id)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: RelayMetrics.Spacing.l) {
            Image(systemName: model.isComplete ? "checkmark.seal.fill" : "point.3.connected.trianglepath.dotted")
                .font(.title2).foregroundStyle(model.isComplete ? RelayStatusColor.success : Color.accentColor)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                Text(model.title).font(.headline).fixedSize(horizontal: false, vertical: true)
                Text(model.summary).font(.callout).foregroundStyle(.secondary).fixedSize(
                    horizontal: false, vertical: true)
                if !model.note.isEmpty {
                    Text(model.note).font(.caption).foregroundStyle(.secondary).fixedSize(
                        horizontal: false, vertical: true)
                }
                HStack(spacing: RelayMetrics.Spacing.m) {
                    ProgressView(value: Double(model.completedCount), total: Double(max(1, model.requiredCount)))
                        .progressViewStyle(.linear)
                    Text(L10n.render("\(model.completedCount)/\(model.requiredCount) 단계")).font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary).fixedSize()
                }.padding(.top, RelayMetrics.Spacing.xs)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(L10n.render("진행 상황"))
                    .accessibilityValue(L10n.render("\(model.completedCount)/\(model.requiredCount) 단계"))
            }
            Spacer(minLength: 0)
            if model.isChecking {
                ProgressView().controlSize(.small).accessibilityLabel(L10n.render("확인하는 중"))
            }
            Button(action: actions.close) {
                Image(systemName: "xmark").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .frame(width: RelayMetrics.Size.iconMedium, height: RelayMetrics.Size.iconMedium).contentShape(
                        Rectangle())
            }.buttonStyle(.plain).help(L10n.render("닫기")).accessibilityLabel(L10n.render("닫기"))
        }
    }

    private var footer: some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            Spacer(minLength: 0)
            Button(L10n.render("가이드 설정"), action: actions.openSettings).buttonStyle(RelayActionButtonStyle())
                .help(L10n.render("설정에서 가이드를 켜거나 끌 수 있어요."))
            if model.isComplete {
                Button(L10n.render("닫기"), action: actions.close).buttonStyle(RelayActionButtonStyle(prominent: true))
            } else {
                if let suppress = actions.suppress {
                    Button(L10n.render("다시 알리지 않음"), action: suppress)
                        .help(L10n.render("설정에서 가이드를 다시 켤 때까지 이 안내를 보여 주지 않아요."))
                }
                Button(L10n.render("나중에"), action: actions.later)
                    .help(L10n.render("앱을 다시 열 때까지 이 안내를 숨겨요."))
            }
        }.controlSize(.small)
    }
}

private struct GuideStepRow: View {
    let number: Int?
    let step: GuideStep
    let expanded: Bool
    let toggle: () -> Void
    let perform: (String) -> Void
    let submit: (String, String) -> Task<Bool, Never>?

    private var isActive: Bool { step.state != .done && step.state != .pending }

    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
            Button(action: toggle) {
                HStack(spacing: RelayMetrics.Spacing.m) {
                    indicator
                    Text(step.title).font(.callout.weight(isActive ? .semibold : .regular))
                        .foregroundStyle(step.state == .pending ? .secondary : .primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityLabel(step.spokenTitle(number: number))
                .accessibilityValue(
                    (step.optional ? "" : stateLabel + ", ") + (expanded ? L10n.render("펼쳐짐") : L10n.render("접힘"))
                )
                .accessibilityHint(isActive ? "" : expanded ? L10n.render("단계 설명을 접어요.") : L10n.render("단계 설명을 펼쳐요."))
            if expanded {
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
                    if !step.detail.isEmpty {
                        Text(step.detail).font(.caption).foregroundStyle(.secondary).fixedSize(
                            horizontal: false, vertical: true)
                    }
                    if case .failed(let message) = step.state {
                        Label(message, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(
                            RelayStatusColor.warning
                        )
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(L10n.render("문제: \(message)"))
                    }
                    ForEach(Array(step.accessories.enumerated()), id: \.offset) { _, accessory in
                        GuideAccessoryView(accessory: accessory, submit: submit)
                    }
                    if !step.actions.isEmpty {
                        HStack(spacing: RelayMetrics.Spacing.m) {
                            Spacer(minLength: 0)
                            ForEach(step.actions) { action in
                                if action.prominent {
                                    Button(action.title) { perform(action.id) }.buttonStyle(
                                        RelayActionButtonStyle(prominent: true)
                                    ).disabled(!action.enabled)
                                } else {
                                    Button(action.title) { perform(action.id) }.disabled(!action.enabled)
                                }
                            }
                        }.controlSize(.small)
                    }
                }.padding(.leading, RelayMetrics.Size.guideStepIndicator + RelayMetrics.Spacing.m)
            }
        }
        .padding(RelayMetrics.Spacing.m)
        .background(
            isActive ? Color.accentColor.opacity(0.08) : Color.clear,
            in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium))
    }

    private var stateLabel: String {
        switch step.state {
        case .done: L10n.render("완료")
        case .current: L10n.render("지금 할 단계")
        case .failed: L10n.render("문제 있음")
        case .pending: L10n.render("대기")
        }
    }

    @ViewBuilder private var indicator: some View {
        let size = RelayMetrics.Size.guideStepIndicator
        switch (number, step.state) {
        case (nil, _):
            Image(systemName: "info.circle").font(.system(size: size)).foregroundStyle(.secondary)
                .frame(width: size, height: size).accessibilityHidden(true)
        case (_, .done):
            Image(systemName: "checkmark.circle.fill").font(.system(size: size))
                .frame(width: size, height: size).foregroundStyle(RelayStatusColor.success).accessibilityHidden(true)
        case (_, .failed):
            Image(systemName: "exclamationmark.circle.fill").font(.system(size: size))
                .frame(width: size, height: size).foregroundStyle(RelayStatusColor.warning).accessibilityHidden(true)
        case (let number?, .current):
            Text(verbatim: "\(number)").font(.caption.weight(.bold)).foregroundStyle(.primary)
                .frame(width: size, height: size)
                .background(Color.accentColor.opacity(0.15), in: Circle())
                .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: 2)).accessibilityHidden(true)
        case (let number?, .pending):
            Text(verbatim: "\(number)").font(.caption).foregroundStyle(.secondary)
                .frame(width: size, height: size).overlay(Circle().strokeBorder(.secondary.opacity(0.5)))
                .accessibilityHidden(true)
        }
    }
}

private struct GuideAccessoryView: View {
    let accessory: GuideStep.Accessory
    let submit: (String, String) -> Task<Bool, Never>?
    @State private var text = ""
    @State private var copied = false
    @State private var noClipboardText = false

    var body: some View {
        switch accessory {
        case .copyValue(let label, let value):
            HStack(spacing: RelayMetrics.Spacing.m) {
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                    Text(label).font(.caption2).foregroundStyle(.secondary)
                    Text(verbatim: value).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                }
                Spacer(minLength: 0)
                Button(copied ? L10n.render("복사됨") : L10n.render("복사")) {
                    NSPasteboard.relay.clearContents()
                    NSPasteboard.relay.setString(value, forType: .string)
                    copied = true
                    announceGuide(L10n.render("복사됨"))
                }.controlSize(.small).accessibilityLabel(L10n.render("\(label) 복사"))
            }
            .padding(RelayMetrics.Spacing.m)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.small))
            .task(id: copied) {
                guard copied else { return }
                try? await Task.sleep(for: .seconds(2))
                copied = false
            }
        case .entry(let id, let placeholder, let submitTitle, let secure, let initial):
            VStack(alignment: .trailing, spacing: RelayMetrics.Spacing.m) {
                Group {
                    if secure { SecureField(placeholder, text: $text) } else { TextField(placeholder, text: $text) }
                }.textFieldStyle(.roundedBorder).onSubmit(send).accessibilityLabel(placeholder)
                HStack(spacing: RelayMetrics.Spacing.m) {
                    Spacer(minLength: 0)
                    if secure {
                        if noClipboardText {
                            Text(L10n.render("클립보드에 텍스트가 없어요")).font(.caption).foregroundStyle(.secondary)
                        }
                        Button(L10n.render("클립보드에서 붙여넣기")) {
                            guard let value = NSPasteboard.relay.string(forType: .string),
                                !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            else {
                                noClipboardText = true
                                announceGuide(L10n.render("클립보드에 텍스트가 없어요"))
                                return
                            }
                            noClipboardText = false
                            guard let work = submit(id, value) else { return }
                            Task { @MainActor in if await work.value { clearPasteboard(ifStillHolding: value) } }
                        }
                    }
                    Button(submitTitle, action: send).buttonStyle(RelayActionButtonStyle(prominent: true))
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }.controlSize(.small)
            }
            .onAppear { if text.isEmpty, !secure { text = initial } }
        }
    }

    private func send() {
        guard case .entry(let id, _, _, let secure, _) = accessory,
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return }
        _ = submit(id, text)
        if secure { text = "" }
    }
}
