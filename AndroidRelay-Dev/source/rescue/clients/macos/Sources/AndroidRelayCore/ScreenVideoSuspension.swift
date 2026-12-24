import CryptoKit
import Foundation

public enum ScreenVideoSuspension {
    public static let capability = "screenVideoSuspensionV1"
    public static let ownerCapability = "screenVideoOwnerSuspensionV1"
    public static let environmentKey = "ANDROID_RELAY_VIDEO_SUSPENSION"

    public static func supported(capabilities: Set<String>, rawVideo: Bool) -> Bool {
        capabilities.contains(rawVideo ? capability : ownerCapability)
    }

    public struct Parser: Sendable {
        private var buffer = Data()
        public init() {}
        public mutating func append(_ bytes: Data) -> [Bool] {
            buffer.append(bytes)
            var result: [Bool] = []
            while let end = buffer.firstIndex(of: 10) {
                let line = String(decoding: buffer[..<end], as: UTF8.self)
                buffer.removeSubrange(...end)
                if line == "ANDROID_RELAY_VIDEO_VISIBILITY_V1 1" {
                    result.append(true)
                } else if line == "ANDROID_RELAY_VIDEO_VISIBILITY_V1 0" {
                    result.append(false)
                }
            }
            if buffer.count > 8192 { buffer = Data(buffer.suffix(8192)) }
            return result
        }
    }

    public static func adbServerSupported(_ server: URL?) -> Bool {
        guard let server,
            let manifest = try? Data(
                contentsOf: server.deletingLastPathComponent().appendingPathComponent("DEPENDENCIES.json")),
            let metadata = try? JSONSerialization.jsonObject(with: manifest) as? [String: Any],
            let expected = metadata["videoSuspensionServerSHA256"] as? String, expected.count == 64,
            let size = try? server.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 16 * 1024 * 1024,
            let bytes = try? Data(contentsOf: server)
        else { return false }
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == expected
    }
}
