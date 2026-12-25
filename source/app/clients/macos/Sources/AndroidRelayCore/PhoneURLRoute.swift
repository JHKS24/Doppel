import Foundation

public struct PhoneURLRoute: Equatable, Sendable {
    public enum Kind: Sendable { case phone, message, quick }
    public let kind: Kind
    public let number: String
    public static func parse(_ url: URL) -> PhoneURLRoute? {
        if url.scheme?.lowercased() == RelayIdentity.current.phoneURLScheme, url.host?.lowercased() == "quick" {
            return PhoneURLRoute(kind: .quick, number: "")
        }
        guard let scheme = url.scheme?.lowercased(), ["tel", "sms"].contains(scheme) else { return nil }
        let raw =
            url.absoluteString.dropFirst(scheme.count + 1).trimmingPrefix("//").split(
                separator: "?", maxSplits: 1, omittingEmptySubsequences: false
            ).first.map(String.init) ?? ""
        guard let decoded = raw.removingPercentEncoding, decoded.count <= 120 else { return nil }
        let number = PhoneNumberFormatting.withoutDisplayFormatting(decoded)
        guard !number.isEmpty,
            number.allSatisfy({ $0.isNumber || "+-*#(). ".contains($0) })
        else { return nil }
        return PhoneURLRoute(kind: scheme == "tel" ? .phone : .message, number: number)
    }
}
