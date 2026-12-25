import AndroidRelayCore
import Foundation

enum MirrorLabStatusReply {
    static func decode(_ bytes: Data, expectedDeviceID: String?) throws -> ProductStatus {
        let status = try JSONDecoder().decode(ProductReply.self, from: bytes).decode(ProductStatus.self)
        guard status.deviceID == expectedDeviceID else { throw ConnectionEngineError.authentication }
        return status
    }
}

public enum MirrorLabStatusReadDiagnostic {
    public enum Phase: String, Sendable { case request, decode, identity }
    public static func fields(_ error: Error, phase: Phase) -> [String: String] {
        var fields = ["phase": phase.rawValue, "reason": ConnectionFailure.classify(error).rawValue]
        switch error {
        case DecodingError.keyNotFound:
            fields["phase"] = "decode"
            fields["reason"] = "missingField"
        case DecodingError.typeMismatch:
            fields["phase"] = "decode"
            fields["reason"] = "typeMismatch"
        case DecodingError.valueNotFound:
            fields["phase"] = "decode"
            fields["reason"] = "missingValue"
        case DecodingError.dataCorrupted:
            fields["phase"] = "decode"
            fields["reason"] = "invalidData"
        case CommandRunnerError.timeout, GatewayError.timedOut, V2Error.expired, MobileDataError.timeout:
            fields["reason"] = "timeout"
        case ProductError.remote: fields["reason"] = "remoteRefusal"
        case ConnectionEngineError.authentication: fields["phase"] = "identity"
        default: break
        }
        return fields
    }
}
