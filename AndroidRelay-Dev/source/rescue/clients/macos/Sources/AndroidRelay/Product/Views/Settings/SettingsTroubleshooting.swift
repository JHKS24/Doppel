import AndroidRelayCore
import AppKit
import SwiftUI

struct SettingsTroubleshooting: View {
  let root: ProductRoot
  let isVisible: Bool
  @ObservedObject private var service: ProductService
  @ObservedObject private var prefs: ProductPreferences
  @State private var metricSummary = ""
  @State private var openingScene = false
  @State private var sceneSummary = ""

  init(root: ProductRoot, isVisible: Bool) {
    self.root = root
    self.isVisible = isVisible
    service = root.service
    prefs = root.preferences
  }
  var body: some View {
    Form {
      SettingsPageTopSection()
      SettingsPrivacySections(root: root)
      Section {
        LabeledContent(L10n.render("연결"), value: service.phase.title)
        SettingsConnectionButton(service: service).settingsSearchTarget("help-connection")
        if let text = service.problem { Text(text) }
      } header: {
        Text(L10n.render("문제 해결"))
      }
      Section(L10n.render("지연 측정")) {
        HStack {
          Button(L10n.render("움직이는 진단 화면 열기")) { openScene(motion: true) }
          Button(L10n.render("정지 진단 화면 열기")) { openScene(motion: false) }
        }.disabled(openingScene || !service.isConnected).settingsSearchTarget("latency")
        if !sceneSummary.isEmpty { Text(sceneSummary).font(.caption).foregroundStyle(.secondary) }
      }
      Section(L10n.render("최근 1시간")) {
        LabeledContent(L10n.render("기기 변경 횟수"), value: String(service.identityEpoch))
        Text(metricSummary).font(.caption.monospaced()).textSelection(.enabled)
      }.settingsSearchTarget("connection-metrics")
      SettingsDiagnosticsSection(isVisible: isVisible)
    }.formStyle(.grouped).task(id: isVisible) {
      guard isVisible else { return }
      while !Task.isCancelled {
        let summary = await RelayRuntimeMetrics.shared.summaryAsync()
        guard !Task.isCancelled else { return }
        if metricSummary != summary { metricSummary = summary }
        do { try await Task.sleep(for: .seconds(SettingsTiming.diagnosticsRefreshSeconds)) } catch { return }
      }
    }
  }

  private func openScene(motion: Bool) {
    guard !openingScene, service.isConnected, let device = service.status?.deviceID else { return }
    let nonce = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    let requestID = UUID().uuidString.lowercased()
    openingScene = true
    sceneSummary = L10n.render("폰 진단 화면 여는 중")
    Task { @MainActor in
      defer { openingScene = false }
      do {
        let reply: LatencyProbeStartReply = try await service.request("latencyProbeStart",
          parameters: ["nonce": nonce, "motion": motion ? "moving" : "still"], feature: .screen,
          target: device, requestID: requestID)
        try reply.validate(deviceID: device, nonce: nonce, motion: motion)
        guard service.isConnected, service.status?.deviceID == device else { throw ProductError.changedDevice }
        sceneSummary = LatencyProbeOpenPresentation.summary(visible: reply.visible)
      } catch {
        sceneSummary = L10n.render("측정 화면을 열지 못했어요. 연결과 화면 권한을 확인해 주세요.")
      }
    }
  }
}

enum LatencyProbeOpenPresentation {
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

  init(root: ProductRoot) { self.root = root; maintenance = root.previewCacheMaintenance }

  var body: some View {
    if maintenance.failure != nil || maintenance.isRunning || cleaned {
      Section(L10n.render("미리보기 캐시")) {
        HStack(spacing: RelayMetrics.Spacing.m) {
          Text(PreviewCacheMaintenancePresentation.line(failure: maintenance.failure, running: maintenance.isRunning))
            .fixedSize(horizontal: false, vertical: true)
          Spacer()
          if maintenance.isRunning { ProgressView().controlSize(.small) }
          else if maintenance.failure != nil { Button(L10n.render("다시 시도")) { retry() } }
        }
      }
    }
  }

  private func retry() {
    guard !maintenance.isRunning else { return }
    cleaned = false
    Task { cleaned = await root.retryPreviewCacheMaintenance() }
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
    if service.isConnected, let background = service.status?.clipboardBackground, let state = background.captureState {
      Section(L10n.render("폰 복사 감지")) {
        LabeledContent(L10n.render("상태"), value: ClipboardCaptureStatePresentation.title(state))
        if let last = ClipboardCaptureStatePresentation.lastSuccess(background, now: Date()) {
          LabeledContent(L10n.render("마지막 감지"), value: last)
        }
      }
    }
  }
}
