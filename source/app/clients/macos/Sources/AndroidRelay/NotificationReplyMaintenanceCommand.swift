public enum NotificationReplyMaintenanceCommand {
    public static let argument = "--prepare-reply-journal-rollback"
    public static func isRequested(_ arguments: [String]) -> Bool {
        arguments.dropFirst().contains { $0.hasPrefix(argument) }
    }
    @MainActor public static func runIfRequested(_ arguments: [String]) async -> Int32? {
        run(arguments)
    }
    static func run(_ arguments: [String]) -> Int32? {
        isRequested(arguments) ? 64 : nil
    }
}
