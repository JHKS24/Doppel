import CryptoKit
import Foundation

public enum RelayNetworkIdentity {
    public static func key(interfaces: [String], gateways: [String], authorizedSSID: String? = nil) -> String {
        let parts = [interfaces.sorted(), gateways.sorted(), authorizedSSID.map { [$0] } ?? []]
        let bytes = (try? JSONEncoder().encode(parts)) ?? Data()
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
}
