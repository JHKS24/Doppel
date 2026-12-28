import AndroidRelayCore
import AppKit
import SwiftUI

struct SettingsTroubleshooting: View {
    let root: ProductRoot
    let isVisible: Bool
    @ObservedObject private var service: ProductService
    @State private var openingScene = false
    @State private var motion = true
    @State private var sceneSummary = ""
    @State private var checkingRoutes = true

    init(root: ProductRoot, isVisible: Bool) {
        self.root = root
        self.isVisible = isVisible
        service = root.service
    }
    var body: some View {
        Form {
            SettingsPageTopSection()
            SettingsPrivacySections()
            Section {
                LabeledContent(L10n.render("폰")) {
                    V4ConnectionText(root: root)
                        .foregroundStyle(RelayStatusColor.supporting)
                    SettingsConnectionButton(
                        service: service, pairings: root.pairings, refreshTitle: L10n.render("다시 확인")
                    ).settingsSearchTarget("help-connection")
                }
                if let text = service.problem { Text(text) }
                if !root.isPhone && isVisible { DiagnosticRoutes(checking: $checkingRoutes) }
            } header: {
                HStack {
                    Text(L10n.render("연결 상태"))
                    Spacer()
                    if !root.isPhone { RelaySectionReloadButton { checkingRoutes = true }.disabled(checkingRoutes) }
                }
            }
            Section {
                LabeledContent {
                    Picker(L10n.render("진단 화면"), selection: $motion) {
                        Text(L10n.render("움직이는 화면")).tag(true)
                        Text(L10n.render("정지 화면")).tag(false)
                    }.labelsHidden().fixedSize()
                    Button(L10n.render("열기")) { openScene(motion: motion) }.disabled(
                        openingScene || !service.isConnected)
                } label: {
                    VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                        Text(L10n.render("지연 측정"))
                        if !service.isConnected {
                            Text(L10n.render("폰 연결 후 사용 가능")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }.settingsSearchTarget("latency")
                if !sceneSummary.isEmpty { Text(sceneSummary).font(.caption).foregroundStyle(.secondary) }
            }
            SettingsDiagnosticsSection(isVisible: isVisible)
        }.formStyle(.grouped)
            .onChange(of: service.identityEpoch) { sceneSummary = "" }
    }

    private func openScene(motion: Bool) {
        guard !openingScene, service.isConnected, let device = service.status?.deviceID else { return }
        let epoch = service.identityEpoch
        let nonce = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let requestID = UUID().uuidString.lowercased()
        openingScene = true
        sceneSummary = L10n.render("폰 진단 화면 여는 중")
        Task { @MainActor in
            defer { openingScene = false }
            let opened: LatencyProbeStartReply?
            do {
                let reply: LatencyProbeStartReply = try await service.request(
                    "latencyProbeStart",
                    parameters: ["nonce": nonce, "motion": motion ? "moving" : "still"], feature: .screen,
                    target: device, requestID: requestID)
                try reply.validate(deviceID: device, nonce: nonce, motion: motion)
                guard service.isConnected, service.status?.deviceID == device else { throw ProductError.changedDevice }
                opened = reply
            } catch {
                opened = nil
            }
            sceneSummary = LatencyProbeOpenPresentation.summary(
                opened, requestedEpoch: epoch, currentEpoch: service.identityEpoch)
        }
    }
}

private struct DiagnosticRoutes: View {
    @State private var state: Tailscale.Status?
    @StateObject private var tunnel = TunnelSwitchModel()
    @Binding var checking: Bool

    var body: some View {
        SettingsAdaptiveRow {
            SettingsExplanation(
                title: "Tailscale", detail: checking ? L10n.render("확인 중") : (state ?? .unknown).connectionDetail)
        } trailing: {
            Button(L10n.render("연결 설정")) { SettingsNavigator.open(.connection) }.buttonStyle(RelayActionButtonStyle())
        }
        SettingsAdaptiveRow {
            SettingsExplanation(title: L10n.render("Cloudflare 터널"), detail: tunnel.detail)
        } trailing: {
            Button(L10n.render("연결 설정")) { SettingsNavigator.open(.connection) }.buttonStyle(RelayActionButtonStyle())
        }
        .onAppear { checking = true }
        .task(id: checking) { if checking { await refresh() } }
    }

    private func refresh() async {
        async let read = Tailscale().status()
        await tunnel.refresh()
        do { state = try await read } catch { state = .unknown }
        checking = false
    }
}

enum LatencyProbeOpenPresentation {
    static func summary(_ reply: LatencyProbeStartReply?, requestedEpoch: Int, currentEpoch: Int) -> String {
        guard requestedEpoch == currentEpoch else { return "" }
        guard let reply else { return L10n.render("측정 화면을 열지 못했어요. 연결과 화면 권한을 확인해 주세요.") }
        return summary(visible: reply.visible)
    }

    static func summary(visible: Bool?) -> String {
        switch visible {
        case true?: L10n.render("진단 화면이 열렸어요. 5분 뒤 자동으로 닫혀요.")
        case false?: L10n.render("진단 화면을 앞으로 가져오지 못했어요. 폰에서 진단 화면이 보이는지 확인해 주세요.")
        case nil: L10n.render("진단 화면 열기를 요청했어요. 폰에서 진단 화면이 보이는지 확인해 주세요.")
        }
    }
}

struct SettingsPreviewCacheSection: View {
    let root: ProductRoot
    @ObservedObject private var maintenance: PreviewCacheMaintenanceController
    @State private var cleaned = false

    init(root: ProductRoot) {
        self.root = root
        maintenance = root.previewCacheMaintenance
    }

    var body: some View {
        if maintenance.failure != nil || maintenance.isRunning || cleaned {
            Section(L10n.render("미리보기 캐시")) {
                HStack(spacing: RelayMetrics.Spacing.m) {
                    Text(
                        PreviewCacheMaintenancePresentation.line(
                            failure: maintenance.failure, running: maintenance.isRunning)
                    )
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if maintenance.isRunning {
                        ProgressView().controlSize(.small)
                    } else if maintenance.failure != nil {
                        Button(L10n.render("다시 시도")) { retry() }
                    }
                }
            }
        }
    }

    private func retry() {
        guard !maintenance.isRunning else { return }
        cleaned = false
        Task {
            cleaned = await root.retryPreviewCacheMaintenance()
            if cleaned { await StorageManagementController.shared.refresh() }
        }
    }
}

enum PreviewCacheMaintenancePresentation {
    static func line(failure: CleanupFailure?, running: Bool) -> String {
        if running { return L10n.render("미리보기 캐시를 정리하는 중이에요") }
        switch failure {
        case nil: return L10n.render("미리보기 캐시를 정리했어요.")
        case .storage?: return L10n.render("미리보기 캐시를 정리하지 못했어요. 저장 공간을 확인하고 다시 시도해 주세요.")
        case _?: return L10n.render("미리보기 캐시를 정리하지 못했어요.")
        }
    }
}

struct SettingsClipboardCaptureSection: View {
    @ObservedObject var service: ProductService

    var body: some View {
        if service.isConnected, let background = service.status?.clipboardBackground,
            let title = service.clipboardDetection?.title
                ?? background.captureState.map(ClipboardCaptureStatePresentation.title)
        {
            Section(L10n.render("폰 복사 감지")) {
                LabeledContent(L10n.render("상태"), value: title)
                if let guidance = service.clipboardDetection?.guidance {
                    Text(guidance).font(.callout).foregroundStyle(RelayStatusColor.supporting)
                }
                if let last = ClipboardCaptureStatePresentation.lastSuccess(background, now: Date()) {
                    LabeledContent(L10n.render("마지막 감지"), value: last)
                }
            }
        }
    }
}
