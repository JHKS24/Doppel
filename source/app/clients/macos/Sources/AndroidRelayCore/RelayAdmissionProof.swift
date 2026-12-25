import CryptoKit
import Foundation

enum RelayAdmissionProof {
    static let scheme = "RelayAdmissionHMAC1"
    static func base64(_ bytes: Data) -> String {
        bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    static func decode(_ value: String) -> Data? {
        guard
            value.utf8.allSatisfy({
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
            }),
            let bytes = Data(
                base64Encoded: value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
                    + String(repeating: "=", count: (4 - value.utf8.count % 4) % 4)), base64(bytes) == value
        else { return nil }
        return bytes
    }
    static func nonce() -> String { SymmetricKey(size: .bits256).withUnsafeBytes { base64(Data($0)) } }
    static func hash(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
    static func mac(_ input: String, key: Data) -> String {
        base64(Data(HMAC<SHA256>.authenticationCode(for: Data(input.utf8), using: SymmetricKey(data: key))))
    }
    static func verify(_ proof: String, input: String, key: Data) -> Bool {
        guard proof.count == 43, let bytes = decode(proof), bytes.count == 32 else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(
            bytes, authenticating: Data(input.utf8), using: SymmetricKey(data: key))
    }
    static func serverInput(nonce: String, boot: String) -> String {
        "ARAdmission1 server\nGET\n/v2/admission\n\(nonce)\n\(boot)\n"
    }
    static func requestInput(
        method: String = "POST", path: String = "/v2/channels", body: Data, time: String, nonce: String, boot: String
    ) -> String {
        "ARAdmission1 request\n\(method)\n\(path)\n\(hash(body))\n\(time)\n\(nonce)\n\(boot)\n"
    }
    static func responseInput(requestMAC: String, status: Int, body: Data) -> String {
        "ARAdmission1 response\n\(requestMAC)\n\(status)\n\(hash(body))\n"
    }
}
