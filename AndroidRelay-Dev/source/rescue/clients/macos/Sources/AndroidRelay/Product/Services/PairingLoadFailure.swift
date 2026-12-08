import AndroidRelayCore
import Foundation
import Security

struct PairingLoadFailure: Error, LocalizedError, Equatable, Sendable {
    enum Step: Int64, Sendable {
        case savedDevices = 3, legacyConfiguration, legacyMigration, protocolFloors, applicationConsent
    }
    enum Reason: Int64, Sendable {
        case reauthorizationRequired = 5, invalidRecord, storageUnavailable, cancelled
    }
    let step: Step
    let reason: Reason

    init(step: Step, error: Error) {
        self.step = step
        switch error {
        case RelayKeychainError.reauthorizationRequired:
            reason = .reauthorizationRequired
        case RelayKeychainError.operationFailed(let status):
            switch status {
            case errSecInteractionNotAllowed, errSecInteractionRequired, errSecAuthFailed, errSecUserCanceled:
                reason = .reauthorizationRequired
            case errSecDecode, errSecParam: reason = .invalidRecord
            default: reason = .storageUnavailable
            }
        case is DecodingError, is RelayConfigurationError, is V2Error, ProductError.changedDevice:
            reason = .invalidRecord
        case is CancellationError: reason = .cancelled
        default: reason = .storageUnavailable
        }
    }

    var errorDescription: String? {
        switch reason {
        case .reauthorizationRequired:
            L10n.render("저장된 페어링에 접근하려면 허용이 필요해요. 설정의 ‘페어링 목록 불러오기’를 눌러 주세요.")
        case .invalidRecord:
            L10n.render("저장된 페어링 정보를 확인하지 못했어요.")
        case .storageUnavailable:
            L10n.render("저장된 페어링을 읽지 못했어요. 잠시 후 다시 불러와 주세요.")
        case .cancelled:
            L10n.render("페어링 불러오기가 취소됐어요.")
        }
    }
}
