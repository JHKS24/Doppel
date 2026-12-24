import AndroidRelayCore
import SwiftUI

enum KeychainRecoveryWords {
    static var buttonTitle: String { L10n.render("이전 저장 정보 가져오기") }

    static func explanation(_ scope: CloneKeychainMigration.Scope) -> String {
        let what =
            switch scope {
            case .pairings: L10n.render("폰과 연결 키")
            case .applicationConsent: L10n.render("화면 공유 허용 상태")
            case .clipboardHistory: L10n.render("클립보드 기록 보호 키")
            }
        return L10n.render("이전 앱에 저장된 \(what)를 읽으려면 허용이 필요해요. 버튼을 누르면 macOS가 한 번 물어봐요. ‘항상 허용’을 눌러 주세요.")
    }

    enum Tone: Equatable { case progress, done, problem }

    static func outcome(_ state: CloneKeychainMigrationController.State, scope: CloneKeychainMigration.Scope) -> (
        String, Tone
    )? {
        switch state {
        case .running(let s) where s == scope: (L10n.render("가져오는 중이에요. macOS 창에서 ‘항상 허용’을 눌러 주세요."), .progress)
        case .completed(let s) where s == scope: (L10n.render("가져왔어요. 이제 따로 묻지 않아요."), .done)
        case .cancelled(let s) where s == scope: (L10n.render("가져오기를 취소했어요. 다시 누르면 macOS가 다시 물어봐요."), .problem)
        case .approvalRequired(let s) where s == scope:
            (L10n.render("아직 읽지 못한 항목이 있어요. 다시 눌러 승인해 주세요. ‘항상 허용’을 골라야 다음부터 묻지 않아요."), .problem)
        case .failed(let s, _) where s == scope: (L10n.render("가져오지 못했어요. 잠시 뒤 다시 시도해 주세요."), .problem)
        default: nil
        }
    }

    static func isKeychainProblem(_ text: String) -> Bool {
        [
            RelayKeychainError.operationFailed(0).errorDescription,
            RelayKeychainError.reauthorizationRequired.errorDescription,
        ]
        .compactMap { $0 }.contains(text)
    }

    static func running(_ state: CloneKeychainMigrationController.State) -> Bool {
        if case .running = state { return true }
        return false
    }
}

struct KeychainRecoveryRow: View {
    @ObservedObject var recovery: CloneKeychainMigrationController
    let scope: CloneKeychainMigration.Scope
    var completed: () -> Void = {}

    var body: some View {
        let running = KeychainRecoveryWords.running(recovery.state)
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
            if recovery.state != .completed(scope) {
                Text(KeychainRecoveryWords.explanation(scope)).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let (line, tone) = KeychainRecoveryWords.outcome(recovery.state, scope: scope) {
                Label {
                    Text(line)
                } icon: {
                    if tone == .progress {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: tone == .done ? "checkmark.circle" : "exclamationmark.circle")
                    }
                }
                .font(.caption).foregroundStyle(
                    tone == .done
                        ? RelayStatusColor.success : tone == .problem ? RelayStatusColor.warning : Color.secondary
                )
                .fixedSize(horizontal: false, vertical: true)
            }
            if recovery.state != .completed(scope) {
                HStack(spacing: RelayMetrics.Spacing.m) {
                    Spacer(minLength: 0)
                    Button(KeychainRecoveryWords.buttonTitle) {
                        Task {
                            await recovery.recoverFromUserAction(scope)
                            if recovery.state == .completed(scope) { completed() }
                        }
                    }
                    .disabled(running)
                }
            }
        }
        .accessibilityElement(children: .contain)
    }
}
