import AndroidRelayCore
import AppKit
import Combine
import SwiftUI

@MainActor final class MirrorStartupWindow: NSObject, NSWindowDelegate, ObservableObject {
    @Published var state: MirrorPresentationState = .connecting {
        didSet {
            guard state != oldValue else { return }
            if state == .live { wakeOutcome = nil }
            refreshHost()
        }
    }
    private var wakeOutcome: PhoneWakeOutcome?
    @Published private(set) var host: MirrorHostPresentation
    init(host: MirrorHostPresentation = .resolve(MirrorHostInput(phoneConnected: false))) { self.host = host }
    var action: ((MirrorUIAction) -> Void)?
    var onClose: (() -> Void)?
    private var window: NSWindow?
    private var frame: NSRect?
    private weak var root: ProductRoot?
    private var observers = Set<AnyCancellable>()
    private var requestedByController = false
    private var heldForCommandFailure = false
    private var lastTitle: String?
    private var showing = 0

    func bind(root: ProductRoot) {
        guard self.root !== root else { return }
        self.root = root
        observers.removeAll()
        let changes: [AnyPublisher<Void, Never>] = [
            root.mirror.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            root.$isWakingPhone.map { _ in () }.eraseToAnyPublisher(),
            root.mirror.protection.uiPublication.changes.eraseToAnyPublisher(),
            root.mobileData.uiPublication.changes.eraseToAnyPublisher(),
            root.service.uiPublication.changes.eraseToAnyPublisher(),
            DistributedNotificationCenter.default().publisher(for: AppLanguagePreference.changedNotification)
                .map { _ in () }.eraseToAnyPublisher(),
        ]
        Publishers.MergeMany(changes).receive(on: DispatchQueue.main).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshHost() }
        }.store(in: &observers)
        window?.contentView = content()
        refreshHost()
    }

    func show(title: String, activate: Bool) {
        requestedByController = true
        refreshHost()
        present(title: title, activate: activate)
    }

    func hide() {
        requestedByController = false
        wakeOutcome = nil
        showing &+= 1
        if !heldForCommandFailure { dismiss() }
    }

    func windowWillClose(_ notification: Notification) {
        requestedByController = false
        wakeOutcome = nil
        showing &+= 1
        onClose?()
    }

    func retry() {
        if let fix = host.fix, let root {
            root.performScreenFix(fix)
            return
        }
        if host.retry == .tryPathAgain, let root {
            root.retryScreenPath()
            return
        }
        if host.retry == .repairConnection, let root {
            root.repairScreenRequest()
            return
        }
        action?(.retry)
    }

    func useRelay() {
        guard host.path?.offersRelay == true, let root else { return }
        root.useRelayForScreen()
    }

    func wake() {
        guard let root else {
            action?(.wake)
            return
        }
        guard host.showsWake, !root.isWakingPhone else { return }
        wakeOutcome = nil
        refreshHost()
        let showing = showing
        Task { @MainActor [weak self] in
            let outcome = await root.wakePhoneScreen()
            guard let self, self.showing == showing else { return }
            wakeOutcome = outcome
            refreshHost()
        }
    }

    private func refreshHost() {
        if let root, let window, let lastTitle,
            AppLanguage.allCases.contains(where: { L10n.render("폰", language: $0) == lastTitle })
        {
            let title = root.mirror.startupTitle
            if title != lastTitle {
                self.lastTitle = title
                window.title = title
            }
        }
        var input =
            root.map { MirrorHostInput.current(root: $0, state: state) }
            ?? MirrorHostInput(state: state, phoneConnected: false)
        input.wakeOutcome = wakeOutcome
        let next = MirrorHostPresentation.resolve(input)
        if next != host { host = next }
        guard host.ownsWindow != heldForCommandFailure else { return }
        heldForCommandFailure = host.ownsWindow
        if heldForCommandFailure {
            present(
                title: lastTitle
                    ?? MirrorWindowTitle.make(name: root?.pairings.main?.name, model: nil, covering: false),
                activate: false)
        } else if !requestedByController {
            dismiss()
        }
    }

    private func dismiss() {
        guard let closing = window else { return }
        frame = closing.frame
        window = nil
        closing.orderOut(nil)
        DispatchQueue.main.async { withExtendedLifetime(closing) {} }
    }

    private func present(title: String, activate: Bool) {
        guard NSApp != nil else { return }
        if window == nil {
            let window = NSWindow(
                contentRect: NSRect(
                    x: 0, y: 0,
                    width: RelayMetrics.Size.mirrorStartupWidth, height: RelayMetrics.Size.mirrorStartupHeight),
                styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.contentView = content()
            window.minSize = NSSize(
                width: RelayMetrics.Size.mirrorStartupMinWidth, height: RelayMetrics.Size.mirrorStartupMinHeight)
            if let frame { window.setFrame(frame, display: false) } else { window.center() }
            self.window = window
        }
        lastTitle = title
        window?.title = title
        if activate { window?.makeKeyAndOrderFront(nil) } else { window?.orderFront(nil) }
    }

    private func content() -> NSView {
        if let root { return NSHostingView(rootView: MirrorStartupRoot(model: self, preferences: root.preferences)) }
        return NSHostingView(rootView: MirrorStartupView(model: self).productLocalization())
    }
}

private struct MirrorStartupRoot: View {
    @ObservedObject var model: MirrorStartupWindow
    @ObservedObject var preferences: ProductPreferences
    var body: some View {
        MirrorStartupView(model: model)
            .buttonStyle(RelayActionButtonStyle())
            .productAppearance(preferences.policy.appearance, accent: preferences.policy.accentColor)
            .productLocalization()
    }
}

struct MirrorStartupView: View {
    @ObservedObject var model: MirrorStartupWindow
    var body: some View {
        let host = model.host
        VStack(spacing: RelayMetrics.Spacing.xl) {
            if host.showsProgress {
                ProgressView().accessibilityLabel(host.title)
            } else if host.blocked {
                Image(systemName: "exclamationmark.circle").font(.title).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            Text(host.title).font(.title3.weight(.semibold)).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if host.showsSteps {
                Label(L10n.render("폰과 연결됨"), systemImage: "checkmark.circle.fill").foregroundStyle(.secondary)
                Label(L10n.render("영상 통로 준비 중"), systemImage: "circle.dotted").foregroundStyle(.secondary)
                Label(L10n.render("첫 화면 기다리는 중"), systemImage: "circle").foregroundStyle(.secondary)
            }
            if let detail = host.detail, !detail.isEmpty {
                Text(detail).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !host.lines.isEmpty {
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
                    ForEach(host.lines, id: \.self) { line in
                        Text(line).font(.callout).foregroundStyle(.secondary).fixedSize(
                            horizontal: false, vertical: true)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if host.showsWake, let status = host.wakeStatus {
                VStack(spacing: RelayMetrics.Spacing.xxs) {
                    Text(status).font(.caption).foregroundStyle(.secondary)
                    if let detail = host.wakeStatusDetail {
                        Text(detail).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }.accessibilityElement(children: .combine)
            } else if host.showsWake, let note = host.wakeNote {
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
            if let note = host.pathNote {
                Text(note).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ViewThatFits(in: .horizontal) {
                HStack { actions }.fixedSize(horizontal: true, vertical: false)
                VStack { actions }
            }
        }.padding(RelayMetrics.Spacing.xxxl).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))
    }
    @ViewBuilder private var actions: some View {
        let host = model.host
        if let path = host.path, path.offersRelay {
            if path.suggestion {
                Button(L10n.render("중계 연결 사용")) { model.useRelay() }
                    .help(L10n.render("중계 연결을 선택하면 이 네트워크에서 기억해요."))
            } else {
                Button(L10n.render("중계 연결 사용")) { model.useRelay() }.buttonStyle(
                    RelayActionButtonStyle(prominent: true)
                )
                .help(L10n.render("중계 연결을 선택하면 이 네트워크에서 기억해요."))
            }
        }
        if host.showsWake { Button(L10n.render("폰 깨우기")) { model.wake() }.disabled(host.waking) }
        Button(host.fixTitle ?? host.retryTitle) { model.retry() }
        Button(L10n.render("취소")) { model.onClose?() }.relayCancelAction()
    }
}
