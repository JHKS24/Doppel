import CryptoKit
import Foundation

struct V2PreviousTrafficEpoch: Error {}

extension V2KeyMaterial {
    func advancingTraffic(sender: V2Role, epoch: UInt64) -> V2KeyMaterial {
        let previous = sender == .mac ? macKey : phoneKey
        let context = sessionID + Data([sender == .mac ? 0 : 1]) + V2Bytes.be(epoch, count: 4)
        func expand(_ label: String, _ count: Int) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(
                inputKeyMaterial: previous, salt: transcriptHash,
                info: Data(("AndroidRelay/v2/traffic-epoch/" + label + "\0").utf8) + context,
                outputByteCount: count)
        }
        let key = expand("key", 32)
        let iv = expand("iv", 12).withUnsafeBytes { Data($0) }
        return V2KeyMaterial(
            sessionID: sessionID, transcriptHash: transcriptHash,
            macKey: sender == .mac ? key : macKey, phoneKey: sender == .phone ? key : phoneKey,
            macIV: sender == .mac ? iv : macIV, phoneIV: sender == .phone ? iv : phoneIV,
            macFinished: macFinished, phoneFinished: phoneFinished)
    }
}
