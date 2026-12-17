import AndroidRelayCore

enum ConnectionRouteLabel: Equatable {
    case disconnected, usb, wifiWirelessDebugging, wifiLegacyADB, local, internet
    case sameNetworkUnverified, publicRelay, macRelay, directUDP, relayedUDP, unknown, notUsed
    case nativeLAN
    case internetDirect, internetServer

    static func current(connected: Bool, local: Bool, device: AndroidDevice?) -> ConnectionRouteLabel {
        guard connected else { return .disconnected }
        guard local else { return .internet }
        guard let device else { return .local }
        switch device.transport {
        case .usb: return .usb
        case .network:
            return device.serial.hasSuffix("._adb-tls-connect._tcp") ? .wifiWirelessDebugging : .wifiLegacyADB
        case .emulator, .unknown: return .local
        }
    }

    init(path: ShellRouteSnapshot.Path) {
        switch path {
        case .inactive: self = .notUsed
        case .unknown: self = .unknown
        case .usb: self = .usb
        case .sameWiFiTLS: self = .wifiWirelessDebugging
        case .sameWiFiLegacy: self = .wifiLegacyADB
        case .sameWiFiUnverified: self = .sameNetworkUnverified
        case .publicRelay: self = .publicRelay
        case .localRelay: self = .macRelay
        case .directUDP: self = .directUDP
        case .relayedUDP: self = .relayedUDP
        case .nativeLAN: self = .nativeLAN
        case .nativeDirect: self = .internetDirect
        case .wssRelay: self = .internetServer
        }
    }

    var namesRelay: Bool { self == .publicRelay || self == .macRelay || self == .relayedUDP || self == .internetServer }

    var title: String {
        switch self {
        case .disconnected: L10n.render("연결 끊김")
        case .usb: "USB"
        case .wifiWirelessDebugging: L10n.render("같은 Wi-Fi, 무선 디버깅")
        case .wifiLegacyADB: L10n.render("같은 Wi-Fi, 기존 ADB")
        case .local: L10n.render("USB나 같은 Wi-Fi")
        case .internet: L10n.render("인터넷")
        case .sameNetworkUnverified: L10n.render("같은 네트워크, 암호화 확인 안 됨")
        case .publicRelay: L10n.render("인터넷 서버 경유")
        case .macRelay: L10n.render("이 Mac의 서버 경유")
        case .directUDP: L10n.render("직접 연결(UDP)")
        case .relayedUDP: L10n.render("중계 연결(UDP)")
        case .unknown: L10n.render("경로 확인 안 됨")
        case .notUsed: L10n.render("아직 사용 안 함")
        case .nativeLAN: L10n.render("같은 네트워크, 직접 연결")
        case .internetDirect: L10n.render("인터넷, 직접 연결")
        case .internetServer: L10n.render("서버 경유")
        }
    }

    var warning: String? {
        self == .wifiLegacyADB ? L10n.render("이 연결에서는 화면 영상이 암호화되지 않아요.") : nil
    }

    static func menuTitle(internet: Bool, usb: Bool) -> String {
        internet ? L10n.render("인터넷") : usb ? "USB" : L10n.render("같은 Wi-Fi")
    }
}

struct ConnectionRouteRowsPresentation: Equatable {
    struct Row: Equatable, Identifiable {
        let id: String
        let title: String
        let route: ConnectionRouteLabel
    }
    let rows: [Row]
    let note: String?
    let warning: String?

    init(snapshot: ShellRouteSnapshot, internet: Bool) {
        let control = ConnectionRouteLabel(path: snapshot.control)
        var rows: [Row]
        if internet {
            rows = [
                Row(id: "control", title: L10n.render("마지막 제어 경로"), route: control),
                Row(id: "bulk", title: L10n.render("마지막 대용량 전송 경로"), route: ConnectionRouteLabel(path: snapshot.bulk)),
            ]
            note = L10n.render("인터넷 경로는 마지막으로 전송에 성공한 경로예요. 다음 전송은 다른 경로를 쓸 수 있어요.")
        } else {
            rows = [Row(id: "control", title: L10n.render("현재 경로"), route: control)]
            note = nil
        }
        if snapshot.screen != .inactive, internet || snapshot.screen != snapshot.control {
            rows.append(
                Row(id: "screen", title: L10n.render("화면 경로"), route: ConnectionRouteLabel(path: snapshot.screen)))
        }
        self.rows = rows
        warning = snapshot.legacyMirrorUnencrypted ? ConnectionRouteLabel.wifiLegacyADB.warning : control.warning
    }
}
