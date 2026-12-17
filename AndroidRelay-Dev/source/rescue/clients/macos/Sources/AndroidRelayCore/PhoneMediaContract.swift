import CryptoKit
import Foundation

public enum PhoneMediaContract {
    public static let capability = "phoneMediaRangesV1"
    public static let maximumRead = 32_768
    public static let maximumSize: Int64 = 8_589_934_592
}
public struct PhoneMediaLease: Codable, Equatable, Sendable {
    public let leaseID: String, mime: String, revision: String
    public let size: Int64
    public init(leaseID: String, mime: String, revision: String, size: Int64) {
        self.leaseID = leaseID
        self.mime = mime
        self.revision = revision
        self.size = size
    }
    public func validate() throws {
        guard UUID(uuidString: leaseID) != nil, (1...PhoneMediaContract.maximumSize).contains(size),
            mime.range(of: "^(audio|video)/[a-zA-Z0-9.+-]{1,64}$", options: .regularExpression) != nil,
            revision.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil
        else { throw PhoneMediaError.invalid }
    }
    private enum CodingKeys: String, CodingKey { case leaseID, mime, revision, size }
    public init(from decoder: Decoder) throws {
        try mediaFields(decoder, ["leaseID", "mime", "revision", "size"])
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            leaseID: try c.decode(String.self, forKey: .leaseID), mime: try c.decode(String.self, forKey: .mime),
            revision: try c.decode(String.self, forKey: .revision), size: try c.decode(Int64.self, forKey: .size))
        try validate()
    }
}
public struct PhoneMediaChunk: Decodable, Sendable {
    public let offset: Int64, data: String, sha256: String
    private enum CodingKeys: String, CodingKey { case offset, data, sha256 }
    public init(from decoder: Decoder) throws {
        try mediaFields(decoder, ["offset", "data", "sha256"])
        let c = try decoder.container(keyedBy: CodingKeys.self)
        offset = try c.decode(Int64.self, forKey: .offset)
        data = try c.decode(String.self, forKey: .data)
        sha256 = try c.decode(String.self, forKey: .sha256)
        guard offset >= 0, data.utf8.count <= 43_692,
            sha256.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil
        else { throw PhoneMediaError.invalid }
    }
    public func bytes(offset expected: Int64, count: Int) throws -> Data {
        guard count >= 0, count <= PhoneMediaContract.maximumRead, offset == expected,
            let bytes = Data(base64Encoded: data), bytes.count == count,
            SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == sha256
        else { throw PhoneMediaError.sourceChanged }
        return bytes
    }
}
public enum PhoneMediaError: Error, LocalizedError, Equatable, Sendable {
    case invalid, closed, sourceChanged, routeChanged, busy
    public var errorDescription: String? {
        switch self {
        case .sourceChanged: L10n.render("폰 파일이 바뀌었어요. 목록에서 다시 선택해 주세요")
        case .routeChanged, .closed: L10n.render("연결이 바뀌어 재생을 멈췄어요")
        case .busy: L10n.render("다른 재생 요청이 진행 중이에요")
        case .invalid: L10n.render("직접 재생할 수 없는 파일이에요")
        }
    }
}
private struct MediaField: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}
private func mediaFields(_ decoder: Decoder, _ allowed: Set<String>) throws {
    guard try decoder.container(keyedBy: MediaField.self).allKeys.allSatisfy({ allowed.contains($0.stringValue) })
    else { throw PhoneMediaError.invalid }
}
