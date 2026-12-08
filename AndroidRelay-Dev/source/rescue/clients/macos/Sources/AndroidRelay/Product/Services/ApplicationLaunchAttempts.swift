import Combine
import Foundation

@MainActor final class ApplicationLaunchAttempts: ObservableObject {
    struct Attempt: Equatable, Identifiable {
        enum State { case pending, acknowledged, failed, superseded }
        let id: UUID
        let deviceID: String
        let package: String
        var state: State
    }
    @Published private(set) var attempts: [Attempt] = []
    func begin(id: UUID, deviceID: String, package: String) {
        var next = attempts.map { value in
            var value = value
            if value.state == .pending { value.state = .superseded }
            return value
        }
        next.append(Attempt(id: id, deviceID: deviceID, package: package, state: .pending))
        attempts = Array(next.suffix(128))
    }
    func finish(id: UUID, acknowledged: Bool) {
        guard let index = attempts.firstIndex(where: { $0.id == id && $0.state == .pending }) else { return }
        var next = attempts
        next[index].state = acknowledged ? .acknowledged : .failed
        attempts = next
    }
    func cancelPending() {
        attempts = attempts.map { value in
            var value = value
            if value.state == .pending { value.state = .superseded }
            return value
        }
    }
}
