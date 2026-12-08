import AndroidRelayCore
import Foundation
import SwiftUI

@MainActor final class RecordedUnlockSettingsModel: ObservableObject {
  @Published private(set) var enabled = false
  @Published private(set) var failure: String?
  @Published private(set) var busy = false
  @Published private(set) var activity: RecordedUnlockActivity = .idle
  @Published private(set) var canRecord = false
  @Published var path: MirrorLabUnlockPath = .normal
  private var deviceID: String?
  private let port: any RecordedUnlockPort
  private var observer: NSObjectProtocol?
  private var revision = 0

  init(port: any RecordedUnlockPort, observe: Bool = true) {
    self.port = port
    canRecord = port.canRecord
    guard observe, let name = port.changedNotification else { return }
    observer = DistributedNotificationCenter.default().addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
      Task { @MainActor in await self?.reload() }
    }
  }
  isolated deinit { if let observer { DistributedNotificationCenter.default().removeObserver(observer) } }

  var isRecording: Bool { if case .recording = activity { true } else { false } }
  var isRunning: Bool { isRecording || activity == .replaying }
  var needsOpenScreen: Bool { !canRecord && !isRunning }

  func select(deviceID: String?) async {
    guard self.deviceID != deviceID else { return }
    self.deviceID = deviceID; enabled = false; failure = nil; activity = .idle
    await reload()
  }
  func reload() async { await update(nil) }
  func setEnabled(_ value: Bool) async { await update(value) }
  func refreshAvailability() { if canRecord != port.canRecord { canRecord = port.canRecord } }
  func record() async {
    refreshAvailability()
    guard let deviceID, !deviceID.isEmpty, canRecord else { return }
    await port.record(deviceID: deviceID, path: path)
    await reload()
  }
  func stop() { port.stopRecording() }
  func discard() { port.cancelRecording() }

  private func update(_ value: Bool?) async {
    revision += 1; let attempt = revision
    refreshAvailability()
    guard let deviceID, !deviceID.isEmpty else { enabled = false; failure = nil; busy = false; activity = .idle; return }
    busy = true
    defer { if revision == attempt { busy = false } }
    let state = value == nil ? await port.state(deviceID: deviceID) : await port.setAutomatic(value!, deviceID: deviceID)
    guard revision == attempt else { return }
    if let automatic = state.automatic { enabled = automatic }
    failure = state.failure
    activity = state.activity
    refreshAvailability()
  }
}

struct RecordedUnlockRows: View {
  @ObservedObject var model: RecordedUnlockSettingsModel
  let allowed: Bool

  var body: some View {
    Picker(RecordedUnlockPresentation.pathTitle, selection: $model.path) {
      ForEach(MirrorLabUnlockPath.allCases, id: \.self) { Text(RecordedUnlockPresentation.pathTitle($0)).tag($0) }
    }
    .disabled(!allowed || model.isRunning)
    HStack {
      Spacer(minLength: 0)
      if model.isRecording {
        Button(RecordedUnlockPresentation.discard) { model.discard() }
        Button(RecordedUnlockPresentation.stop) { model.stop() }
      } else {
        Button(L10n.text("잠금 해제 입력 기록하기")) { Task { await model.record() } }
          .disabled(!model.canRecord || !allowed)
      }
    }
    if model.needsOpenScreen {
      Text(RecordedUnlockPresentation.needsOpenScreen)
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    } else if model.isRecording {
      Text(RecordedUnlockPresentation.timeLimit)
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
    if let status = RecordedUnlockPresentation.status(model.activity) {
      Text(status).font(.caption)
        .foregroundStyle(RecordedUnlockPresentation.isProblem(model.activity) ? RelayStatusColor.warning : Color.secondary)
        .fixedSize(horizontal: false, vertical: true)
      if model.activity == .needsRerecord {
        Text(RecordedUnlockPresentation.needsRerecordDetail)
          .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
    }
    if let failure = model.failure {
      Text(failure).font(.caption).foregroundStyle(RelayStatusColor.warning)
    }
  }
}
