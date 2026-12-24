import AndroidRelayCore
import Foundation

struct PhoneFilePickerRequestReceipt: Codable, Equatable {
    enum State: String, Codable { case awaitingPhone }
    let ticket: String
    let state: State
}

extension ProductService {
    var phoneShowsRequestNotice: Bool { status?.requestNoticesReady == true }
    var canRequestPhoneFilePicker: Bool {
        isConnected && allows(.files) && status?.phoneFilePickerRequestsSupported == true
    }
    func requestPhoneFilePicker() async throws -> PhoneFilePickerRequestReceipt {
        guard canRequestPhoneFilePicker, let target = mainDeviceID else { throw ProductError.notConnected }
        let id = UUID().uuidString.lowercased()
        let receipt: PhoneFilePickerRequestReceipt = try await request(
            "phoneFilePickerRequest", feature: .files,
            target: target, requestID: id)
        guard receipt.ticket == id else { throw ProductError.invalidFile }
        return receipt
    }
}
