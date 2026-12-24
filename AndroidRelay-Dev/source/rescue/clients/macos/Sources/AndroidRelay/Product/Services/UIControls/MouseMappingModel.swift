import AndroidRelayCore
import Foundation

@MainActor final class MouseMappingModel: ObservableObject {
    enum Capture: Equatable { case idle, listening(MouseSideRole), rejected(MouseSideRole, MouseButtonCaptureError) }
    @Published private(set) var mapping: MouseButtonMapping
    @Published private(set) var capture = Capture.idle
    var onChange: (() -> Void)?
    private let store: MouseButtonMappingStore

    init(store: MouseButtonMappingStore) {
        self.store = store
        mapping = store.load()
    }

    private func commit(_ next: MouseButtonMapping) {
        guard next != mapping else { return }
        mapping = next
        store.save(next)
        onChange?()
    }

    var listeningRole: MouseSideRole? {
        switch capture {
        case .listening(let role), .rejected(let role, _): role
        case .idle: nil
        }
    }

    func beginCapture(_ role: MouseSideRole) { capture = .listening(role) }
    func cancelCapture() { if capture != .idle { capture = .idle } }

    func captured(buttonNumber: Int) {
        guard let role = listeningRole else { return }
        do {
            commit(try mapping.capturing(buttonNumber: buttonNumber, for: role))
            capture = .idle
        } catch let error as MouseButtonCaptureError { capture = .rejected(role, error) } catch { capture = .idle }
    }
    func choose(_ action: MouseButtonAction, for role: MouseSideRole) { commit(mapping.choosing(action, for: role)) }
    func clear(_ role: MouseSideRole) { commit(mapping.clearing(role)) }
    func reset() {
        store.reset()
        capture = .idle
        mapping = .standard
        onChange?()
    }
}
