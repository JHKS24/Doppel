import Foundation

public enum ScreenStreamContract {
    public static func privateHandoff(token: String) throws -> Data {
        let json = try V2JSON.encode(
            V2HelperHandoff(
                version: 2, operation: .screenStart,
                nonce: token, expiresAfterMs: 5000))
        return V2Bytes.be(UInt64(json.count), count: 4) + json
    }
    public static let format = "scrcpy-raw-v1"
    public static func command(apkPath: String, scid: String, token: String, mediaFormat: String? = nil) throws
        -> String
    {
        guard scid.range(of: "^[0-7][0-9a-f]{7}$", options: .regularExpression) != nil,
            token.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
            mediaFormat == nil || mediaFormat == GoogleScreenMediaSignal.formatName
        else {
            throw ScreenGuardError.invalidReply
        }
        _ = try ScreenGuardClient.shellCommand(apkPath: apkPath, session: UUID().uuidString)
        let mediaArgument = mediaFormat.map { " \($0)" } ?? ""
        return
            "CLASSPATH='\(apkPath)' app_process / local.androidrelay.companion.relay.ScreenStreamShellMain \(scid) --private-stdin-v2\(mediaArgument)"
    }
}
