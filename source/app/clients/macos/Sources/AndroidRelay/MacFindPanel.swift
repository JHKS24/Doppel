import AndroidRelayCore
import AppKit
import SwiftUI

@MainActor protocol MacFindPresenting: AnyObject, Sendable {
    func show(stop: @escaping @Sendable (Bool) -> Void)
    func hide()
}

struct MacFindCard: View {
    let stop: () -> Void

    var body: some View {
        VStack(spacing: RelayMetrics.Spacing.xl) {
            VStack(spacing: RelayMetrics.Spacing.xs) {
                Text(L10n.render("여기 있어요")).font(.headline)
                Text(L10n.render("폰에서 찾고 있어요")).font(.body)
            }
            VStack(spacing: RelayMetrics.Spacing.m) {
                Button(action: stop) {
                    Text(L10n.render("찾기 끝내기"))
                        .padding(.bottom, L10n.language == .english ? RelayMetrics.Spacing.xxs : 0)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(RelayActionButtonStyle(prominent: true))
                .keyboardShortcut(.cancelAction)
                Text(L10n.render("음소거 키로도 찾기를 끝낼 수 있어요")).font(.caption).foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .padding(RelayMetrics.Spacing.xxxl)
        .frame(width: RelayMetrics.Size.inspectorMinWidth)
        .fixedSize(horizontal: false, vertical: true)
    }
}

@MainActor final class MacFindPanel: MacFindPresenting {
    private var window: NSPanel?
    private var monitors: [Any] = []
    private var closed = false

    nonisolated static func muteKey(subtype: Int, data: Int) -> Bool {
        subtype == 8 && (data >> 16) & 0xffff == 7 && (data >> 8) & 0xff == 0x0a
    }

    func show(stop: @escaping @Sendable (Bool) -> Void) {
        guard !closed, window == nil else { return }
        MacFindPreview.shared.stop()
        let content = NSHostingView(rootView: MacFindCard { stop(false) }.productLocalization())
        let panel = NSPanel(
            contentRect: .init(origin: .zero, size: content.fittingSize),
            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = L10n.render("여기 있어요")
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.worksWhenModal = true
        panel.isReleasedWhenClosed = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = content
        panel.setContentSize(content.fittingSize)
        if let frame = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(.init(x: frame.midX - panel.frame.width / 2, y: frame.midY - panel.frame.height / 2))
        } else {
            panel.center()
        }
        window = panel
        let pressed: (NSEvent) -> Bool = { event in
            Self.muteKey(subtype: Int(event.subtype.rawValue), data: event.data1)
        }
        if let monitor = NSEvent.addGlobalMonitorForEvents(
            matching: .systemDefined,
            handler: { event in
                if pressed(event) { stop(true) }
            })
        {
            monitors.append(monitor)
        }
        if let monitor = NSEvent.addLocalMonitorForEvents(
            matching: .systemDefined,
            handler: { event in
                if pressed(event) {
                    stop(true)
                    return nil
                }
                return event
            })
        {
            monitors.append(monitor)
        }
        panel.orderFrontRegardless()
    }

    func hide() {
        closed = true
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors.removeAll()
        window?.orderOut(nil)
        window?.close()
        window = nil
    }
}
