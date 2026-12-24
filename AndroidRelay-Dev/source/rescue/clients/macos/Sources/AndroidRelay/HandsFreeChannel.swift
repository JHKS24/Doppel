import Foundation
@preconcurrency import IOBluetooth

@MainActor protocol HandsFreeChannel: AnyObject {
    var onEvent: ((HandsFreeChannelEvent) -> Void)? { get set }
    var retirementIsComplete: Bool { get }
    func connect()
    func disconnect()
    func audioToMac()
    func audioToPhone()
    func disconnectAudio()
}

extension HandsFreeChannel { var retirementIsComplete: Bool { false } }

enum HandsFreeChannelEvent: Equatable, Sendable {
    case connected(Int), disconnected(Int), audioOpened(Int), audioClosed(Int)
}

@MainActor final class SystemHandsFreeChannel: NSObject, HandsFreeChannel, IOBluetoothHandsFreeDeviceDelegate {
    var onEvent: ((HandsFreeChannelEvent) -> Void)?
    private var device: IOBluetoothHandsFreeDevice!
    private var connecting = false
    private var retirementRequested = false
    var retirementIsComplete: Bool {
        retirementRequested && !connecting && !device.isConnected && !device.isSCOConnected()
    }
    init?(address: String) {
        super.init()
        guard let phone = IOBluetoothDevice(addressString: address),
            let channel = IOBluetoothHandsFreeDevice(device: phone, delegate: self)
        else { return nil }
        device = channel
    }
    func connect() {
        connecting = true
        retirementRequested = false
        device.connect()
    }
    func disconnect() {
        retirementRequested = true
        device.disconnect()
    }
    func audioToMac() { device.transferAudioToComputer() }
    func audioToPhone() { device.transferAudioToPhone() }
    func disconnectAudio() { device.disconnectSCO() }
    nonisolated func handsFree(_ device: IOBluetoothHandsFree!, connected status: NSNumber!) {
        let code = Int(status?.int32Value ?? -1)
        Task { @MainActor [weak self] in
            guard let self else { return }
            connecting = false
            if retirementRequested { self.device.disconnect() }
            onEvent?(.connected(code))
        }
    }
    nonisolated func handsFree(_ device: IOBluetoothHandsFree!, disconnected status: NSNumber!) {
        let code = Int(status?.int32Value ?? -1)
        Task { @MainActor [weak self] in
            self?.connecting = false
            self?.onEvent?(.disconnected(code))
        }
    }
    nonisolated func handsFree(_ device: IOBluetoothHandsFree!, scoConnectionOpened status: NSNumber!) {
        let code = Int(status?.int32Value ?? -1)
        Task { @MainActor [weak self] in self?.onEvent?(.audioOpened(code)) }
    }
    nonisolated func handsFree(_ device: IOBluetoothHandsFree!, scoConnectionClosed status: NSNumber!) {
        let code = Int(status?.int32Value ?? -1)
        Task { @MainActor [weak self] in self?.onEvent?(.audioClosed(code)) }
    }
}
