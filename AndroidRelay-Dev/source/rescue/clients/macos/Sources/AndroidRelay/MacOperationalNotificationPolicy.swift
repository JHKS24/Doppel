import AndroidRelayCore
import Foundation

enum MacOperationalNotificationEvent: String, Sendable {
    case connected, connectionLost, transferCompleted, transferFailed, operationFailed
    var notificationID: String {
        switch self {
        case .connected: "997dca0a-2e74-4c8c-8fda-000000000001"
        case .connectionLost: "997dca0a-2e74-4c8c-8fda-000000000002"
        case .transferCompleted: "997dca0a-2e74-4c8c-8fda-000000000003"
        case .transferFailed: "997dca0a-2e74-4c8c-8fda-000000000004"
        case .operationFailed: "997dca0a-2e74-4c8c-8fda-000000000005"
        }
    }
    var body: String {
        switch self {
        case .connected: L10n.render("Mac에서 폰 연결을 확인했어요")
        case .connectionLost: L10n.render("Mac에서 폰 연결을 다시 확인하고 있어요")
        case .transferCompleted: L10n.render("Mac에서 파일 전송 완료를 확인했어요")
        case .transferFailed: L10n.render("Mac에서 파일 전송을 확인해야 해요")
        case .operationFailed: L10n.render("Mac에서 작업 상태를 확인해야 해요")
        }
    }
}
struct MacOperationalNotificationPolicy {
    private var connected: Bool?, failure: Bool?
    private var transferPhases: [UUID: FileTransferPhase]?
    private var emitted: [MacOperationalNotificationEvent: TimeInterval] = [:]
    private var lastEmission: TimeInterval?
    mutating func connection(_ phase: ConnectionPhase) -> MacOperationalNotificationEvent? {
        let next = phase == .connected
        let previous = connected
        connected = next
        guard let previous, previous != next else { return nil }
        return nil
    }
    mutating func error(_ present: Bool) -> MacOperationalNotificationEvent? {
        let previous = failure
        failure = present
        return previous == false && present ? .operationFailed : nil
    }
    mutating func transfers(_ rows: [FileTransferWork]) -> [MacOperationalNotificationEvent] {
        let previous = transferPhases
        transferPhases = Dictionary(uniqueKeysWithValues: rows.prefix(356).map { ($0.id, $0.phase) })
        guard let previous else { return [] }
        return rows.prefix(356).compactMap { row in
            guard previous[row.id] != row.phase else { return nil }
            switch row.phase {
            case .completed: return .transferCompleted
            case .failed: return .transferFailed
            default: return nil
            }
        }
    }
    mutating func admit(_ event: MacOperationalNotificationEvent, now: TimeInterval) -> Bool {
        guard now.isFinite, lastEmission.map({ now - $0 >= 10 }) ?? true,
            emitted[event].map({ now - $0 >= 60 }) ?? true
        else { return false }
        lastEmission = now
        emitted[event] = now
        return true
    }
}
