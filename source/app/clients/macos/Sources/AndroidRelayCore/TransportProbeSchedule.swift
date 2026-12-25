import Foundation

public enum TransportProbeSchedule {
    public static func delay(afterFailure attempt: Int) -> TimeInterval {
        switch attempt {
        case 0: 0.5
        case 1: 1
        case 2: 2
        case 3: 5
        case 4: 10
        default: 30
        }
    }
    public static func fallbackDelay(hasSignal: Bool, hasBestPath: Bool) -> TimeInterval? {
        hasSignal && !hasBestPath ? 30 : nil
    }
}
