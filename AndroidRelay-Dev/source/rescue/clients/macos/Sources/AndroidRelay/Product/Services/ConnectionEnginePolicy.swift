import Foundation

enum ConnectionEnginePolicy {
    enum Status {
        static let pollSeconds: TimeInterval = 2
        static let localRecoverySeconds: TimeInterval = 0.5
        static let pauseSeconds: TimeInterval = 3_600
        static let diagnosticActionCharacters = 24
    }

    enum Discovery {
        static let wirelessPort: UInt16 = 5_555
        static let commandTimeout: TimeInterval = 5
        static let bootstrapTimeout: TimeInterval = 40
        static let initialRetrySeconds: TimeInterval = 0.5
        static let maximumRetrySeconds: TimeInterval = 5
        static let retryMultiplier: Double = 2
        static let reconnectSeconds: TimeInterval = 0.5
        static let screenReconnectSeconds: TimeInterval = 2
        static let staleListFailures = 3
        static let listenerSettleMilliseconds = 700
        static let screenRetrySeconds: TimeInterval = 4
        static let maximumFailureCount = 6
        static let maximumEndpointRetrySeconds: TimeInterval = 5
    }

    enum Direct {
        static let replyTimeoutSeconds: TimeInterval = 35
        static let watchdogSeconds: TimeInterval = 1
        static let networkDebounceMilliseconds = 600
        static let localRelayPort = 8_787
    }

    enum Update {
        static let commandTimeout: TimeInterval = 35
        static let transferTimeout: TimeInterval = 1_800
        static let installTimeout: TimeInterval = 45
        static let identityTimeout: TimeInterval = 10
        static let reconnectPolls = 300
        static let reconnectPollSeconds: TimeInterval = 1
    }

    static let audioReadySeconds: TimeInterval = 15
}
