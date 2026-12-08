import Foundation

public enum InputCoordinateTrace {
    public static let capability = "inputCoordinateTraceV1"
    public static func adbServerSupported(_ server: URL?) -> Bool { false }
    public static func enabled(environment: [String: String] = ProcessInfo.processInfo.environment,
                               debug: Bool = _isDebugAssertConfiguration(), developer: Bool = false) -> Bool { false }
    public static func runtimeEnabled(environment: [String: String]? = nil) -> Bool { false }
    public static func line(id: Int64, stage: Int, route: Int, fields: [String: Double]) -> String { "" }
    public static func validated(_ line: String) -> String? { nil }
    public struct Parser: Sendable {
        public init() {}
        public mutating func append(_ bytes: Data) -> [String] { [] }
    }
}
