import AndroidRelayCore
import AppKit
import SwiftUI

enum MacMediaPermissionResult: Equatable, Sendable {
    case unchecked, allowed, denied, notRunning, failed
    static func after(_ error: (any Error)?) -> Self {
        guard let error else { return .allowed }
        switch error as? MacControlErrorCode {
        case .permissionDenied?: return .denied
        case .unsupported?: return .notRunning
        default: return .failed
        }
    }
    var detail: String {
        switch self {
        case .unchecked: L10n.render("버튼을 누를 때만 macOS가 허용 여부를 물어요.")
        case .allowed: L10n.render("미디어 제어를 허용했어요")
        case .denied: L10n.render("macOS에서 자동화가 거부됐어요. 시스템 설정의 개인정보 보호 및 보안 > 자동화에서 허용해 주세요.")
        case .notRunning: L10n.render("Mac에서 재생 앱을 먼저 열어 주세요")
        case .failed: L10n.render("허용 여부를 확인하지 못했어요. 다시 시도해 주세요.")
        }
    }
    var isProblem: Bool { self == .denied || self == .failed }
}

struct MacMediaPermissionSection: View {
    let enabled: Bool
    let controller: MacPlaybackController
    @AppStorage(MacSystemPlayback.preferenceKey) private var showSystemPlayers = true
    @State private var results: [String: MacMediaPermissionResult] = [:]
    var body: some View {
        Section {
            Toggle(L10n.render("웹 영상과 다른 앱도 표시"), isOn: $showSystemPlayers)
                .settingsSwitch()
                .disabled(!enabled)
                .onChange(of: showSystemPlayers) { _, _ in
                    Task { await controller.system.preferenceChanged() }
                }
            ForEach(["com.apple.Music", "com.spotify.client"], id: \.self) { player in
                MacMediaPermissionRow(player: player, result: results[player] ?? .unchecked, enabled: enabled) {
                    guard enabled else { return }
                    Task {
                        do {
                            try await controller.requestPermission(player: player)
                            results[player] = .allowed
                        } catch { results[player] = .after(error) }
                    }
                }
            }
        } header: {
            Text(L10n.render("Mac에서 재생 중인 것"))
        } footer: {
            Text(MacMediaPermissionResult.unchecked.detail).font(.callout).foregroundStyle(RelayStatusColor.supporting)
        }
    }
}

struct MacMediaPermissionRow: View {
    let player: String
    let result: MacMediaPermissionResult
    let enabled: Bool
    let request: () -> Void
    var body: some View {
        SettingsAdaptiveRow {
            SettingsExplanation(
                title: player == "com.apple.Music" ? "Music" : "Spotify",
                detail: result == .unchecked ? "" : result.detail)
        } trailing: {
            HStack {
                if result == .denied {
                    Button(L10n.render("시스템 설정 열기")) {
                        guard
                            let url = URL(
                                string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")
                        else { return }
                        NSWorkspace.shared.open(url)
                    }.settingsTrailing()
                }
                Button(L10n.render("제어 허용"), action: request)
                    .accessibilityLabel(
                        player == "com.apple.Music" ? L10n.render("음악 앱 제어 허용") : L10n.render("Spotify 제어 허용")
                    )
                    .disabled(!enabled)
            }
        }
    }
}
