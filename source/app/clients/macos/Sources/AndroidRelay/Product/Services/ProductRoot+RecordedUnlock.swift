import AndroidRelayCore
import Foundation

extension ProductRoot {
    func makeRecordedUnlock() -> any RecordedUnlockPort {
        let backend = ScrcpyRecordedUnlock(
            environment: .init(
                window: { [weak self] in self?.mirror.recordedUnlockWindow },
                access: { [unlockRecordings] in unlockRecordings.access(deviceID: $0) },
                phone: { [weak self] device in
                    guard let self, service.mainDeviceID == device, service.allows(.screen) else {
                        throw RecordedUnlockFailure.unavailable
                    }
                    let epoch = service.identityEpoch
                    let result: PhoneControlWireState = try await service.request(
                        PhoneControlContract.stateAction, feature: .screen, target: device)
                    guard service.mainDeviceID == device, service.identityEpoch == epoch, service.allows(.screen) else {
                        throw RecordedUnlockFailure.disconnected
                    }
                    return result
                }))
        mirror.onRecordedUnlockWindowChanged = { [weak backend] in backend?.windowChanged() }
        mirror.onRecordedUnlockReceipt = { [weak backend] owner, packet in
            if let packet { backend?.receive(packet, ownerID: owner) } else { backend?.transportLost(ownerID: owner) }
        }
        return backend
    }
}
