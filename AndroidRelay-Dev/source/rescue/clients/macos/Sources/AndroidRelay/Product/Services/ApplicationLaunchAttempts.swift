import Combine
import Foundation

@MainActor final class ApplicationLaunchAttempts: ObservableObject {
    struct Attempt: Equatable, Identifiable {
        enum State { case pending, acknowledged, failed, superseded }
        let id: UUID
        let deviceID: String
        let package: String
        var state: State
        var recordRecent = false
    }
    @Published private(set) var attempts: [Attempt] = []
    func begin(id: UUID, deviceID: String, package: String, recordRecent: Bool = false) {
        var next = attempts.map { value in
            var value = value
            if value.state == .pending { value.state = .superseded }
            return value
        }
        next.append(Attempt(id: id, deviceID: deviceID, package: package, state: .pending, recordRecent: recordRecent))
        attempts = Array(next.suffix(128))
    }
    func finish(id: UUID, acknowledged: Bool, defaults: UserDefaults = .standard) {
        guard let index = attempts.firstIndex(where: { $0.id == id && $0.state == .pending }) else { return }
        var next = attempts
        next[index].state = acknowledged ? .acknowledged : .failed
        if acknowledged, next[index].recordRecent {
            let data = defaults.data(forKey: RecentAppHistory.storageKey) ?? Data()
            var history = (try? JSONDecoder().decode(RecentAppHistory.self, from: data)) ?? RecentAppHistory()
            history.record(next[index].package, deviceID: next[index].deviceID)
            if let data = try? JSONEncoder().encode(history) { defaults.set(data, forKey: RecentAppHistory.storageKey) }
        }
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
