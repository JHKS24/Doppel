import AndroidRelayCore
import SwiftUI

public struct ShellScreenButton: View {
    private let root: ProductRoot
    @ObservedObject private var mirror: MirroringController
    @ObservedObject private var service: ProductService
    @ObservedObject private var pairings: PairedDeviceStore
    private let inPanel: Bool
    private let onlyWhileRequested: Bool
    public init(root: ProductRoot, inPanel: Bool = false, onlyWhileRequested: Bool = false) {
        self.onlyWhileRequested = onlyWhileRequested
        self.inPanel = inPanel
        self.root = root
        mirror = root.mirror
        service = root.service
        pairings = root.pairings
    }
    private var connectAction: PhoneConnectAction? {
        service.isConnected ? nil : PhoneConnectAction.current(service, paired: pairings.hasSavedDevice)
    }
    private var requested: Bool { mirror.wantsScreen || mirror.state.isActive }
    private var presentation: ShellScreenPresentation {
        ShellScreenPresentation(
            requested: requested,
            status: MirrorSessionSummary.resolve(state: mirror.state, wantsScreen: mirror.wantsScreen),
            connectAction: connectAction)
    }
    private var title: String { presentation.primaryTitle }
    public var body: some View {
        if !onlyWhileRequested || requested { button }
    }
    private var button: some View {
        HStack(spacing: RelayMetrics.Spacing.xs) {
            Group {
                if inPanel {
                    Button {
                        root.showPhoneScreen()
                    } label: {
                        Text(title).fontWeight(.semibold).frame(maxWidth: .infinity).contentShape(Rectangle())
                    }
                    .buttonStyle(RelayActionButtonStyle(prominent: connectAction != .reconnecting)).controlSize(.large)
                } else {
                    Button {
                        root.showPhoneScreen()
                    } label: {
                        Image(systemName: "iphone").font(.title3).frame(width: 32, height: 32).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        if requested { Button(L10n.render("닫기")) { Task { await root.closeScreen() } } }
                    }
                }
            }
            .disabled(!presentation.isEnabled)
            .help(presentation.primaryHelp)
            .accessibilityLabel(title)
            .accessibilityValue(presentation.status?.text ?? "")
            if requested && inPanel {
                Menu {
                    Button(L10n.render("닫기")) { Task { await root.closeScreen() } }
                } label: {
                    Image(systemName: "chevron.down")
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help(L10n.render("폰 화면 동작"))
                .accessibilityLabel(L10n.render("폰 화면 동작"))
            }
        }
    }
}
