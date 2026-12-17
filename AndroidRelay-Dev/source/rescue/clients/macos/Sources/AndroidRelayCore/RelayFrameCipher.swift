import CryptoKit
import Foundation
import Security

public enum RelayFrameCipherError: LocalizedError, Sendable {
    case invalidKey
    case invalidFrame
    case unsupportedVersion(UInt8)
    case authenticationFailed

    public var errorDescription: String? {
        switch self {
        case .invalidKey: L10n.render("릴레이 암호화 키가 올바르지 않아요.")
        case .invalidFrame: L10n.render("암호화된 릴레이 프레임이 손상됐어요.")
        case .unsupportedVersion(let version): L10n.render("지원하지 않는 암호화 프레임 버전이에요: \(version)")
        case .authenticationFailed: L10n.render("릴레이 프레임 인증에 실패했어요.")
        }
    }
}

public struct RelayFrameCipher: Sendable {
    public static let keyByteCount = 32
    private static let frameVersion: UInt8 = 1
    private static let nonceByteCount = 12
    private static let tagByteCount = 16

    private let key: SymmetricKey?
    private let secureSession: V2SecureSession?

    public init(keyData: Data) throws {
        guard keyData.count == Self.keyByteCount else { throw RelayFrameCipherError.invalidKey }
        key = SymmetricKey(data: keyData)
        secureSession = nil
    }

    public init(base64URLKey: String) throws {
        guard let data = Data(base64URLString: base64URLKey) else {
            throw RelayFrameCipherError.invalidKey
        }
        try self.init(keyData: data)
    }

    public init(secureSession: V2SecureSession) {
        self.key = nil
        self.secureSession = secureSession
    }

    public func seal(_ plaintext: Data, kind: V2RecordKind) throws -> Data {
        guard let secureSession else { throw V2Error.handshakeRequired }
        _ = try V2RecordPayload.decode(plaintext, kind: kind)
        return try secureSession.seal(plaintext, kind: kind)
    }

    public func openRecord(_ frame: Data) throws -> V2OpenedRecord {
        guard let secureSession else { throw V2Error.handshakeRequired }
        let record = try secureSession.open(frame)
        let message = try V2RecordPayload.decode(record.plaintext, kind: record.kind)
        return V2OpenedRecord(kind: record.kind, counter: record.counter, plaintext: record.plaintext, message: message)
    }

    public func seal(_ plaintext: Data) throws -> Data {
        try seal(plaintext, nonceData: Data.random(count: Self.nonceByteCount))
    }

    public func open(_ frame: Data) throws -> Data {
        guard let key else { throw V2Error.handshakeRequired }
        let minimumSize = 1 + Self.nonceByteCount + Self.tagByteCount
        guard frame.count >= minimumSize else { throw RelayFrameCipherError.invalidFrame }
        guard frame[frame.startIndex] == Self.frameVersion else {
            throw RelayFrameCipherError.unsupportedVersion(frame[frame.startIndex])
        }

        let nonceStart = frame.index(after: frame.startIndex)
        let ciphertextStart = frame.index(nonceStart, offsetBy: Self.nonceByteCount)
        let tagStart = frame.index(frame.endIndex, offsetBy: -Self.tagByteCount)
        do {
            let box = try AES.GCM.SealedBox(
                nonce: AES.GCM.Nonce(data: frame[nonceStart..<ciphertextStart]),
                ciphertext: frame[ciphertextStart..<tagStart],
                tag: frame[tagStart..<frame.endIndex]
            )
            return try AES.GCM.open(box, using: key)
        } catch {
            throw RelayFrameCipherError.authenticationFailed
        }
    }

    func seal(_ plaintext: Data, nonceData: Data) throws -> Data {
        guard let key else { throw V2Error.handshakeRequired }
        guard nonceData.count == Self.nonceByteCount else { throw RelayFrameCipherError.invalidFrame }
        let nonce = try AES.GCM.Nonce(data: nonceData)
        let box = try AES.GCM.seal(plaintext, using: key, nonce: nonce)
        var frame = Data([Self.frameVersion])
        frame.append(nonceData)
        frame.append(box.ciphertext)
        frame.append(box.tag)
        return frame
    }
}

extension Data {
    fileprivate init?(base64URLString: String) {
        var value = base64URLString.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        value += String(repeating: "=", count: (4 - value.count % 4) % 4)
        self.init(base64Encoded: value)
    }

    fileprivate static func random(count: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw RelayFrameCipherError.invalidFrame
        }
        return Data(bytes)
    }
}
