import Foundation

enum RelayNativeReadySignal {
    static let capability = "nativePeerReadyV1"
    static func permits(type: String?, lane: Int32, association: Int32, negotiated: Bool) -> Bool {
        negotiated && type == "ready" && lane == 0 && (0...1).contains(association)
    }
}
