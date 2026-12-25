import Foundation

public enum BackgroundWork {
    @concurrent public static func run<Value: Sendable>(
        _ operation: @Sendable () throws -> Value
    ) async throws -> Value {
        try Task.checkCancellation()
        let value = try operation()
        try Task.checkCancellation()
        return value
    }
}
