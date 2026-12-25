import AndroidRelayCore
import AppKit
import SwiftUI

enum VerificationCodePopupFrame {
    static let height: CGFloat = 40
    static let belowNotch: CGFloat = 6
    static let belowTop: CGFloat = 8

    static func frame(
        width: CGFloat, screenFrame: CGRect, visibleFrame: CGRect,
        topLeftArea: CGRect?, topRightArea: CGRect?
    ) -> CGRect {
        func placed(_ area: CGRect?) -> CGRect? {
            guard let area, !area.isEmpty else { return nil }
            return screenFrame.insetBy(dx: -0.5, dy: -0.5).contains(area)
                ? area : area.offsetBy(dx: screenFrame.minX, dy: screenFrame.minY)
        }
        let menuBottom = visibleFrame.maxY < screenFrame.maxY - 0.5 ? visibleFrame.maxY : nil
        let centre: CGFloat
        let top: CGFloat
        if let left = placed(topLeftArea), let right = placed(topRightArea), right.minX > left.maxX {
            centre = (left.maxX + right.minX) / 2
            let notchBottom = min(left.minY, right.minY)
            top = min(notchBottom, menuBottom ?? notchBottom) - belowNotch
        } else if let menuBottom {
            centre = screenFrame.midX
            top = menuBottom - belowNotch
        } else {
            centre = screenFrame.midX
            top = screenFrame.maxY - belowTop
        }
        let x = min(max(centre - width / 2, screenFrame.minX), screenFrame.maxX - width)
        return CGRect(x: x, y: top - height, width: width, height: height)
    }

    @MainActor static func frame(width: CGFloat, on screen: NSScreen) -> CGRect {
        frame(
            width: width, screenFrame: screen.frame, visibleFrame: screen.visibleFrame,
            topLeftArea: screen.auxiliaryTopLeftArea, topRightArea: screen.auxiliaryTopRightArea)
    }
}

@MainActor final class VerificationCodePopupModel: ObservableObject {
    enum Phase { case entering, shown, leaving }
    @Published var copy: VerificationCodeCopier.Copy?
    @Published var phase: Phase = .entering
}

struct VerificationCodeCapsule: View {
    let copy: VerificationCodeCopier.Copy
    let icon: AnyView

    var body: some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            icon.frame(width: 20, height: 20)
            if copy.hidesContent {
                Text(L10n.render("인증번호 복사됨")).font(.body.weight(.medium))
            } else {
                Text(copy.code).font(.title3.weight(.semibold).monospaced()).monospacedDigit()
                Text(L10n.render("복사됨")).font(.body).foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, RelayMetrics.Spacing.xl)
        .frame(height: VerificationCodePopupFrame.height)
        .background {
            Capsule().fill(.thinMaterial)
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.14), radius: 6, y: 2)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.render("인증번호를 복사했어요"))
    }
}

struct VerificationCodeMessagesIcon: View {
    var body: some View {
        RoundedRectangle(cornerRadius: RelayMetrics.Radius.small, style: .continuous).fill(
            RelayStatusColor.success.gradient
        )
        .overlay(
            Image(systemName: "message.fill").font(.system(size: RelayMetrics.Size.symbolTiny, weight: .semibold))
                .foregroundStyle(.white))
    }
}

private struct VerificationCodePopupView: View {
    @ObservedObject var model: VerificationCodePopupModel
    let icon: (VerificationCodeCopier.Icon) -> AnyView
    let hover: (Bool) -> Void
    let click: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            if let copy = model.copy {
                VerificationCodeCapsule(copy: copy, icon: icon(copy.icon))
                    .offset(y: reduceMotion ? 0 : offset)
                    .scaleEffect(reduceMotion || model.phase != .entering ? 1 : 0.96, anchor: .top)
                    .opacity(model.phase == .shown ? 1 : 0)
                    .onHover(perform: hover)
                    .onTapGesture(perform: click)
            }
            Spacer(minLength: 0)
        }
        .padding(.top, VerificationCodePopupController.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var offset: CGFloat {
        switch model.phase {
        case .entering: -8
        case .shown: 0
        case .leaving: -6
        }
    }
}

private final class VerificationCodePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor final class VerificationCodePopupController {
    static let margin: CGFloat = 16
    static let visibleSeconds: TimeInterval = 4
    static let afterHoverSeconds: TimeInterval = 1.5
    private let model = VerificationCodePopupModel()
    private let collections: ProductCollections
    private var panel: VerificationCodePanel?
    private var timer: Task<Void, Never>?
    private var closing: Task<Void, Never>?
    private var hovering = false

    init(collections: ProductCollections) { self.collections = collections }

    func show(_ copy: VerificationCodeCopier.Copy) {
        closing?.cancel()
        closing = nil
        let panel = self.panel ?? makePanel()
        self.panel = panel
        let wasShown = panel.isVisible && model.phase == .shown
        model.copy = copy
        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let width = NSHostingView(rootView: VerificationCodeCapsule(copy: copy, icon: icon(copy.icon))).fittingSize
                .width
            let capsule = VerificationCodePopupFrame.frame(width: width, on: screen)
            panel.setFrame(capsule.insetBy(dx: -Self.margin, dy: -Self.margin), display: true)
        }
        if !wasShown {
            hovering = false
            model.phase = .entering
            panel.orderFrontRegardless()
            CloseCoordinator.shared.shown(panel)
            withAnimation(
                NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                    ? .easeOut(duration: 0.26) : .timingCurve(0.16, 1, 0.3, 1, duration: 0.26)
            ) { model.phase = .shown }
        }
        NSAccessibility.post(
            element: NSApp as Any, notification: .announcementRequested,
            userInfo: [
                .announcement: L10n.render("인증번호를 복사했어요"),
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ])
        schedule(Self.visibleSeconds)
    }

    func dismiss() {
        timer?.cancel()
        timer = nil
        hovering = false
        guard let panel, panel.isVisible, closing == nil else { return }
        withAnimation(.easeIn(duration: 0.18)) { model.phase = .leaving }
        closing = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, let self else { return }
            self.panel?.orderOut(nil)
            if let panel = self.panel { CloseCoordinator.shared.hidden(panel) }
            self.model.copy = nil
            self.model.phase = .entering
            self.closing = nil
        }
    }

    private func schedule(_ seconds: TimeInterval) {
        timer?.cancel()
        guard !hovering else {
            timer = nil
            return
        }
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
    }

    private func hover(_ inside: Bool) {
        hovering = inside
        if inside {
            timer?.cancel()
            timer = nil
        } else {
            schedule(Self.afterHoverSeconds)
        }
    }

    private func icon(_ icon: VerificationCodeCopier.Icon) -> AnyView {
        switch icon {
        case .app(let row): AnyView(NotificationAppIcon(item: row, collection: collections, edge: 20))
        case .messages: AnyView(VerificationCodeMessagesIcon())
        }
    }

    private func makePanel() -> VerificationCodePanel {
        let panel = VerificationCodePanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.contentView = NSHostingView(
            rootView: VerificationCodePopupView(
                model: model,
                icon: { [weak self] in
                    self?.icon($0) ?? AnyView(EmptyView())
                }, hover: { [weak self] in self?.hover($0) }, click: { [weak self] in self?.dismiss() }))
        CloseCoordinator.shared.register(panel, as: .codePopup) { [weak self] in self?.dismiss() }
        return panel
    }
}
