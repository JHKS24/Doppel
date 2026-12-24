import AndroidRelayCore
import Foundation

enum PhoneRequestInterruption: Error, Sendable { case authorizationChangedAfterDispatch }

@MainActor protocol PhoneDataTransport: AnyObject {
    var status: ProductStatus? { get }
    var activeTransport: ProductConnectionMode { get }
    var isConnected: Bool { get }
    var phonePolicy: ProductPolicy { get }
    var negotiatedCapabilities: Set<String> { get }
    func allows(_ feature: ProductFeature) -> Bool
    func request<T: Decodable & Sendable>(
        _ action: String, parameters: [String: String],
        feature: ProductFeature?, target: String?, as type: T.Type
    ) async throws -> T
    func report(_ error: Error)
}

extension ProductService: PhoneDataTransport {
    var phonePolicy: ProductPolicy { preferences.policy }
    var negotiatedCapabilities: Set<String> { Set(session?.channel.negotiatedCapabilities ?? []) }
}

@MainActor protocol IdentifiedPhoneDataTransport: PhoneDataTransport {
    func request<T: Decodable & Sendable>(
        _ action: String, parameters: [String: String],
        feature: ProductFeature?, target: String?, requestID: String, as type: T.Type
    ) async throws -> T
}
extension ProductService: IdentifiedPhoneDataTransport {}

extension PhoneDataTransport {
    var negotiatedCapabilities: Set<String> { [] }
    func phoneRequest<T: Decodable & Sendable>(
        _ action: String, parameters: [String: String] = [:],
        feature: ProductFeature? = nil, target: String? = nil, requestID: String? = nil, as type: T.Type = T.self
    ) async throws -> T {
        if let requestID, let transport = self as? any IdentifiedPhoneDataTransport {
            return try await transport.request(
                action, parameters: parameters, feature: feature,
                target: target, requestID: requestID, as: type)
        }
        guard requestID == nil || status?.actionReceiptsAvailable != true else { throw V2Error.capabilityRequired }
        return try await request(action, parameters: parameters, feature: feature, target: target, as: type)
    }
}
