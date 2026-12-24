import AndroidRelayCore
import Combine
import Foundation

@MainActor
final class ActivityCenter: ObservableObject {
    @Published private(set) var message = L10n.render("준비됨")
    @Published private(set) var errorMessage: String?
    @Published private(set) var phoneWakeOutcome: PhoneWakeOutcome?
    @Published private var operationCount = 0

    var isBusy: Bool { operationCount > 0 }

    func update(_ message: String) {
        if phoneWakeOutcome != nil { phoneWakeOutcome = nil }
        if self.message != message { self.message = message }
        if errorMessage != nil { errorMessage = nil }
    }

    func note(_ message: String) {
        guard errorMessage == nil, phoneWakeOutcome == nil, !isBusy else { return }
        update(message)
    }

    func acknowledgeError() {
        guard errorMessage != nil else { return }
        errorMessage = nil
        if phoneWakeOutcome != nil { phoneWakeOutcome = nil }
        message = L10n.render("준비됨")
    }

    func report(_ error: Error, message: String? = nil) {
        if phoneWakeOutcome != nil { phoneWakeOutcome = nil }
        errorMessage = message ?? error.localizedDescription
        self.message = L10n.render("확인 필요")
    }

    func reportPhoneWake(_ outcome: PhoneWakeOutcome) {
        update(PhoneWakePresentation.text(outcome))
        phoneWakeOutcome = outcome
        if case .failed = outcome { errorMessage = message }
    }

    func perform(
        _ message: String,
        operation: @MainActor () async throws -> Void
    ) async {
        operationCount += 1
        update(message)
        defer { operationCount -= 1 }
        do {
            try await operation()
        } catch {
            report(error)
        }
    }
}
