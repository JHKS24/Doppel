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

    static func resolvedURL(_ state: ReceiveFolderSettings.State) -> URL? {
        if case .resolved(let url) = state { url } else { nil }
    }
}

struct SettingsReceiveFolderRows: View {
    @ObservedObject var folder: ReceiveFolderSettings
    let service: ProductService

    var body: some View {
        SettingsAdaptiveRow {
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                Text(L10n.render("Mac 저장 폴더"))
                HStack(spacing: RelayMetrics.Spacing.s) {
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
                    Button(L10n.render("다시 확인")) { Task { _ = await folder.refresh() } }.settingsTrailing()
                }
                Button(L10n.render("바꾸기")) { choose() }.help(L10n.render("Mac 저장 폴더 바꾸기"))
            }
        }
        .settingsSearchTarget("receive-folder")
        .task { _ = await folder.refresh() }
        .onDisappear { folder.cancel() }
    }

    private func choose() {
        do {
            guard try ProductReceiveDestination.choose() != nil else { return }
            Task { _ = await folder.refresh() }
        } catch { service.report(error) }
    }
}

struct SettingsReceiveFolderOpenButton: View {
    @ObservedObject var folder: ReceiveFolderSettings
    @State private var opening = false

    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
            Button(L10n.render("받은 파일 폴더 열기"), action: open)
                .disabled(opening)
                .help(L10n.render("설정한 저장 폴더를 Finder에서 열어요.")).settingsTrailing()
            if folder.state == .failed {
                Text(L10n.render("폴더를 열 수 없어요")).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func open() {
        if let url = ReceiveFolderPresentation.resolvedURL(folder.state) {
            NSWorkspace.shared.open(url)
            return
        }
        opening = true
        Task {
            defer { opening = false }
            if let url = await folder.refresh() { NSWorkspace.shared.open(url) }
        }
    }
}
