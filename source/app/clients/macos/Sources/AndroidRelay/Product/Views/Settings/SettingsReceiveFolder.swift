import AndroidRelayCore
import AppKit
import SwiftUI

enum ReceiveFolderPresentation {
    static func text(_ state: ReceiveFolderSettings.State) -> String {
        switch state {
        case .idle, .loading: L10n.render("폴더 확인 중")
        case .resolved(let url): url.path
        case .failed: L10n.render("폴더를 열 수 없어요")
        }
    }
}

struct SettingsReceiveFolderRows: View {
    @ObservedObject var folder: ReceiveFolderSettings
    let report: (Error) -> Void
    @AppStorage(ProductReceiveDestination.fileDestinationBookmarkKey) private var bookmark: Data?
    @State private var opening = false

    var body: some View {
        SettingsAdaptiveRow {
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                Text(L10n.render("Mac 저장 폴더"))
                HStack(spacing: RelayMetrics.Spacing.xs) {
                    if folder.state == .loading { ProgressView().controlSize(.small) }
                    Text(ReceiveFolderPresentation.text(folder.state)).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .help(ReceiveFolderPresentation.text(folder.state))
                }
            }
        } trailing: {
            HStack(spacing: RelayMetrics.Spacing.m) {
                if folder.state == .failed {
                    Button(L10n.render("다시 확인")) { Task { _ = await folder.refresh() } }
                }
                Button(L10n.render("열기"), action: open)
                    .disabled(opening)
                    .accessibilityLabel(L10n.render("Mac 저장 폴더 열기"))
                    .help(L10n.render("설정한 저장 폴더를 Finder에서 열어요."))
                    .settingsSearchTarget("open-receive-folder")
                Button(L10n.render("바꾸기")) { choose() }.help(L10n.render("Mac 저장 폴더 바꾸기"))
            }
        }
        .settingsSearchTarget("receive-folder")
        .task(id: bookmark) { _ = await folder.refresh() }
        .onDisappear { folder.cancel() }
    }

    private func choose() {
        do { try ProductReceiveDestination.choose() } catch { report(error) }
    }

    private func open() {
        opening = true
        Task {
            await folder.open()
            opening = false
        }
    }
}
