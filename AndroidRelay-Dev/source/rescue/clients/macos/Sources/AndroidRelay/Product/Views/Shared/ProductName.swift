import AndroidRelayCore

public enum ProductName {
    public static func app(_ identity: RelayIdentity) -> String { identity.name }
    public static var app: String { app(shownIdentity) }
    public static var screen: String { app + " Screen" }
    nonisolated(unsafe) static var previewIdentity: RelayIdentity?
    private static var shownIdentity: RelayIdentity { previewIdentity ?? .current }
}
