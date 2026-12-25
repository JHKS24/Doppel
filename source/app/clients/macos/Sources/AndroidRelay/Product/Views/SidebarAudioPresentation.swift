import AndroidRelayCore
import SwiftUI

struct SidebarAudioControls: View {
    let requested: Bool
    let failed: Bool
    let canRetry: Bool
    let stop: () -> Void
    let retry: () -> Void

    var body: some View {
        HStack(spacing: RelayMetrics.Spacing.xs) {
            if failed {
                Button(action: retry) {
                    Image(systemName: "arrow.clockwise").frame(width: 22, height: 22)
                }
                .disabled(!canRetry)
                .accessibilityLabel(L10n.render("다시 시도"))
                .help(L10n.render("다시 시도"))
            }
            if requested {
                Button(action: stop) {
                    Image(systemName: "stop.fill").frame(width: 22, height: 22)
                }
                .accessibilityLabel(L10n.render("오디오 공유 끄기"))
                .help(L10n.render("오디오 공유 끄기"))
            }
        }
        .buttonStyle(.borderless)
    }
}

struct SidebarAudioActivityRow<Controls: View>: View {
    let title: String
    let failed: Bool
    @ViewBuilder let controls: () -> Controls

    var body: some View {
        HStack(spacing: RelayMetrics.Spacing.xs) {
            Image(systemName: failed ? "exclamationmark.triangle" : "speaker.wave.2")
                .accessibilityHidden(true)
            Text(title).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
            controls()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .contain)
    }
}
