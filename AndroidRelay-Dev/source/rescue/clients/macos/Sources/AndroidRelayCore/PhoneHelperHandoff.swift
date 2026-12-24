import Foundation

public enum PhoneSessionRole: Sendable { case owner, forwardingHelper }

public enum PhoneHelperHandoff {
    public static func parentURL(for url: URL) -> URL? {
        guard let route = PhoneURLRoute.parse(url) else { return nil }
        if route.kind == .message { return url }
        var value = URLComponents()
        value.scheme = RelayIdentity.current.phoneURLScheme
        value.host = "quick"
        let number =
            route.kind == .quick
            ? URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "number" }
            )?.value ?? ""
            : route.number
        guard number.isEmpty || (CallDialGrammar.normalize(number)?.filter(\.isNumber).count).map({ $0 <= 20 }) == true
        else { return nil }
        value.queryItems = [URLQueryItem(name: "number", value: number)]
        return value.url
    }
    public static func parentBundle(of helper: URL) -> URL? {
        guard helper.pathExtension == "app", helper.deletingLastPathComponent().lastPathComponent == "Helpers",
            helper.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "Contents"
        else { return nil }
        let parent = helper.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return parent.pathExtension == "app" ? parent : nil
    }
}
