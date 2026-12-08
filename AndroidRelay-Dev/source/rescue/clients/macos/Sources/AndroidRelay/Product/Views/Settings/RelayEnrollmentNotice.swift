import AndroidRelayCore
import SwiftUI

enum RelayEnrollmentPresentation: Equatable {
  case checking, ready, relayUpdateRequired, attemptFailed, authenticationFailed
  case unavailable(RelayEnrollmentUnavailableReason)

  static func current(_ availability: RelayEnrollmentAvailability, attemptFailure: RelayAdmissionError?) -> Self {
    if attemptFailure == .relayAuthenticationFailed,
      availability == .ready || availability == .unavailable(.invalidRelayResponse) { return .authenticationFailed }
    if attemptFailure != nil, availability == .ready { return .attemptFailed }
    switch availability {
    case .checking: return .checking
    case .ready: return .ready
    case .relayUpdateRequired: return .relayUpdateRequired
    case .unavailable(let reason): return .unavailable(reason)
    }
  }

  var message: String {
    switch self {
    case .checking: L10n.render("릴레이 등록 설정을 확인하는 중이에요.")
    case .ready: L10n.render("새 폰을 등록할 수 있어요.")
    case .relayUpdateRequired:
      L10n.render("새 폰을 추가하거나 다시 페어링하려면 이 Mac의 릴레이를 업데이트해 주세요. 기존 페어링은 유지돼요.")
    case .attemptFailed: L10n.render("릴레이 등록을 확인하지 못했어요. 설정을 확인한 뒤 다시 시도해 주세요.")
    case .authenticationFailed: L10n.render("이 Mac의 릴레이를 인증하지 못했어요. 릴레이 설정을 확인해 주세요.")
    case .unavailable(let reason):
      switch reason {
      case .notConfigured, .hostNotInstalled:
        L10n.render("이 Mac에서 릴레이를 찾지 못했어요. 새 폰을 추가하려면 릴레이를 설치해야 해요.")
      case .hostUnmanaged:
        L10n.render("이 Mac의 릴레이가 이전 방식으로 실행되고 있어요. 새 폰을 추가하려면 릴레이를 다시 설치해 주세요.")
      case .hostNeedsRepair: L10n.render("이 Mac의 릴레이 파일을 복구해야 해요.")
      case .hostStopped: L10n.render("이 Mac의 릴레이가 실행 중이 아니에요.")
      case .hostStatusUnavailable: L10n.render("이 Mac의 릴레이 상태를 확인하지 못했어요.")
      case .keyMissing, .keySymlink, .keyNotRegular, .keyNotOwned, .keyPermissions, .keySize, .keyEncoding, .keyUnreadable:
        L10n.render("릴레이 등록 키를 안전하게 읽지 못했어요. 이 Mac의 릴레이 설정을 확인해 주세요.")
      case .relayUnreachable: L10n.render("이 Mac의 릴레이에 연결하지 못했어요.")
      case .invalidRelayResponse: L10n.render("이 Mac의 릴레이를 인증하지 못했어요. 릴레이 설정을 확인해 주세요.")
      case .hostChanged: L10n.render("확인하는 동안 릴레이 설정이 바뀌었어요. 다시 확인해 주세요.")
      }
    }
  }

  var symbol: String {
    switch self {
    case .checking: "arrow.triangle.2.circlepath"
    case .ready: "checkmark.circle"
    case .relayUpdateRequired: "arrow.down.circle"
    case .attemptFailed, .authenticationFailed, .unavailable: "exclamationmark.triangle"
    }
  }

  var offersRetry: Bool {
    switch self {
    case .checking, .ready: false
    case .relayUpdateRequired, .attemptFailed, .authenticationFailed, .unavailable: true
    }
  }

  var existingPhonesUnaffected: Bool {
    switch self {
    case .relayUpdateRequired, .attemptFailed: true
    case .unavailable(let reason):
      switch reason {
      case .hostUnmanaged, .keyMissing, .keySymlink, .keyNotRegular, .keyNotOwned, .keyPermissions, .keySize,
        .keyEncoding, .keyUnreadable: true
      default: false
      }
    case .checking, .ready, .authenticationFailed: false
    }
  }

  var isProblem: Bool { self != .ready && self != .checking }
}

struct RelayEnrollmentNotice: View {
  @ObservedObject var mobile: MobileDataController
  var enrollment: RelayEnrollmentController? = nil
  var showsReady = false
  @State private var refreshing = false

  var body: some View {
    let state = RelayEnrollmentPresentation.current(mobile.relayEnrollmentAvailability,
      attemptFailure: mobile.pairingAdmissionFailure)
    if !mobile.newPairingUsesRelay {
      Label(L10n.render("서버 없이 USB나 같은 Wi-Fi로 연결해요."), systemImage: "cable.connector")
        .font(.callout).foregroundStyle(.secondary)
    } else {
      if state.isProblem || (showsReady && state == .ready) || (showsReady && state == .checking) {
        HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.m) {
          Image(systemName: state.symbol).foregroundStyle(state.isProblem ? RelayStatusColor.warning : .secondary).accessibilityHidden(true)
          VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
            Text(state.message).font(.callout).fixedSize(horizontal: false, vertical: true)
            if state.existingPhonesUnaffected {
              Text(L10n.render("지금 연결된 폰은 그대로 쓸 수 있어요."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
          }
          Spacer(minLength: RelayMetrics.Spacing.m)
          if state.offersRetry, let refresh = mobile.refreshRelayEnrollment {
            Button(L10n.render("다시 확인")) {
              refreshing = true
              Task { await refresh(); refreshing = false }
            }.disabled(refreshing).fixedSize().settingsTrailing()
          }
        }
        .accessibilityElement(children: .combine)
      }
      if let enrollment { RelayHostRepairRow(enrollment: enrollment) }
    }
  }
}

enum RelayHostRepairPresentation {
  struct Line: Equatable {
    enum Tone: Equatable { case problem, working, done }
    let message: String
    var detail: String? = nil
    let tone: Tone
    var offersRepair = false
  }

  static var needed: String { L10n.render("이 Mac의 Python이 바뀌어 릴레이 파일을 복구해야 해요.") }
  static var repairTitle: String { L10n.render("복구하기") }
  static var repairingTitle: String { L10n.render("복구하는 중") }

  static func line(reason: RelayHostInstallation.RepairReason?, state: RelayEnrollmentController.InterpreterRepairState,
                   canRepair: Bool, showsOutcome: Bool) -> Line? {
    if case .running(let stage) = state {
      return Line(message: L10n.render("릴레이 파일을 복구하는 중이에요."), detail: progress(stage), tone: .working)
    }
    if reason == .interpreterDigestChanged {
      var detail: String?
      if case .failed(let failure) = state { detail = self.failure(failure) }
      return Line(message: needed, detail: detail, tone: .problem, offersRepair: canRepair)
    }
    guard showsOutcome else { return nil }
    switch state {
    case .succeeded: return Line(message: L10n.render("릴레이 파일을 복구했어요."), tone: .done)
    case .failed(let failure):
      return Line(message: L10n.render("릴레이 파일을 복구하지 못했어요."), detail: self.failure(failure), tone: .problem)
    case .idle, .running: return nil
    }
  }

  static func progress(_ stage: RelayHostInstallation.InterpreterRepairProgress) -> String {
    switch stage {
    case .validatingInstallation: L10n.render("설치된 릴레이 파일을 확인하고 있어요.")
    case .validatingInterpreter: L10n.render("Python의 위치와 권한을 확인하고 있어요.")
    case .checkingInterpreter: L10n.render("Python이 실행되는지 확인하고 있어요.")
    case .savingManifest: L10n.render("바뀐 Python을 릴레이 파일에 기록하고 있어요.")
    case .inspectingInstallation: L10n.render("복구한 파일을 다시 확인하고 있어요.")
    }
  }

  static func failure(_ failure: RelayHostInstallation.InterpreterRepairFailure) -> String {
    switch failure {
    case .installationInvalid: L10n.render("Python 말고도 릴레이 파일이 달라져 있어 복구하지 않았어요.")
    case .interpreterUnavailable: L10n.render("Python을 찾지 못해 복구하지 못했어요.")
    case .interpreterPermissions: L10n.render("Python이나 그 폴더의 권한이 안전하지 않아 복구하지 않았어요.")
    case .interpreterNotRegular: L10n.render("Python 경로가 일반 파일이 아니어서 복구하지 않았어요.")
    case .interpreterCheckFailed: L10n.render("바뀐 Python이 실행 확인을 통과하지 못해 복구하지 않았어요.")
    case .interpreterCheckTimedOut: L10n.render("Python 실행 확인이 제때 끝나지 않아 복구하지 못했어요.")
    case .interpreterCheckCouldNotRun: L10n.render("Python을 실행하지 못해 복구하지 못했어요.")
    case .interpreterChanged: L10n.render("확인하는 동안 Python이 바뀌었어요. 다시 복구해 주세요.")
    case .installationChanged: L10n.render("확인하는 동안 릴레이 파일이 바뀌었어요. 다시 복구해 주세요.")
    case .manifestWriteFailed: L10n.render("바뀐 Python을 릴레이 파일에 기록하지 못했어요.")
    case .inspectionFailed: L10n.render("바뀐 Python은 기록했지만 릴레이 파일 확인에서 문제가 남았어요.")
    case .cancelled: L10n.render("복구가 중간에 멈췄어요.")
    }
  }
}

struct RelayHostRepairRow: View {
  @ObservedObject var enrollment: RelayEnrollmentController
  @State private var started = false

  var body: some View {
    if let line = RelayHostRepairPresentation.line(reason: enrollment.hostRepairReason,
      state: enrollment.interpreterRepairState, canRepair: enrollment.canRepairInterpreter, showsOutcome: started) {
      HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.m) {
        Image(systemName: line.tone == .done ? "checkmark.circle"
          : line.tone == .working ? "arrow.triangle.2.circlepath" : "exclamationmark.triangle")
          .foregroundStyle(line.tone == .problem ? RelayStatusColor.warning : .secondary).accessibilityHidden(true)
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
          Text(line.message).font(.callout).fixedSize(horizontal: false, vertical: true)
          if let detail = line.detail {
            Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          }
        }
        Spacer(minLength: RelayMetrics.Spacing.m)
        if line.tone == .working {
          ProgressView().controlSize(.small).accessibilityLabel(RelayHostRepairPresentation.repairingTitle)
        } else if line.offersRepair {
          Button(RelayHostRepairPresentation.repairTitle) {
            started = true
            Task { await enrollment.repairInterpreter() }
          }.fixedSize().settingsTrailing()
        }
      }
      .accessibilityElement(children: .combine)
    }
  }
}
