public enum HandsFreeCrashGuard {
    public enum Reason: String, Codable, Sendable { case interruptedFrameworkSession, persistenceUnavailable }
}
