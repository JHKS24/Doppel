import AndroidRelayCore
import Foundation

public struct MirrorLabUnlockNetwork: Equatable, Sendable {
    public enum Path: Sendable { case usb, sameWiFi, internet, unknown }
    public var path: Path
    public let inputLatencyMS: Double?
    public init(path: Path = .unknown, inputLatencyMS: Double? = nil) {
        self.path = path
        self.inputLatencyMS = inputLatencyMS.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    }
    public static var guidance: String {
        L10n.text("USB나 같은 빠른 Wi-Fi에서 가장 잘 동작해요. 5G는 느려서 실패할 수 있고, 다른 Wi-Fi처럼 인터넷을 거치는 연결에서도 실패할 수 있어요.")
    }
    public var isSlow: Bool { path == .internet || (inputLatencyMS ?? 0) >= 250 }
    var frameTimeout: Double { isSlow ? 5 : 2 }
    public var summary: String {
        let route: String =
            switch path {
            case .usb: L10n.text("현재 연결: USB")
            case .sameWiFi: L10n.text("현재 연결: 같은 Wi-Fi")
            case .internet: L10n.text("현재 연결: 인터넷 경유. 5G인지 다른 Wi-Fi인지는 구분하지 못해요.")
            case .unknown: L10n.text("현재 연결 경로를 확인하는 중이에요")
            }
        guard let inputLatencyMS else { return route + "\n" + L10n.text("입력 응답 시간은 아직 측정하지 못했어요") }
        return route + "\n"
            + L10n.render("입력 응답 시간: \(Int(min(inputLatencyMS.rounded(), 1_000_000)))ms. 화면 반응 시간과는 달라요.")
    }
    public var failureAdvice: String {
        summary + "\n" + Self.guidance + "\n" + L10n.text("자동으로 다시 시도하지 않아요. 폰 상태와 연결을 확인해 주세요.")
    }
}
