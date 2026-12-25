import AndroidRelayCore
import Foundation

struct RecordedUnlockState: Equatable, Sendable {
    var automatic: Bool?
    var failure: String?
    var activity: RecordedUnlockActivity = .idle
    var saved: [String] = []
    var previous: [String] = []
}

@MainActor protocol RecordedUnlockPort: AnyObject {
    func state(deviceID: String) async -> RecordedUnlockState
    func setAutomatic(_ value: Bool, deviceID: String) async -> RecordedUnlockState
    var canRecord: Bool { get }
    func record(deviceID: String) async
    func record(deviceID: String, path: MirrorLabUnlockPath) async
    func manage(_ action: RecordingAction, deviceID: String, path: MirrorLabUnlockPath) async throws
    func stopRecording()
    func cancelRecording()
    func screenOpenRequested(deviceID: String)
    func phoneBecameInteractive(deviceID: String)
    var changedNotification: Notification.Name? { get }
}

@MainActor final class StoredRecordedUnlock: RecordedUnlockPort {
    private let owner: MirrorLabUnlockOwner
    init(owner: MirrorLabUnlockOwner) { self.owner = owner }

    func state(deviceID: String) async -> RecordedUnlockState { await update(nil, deviceID: deviceID) }
    func setAutomatic(_ value: Bool, deviceID: String) async -> RecordedUnlockState {
        await update(value, deviceID: deviceID)
    }
    var canRecord: Bool { false }
    func record(deviceID: String) async {}
    func screenOpenRequested(deviceID: String) {}
    var changedNotification: Notification.Name? { MirrorLabUnlockPreferences.changedNotification }

    private func update(_ value: Bool?, deviceID: String) async -> RecordedUnlockState {
        do {
            let access = owner.access(deviceID: deviceID)
            let metadata: MirrorLabUnlockMetadata
            if let value {
                metadata = try await access.setAutomatic(value)
            } else {
                metadata = try await access.metadata()
            }
            return .init(
                automatic: metadata.automatic,
                failure: metadata.notice.flatMap(MirrorLabUnlockMacroError.init(rawValue:))?.localizedDescription)
        } catch {
            return .init(
                automatic: nil, failure: ((error as? MirrorLabUnlockMacroError) ?? .storage).localizedDescription)
        }
    }
}

extension RecordedUnlockPort {
    func manage(_ action: RecordingAction, deviceID: String, path: MirrorLabUnlockPath) async throws {
        throw MirrorLabUnlockMacroError.notConfigured
    }
    func record(deviceID: String, path: MirrorLabUnlockPath) async { await record(deviceID: deviceID) }
    func stopRecording() {}
    func cancelRecording() {}
    func phoneBecameInteractive(deviceID: String) {}
}
