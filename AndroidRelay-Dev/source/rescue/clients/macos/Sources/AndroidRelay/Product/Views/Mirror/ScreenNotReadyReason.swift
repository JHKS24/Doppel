import AndroidRelayCore
import Foundation

struct ScreenNotReadyFacts: Equatable {
    var sharing: Bool?
    var paired: Bool?
    var preparation: String?
    var developerOptions: Bool?
    var usbDebugging: Bool?
    var wireless: Bool?
    var canEnableWireless = false
    var enableRefusal: PhoneADBUserEnable.Reason?
    var onWiFi: Bool?
    var hotspot = false
    var debuggingPausedForApp = false
    var macScreenOn = true
    var canEnablePhoneFeature = false

    init() {}

    init(
        status: ProductStatus, macScreenOn: Bool = true, canEnablePhoneFeature: Bool = false,
        enableRefusal: PhoneADBUserEnable.Reason? = nil, debuggingPausedForApp: Bool = false
    ) {
        sharing = status.policy["screen"]
        paired = status.phoneAdbPaired
        preparation = status.phoneAdbReady == true ? "ready" : status.screenPreparation
        developerOptions = status.developerOptionsEnabled
        usbDebugging = status.usbDebuggingEnabled
        wireless = status.wirelessDebuggingEnabled
        canEnableWireless = status.phoneAdbCanUserEnable == true
        onWiFi = status.phoneOnWifi
        hotspot = status.phoneHotspotAddresses?.isEmpty == false
        self.enableRefusal = enableRefusal
        self.macScreenOn = macScreenOn
        self.canEnablePhoneFeature = canEnablePhoneFeature
        self.debuggingPausedForApp =
            debuggingPausedForApp || status.debuggingBlocked == PhoneConnectionDebugging.appInUse
    }
}

enum ScreenNotReadyReason: Equatable {
    enum Possibility: Equatable { case notPrepared, askingOnPhone, wirelessOff, wirelessStuck, approvalRemoved, useUSB }
    case sharingOff(PhoneControlNeed)
    case debuggingPausedForApp
    case approvalNeeded(removed: Bool)
    case developerOptionsOff
    case noWiFi(restarted: Bool, hotspot: Bool, usbDebugging: Bool)
    case wirelessOff(restarted: Bool, canEnable: Bool)
    case enableRefused(PhoneControlNeed)
    case unclear(restarted: Bool, [Possibility])

    static func resolve(_ issue: ScreenGatewayIssue?, _ facts: ScreenNotReadyFacts) -> Self? {
        guard issue == .phoneSetup || issue == .unavailable(.shellNotReady) else { return nil }
        if facts.sharing == false || !facts.macScreenOn {
            return .sharingOff(.screenFeatureOff(macOn: facts.macScreenOn, canEnablePhone: facts.canEnablePhoneFeature))
        }
        if facts.preparation == "untrusted" { return .approvalNeeded(removed: true) }
        if facts.paired == false { return .approvalNeeded(removed: false) }
        guard issue != .phoneSetup, facts.preparation != "ready" else { return nil }
        let restarted = facts.preparation == "restarted"
        if facts.debuggingPausedForApp { return .debuggingPausedForApp }
        if facts.developerOptions == false { return .developerOptionsOff }
        if facts.onWiFi == false {
            return .noWiFi(restarted: restarted, hotspot: facts.hotspot, usbDebugging: facts.usbDebugging != false)
        }
        if facts.wireless == false {
            if let refusal = facts.enableRefusal,
                let need = PhoneControlNeed.mirrorADB(
                    refusal, macFeatureOn: facts.macScreenOn,
                    canEnablePhone: facts.canEnablePhoneFeature)
            {
                return .enableRefused(need)
            }
            return .wirelessOff(restarted: restarted, canEnable: facts.canEnableWireless)
        }
        if facts.onWiFi == true, facts.wireless == true {
            return .unclear(restarted: restarted, [.askingOnPhone, .wirelessStuck, .useUSB])
        }
        var cases: [Possibility] = [.notPrepared]
        cases.append(facts.wireless == nil ? .wirelessOff : .wirelessStuck)
        if facts.paired == nil { cases.append(.approvalRemoved) }
        return .unclear(restarted: restarted, cases)
    }

    var title: String {
        switch self {
        case .sharingOff(let need), .enableRefused(let need): need.reason
        case .debuggingPausedForApp: L10n.render("폰에서 고른 앱을 쓰는 동안 디버깅을 꺼 뒀어요")
        case .approvalNeeded(true): L10n.render("폰이 이 앱의 디버깅 승인을 풀었어요")
        case .approvalNeeded(false): L10n.render("폰에서 화면 제어를 아직 승인하지 않았어요")
        case .developerOptionsOff: L10n.render("폰의 개발자 옵션이 꺼져 있어요")
        case .noWiFi(true, _, _), .wirelessOff(true, _), .unclear(true, _): L10n.render("폰을 다시 켜서 화면 준비가 풀렸어요")
        case .wirelessOff(false, _): L10n.render("무선 디버깅이 꺼져 있어요")
        case .noWiFi(false, _, _): L10n.render("폰 화면을 시작할 준비가 필요해요")
        case .unclear(false, let cases):
            cases.contains(.askingOnPhone) ? L10n.render("폰의 무선 디버깅에 연결하지 못했어요") : L10n.render("폰 화면을 시작할 준비가 필요해요")
        }
    }

    var detail: String? {
        switch self {
        case .sharingOff(let need), .enableRefused(let need): need.detail
        case .debuggingPausedForApp: L10n.render("폰에서 홈 화면으로 가면 다시 켜져요. 그 뒤에 다시 열어 주세요.")
        case .approvalNeeded: L10n.render("폰 앱의 ‘ADB 페어링’에서 ‘페어링 코드로 기기 페어링’을 눌러 페어링해 주세요.")
        case .developerOptionsOff: L10n.render("폰 설정에서 개발자 옵션을 켠 뒤 무선 디버깅을 켜 주세요.")
        case .noWiFi(_, true, true):
            L10n.render("폰이 핫스팟만 쓰고 있어 Mac이 다시 준비할 수 없어요. USB로 한 번 연결하거나 폰을 Wi-Fi에 연결해 주세요. 한 번 준비되면 핫스팟에서도 열려요.")
        case .noWiFi(_, true, false):
            L10n.render("폰이 핫스팟만 쓰고 있어 Mac이 다시 준비할 수 없어요. 폰을 Wi-Fi에 연결하거나, USB 디버깅을 켜고 USB로 연결해 주세요.")
        case .noWiFi(_, false, true):
            L10n.render(
                "폰이 Wi-Fi에 연결되어 있지 않아 Mac이 다시 준비할 수 없어요. USB로 한 번 연결하거나 폰을 Wi-Fi에 연결해 주세요. 한 번 준비되면 모바일 데이터에서도 열려요.")
        case .noWiFi(_, false, false):
            L10n.render("폰이 Wi-Fi에 연결되어 있지 않아 Mac이 다시 준비할 수 없어요. 폰을 Wi-Fi에 연결하거나, USB 디버깅을 켜고 USB로 연결해 주세요.")
        case .wirelessOff(_, true): L10n.render("폰 화면을 쓰려면 디버깅이 켜져 있어야 해요. 버튼을 누르면 폰에 켜 달라고 요청해요.")
        case .wirelessOff(_, false): L10n.render("폰 화면을 쓰려면 디버깅이 켜져 있어야 해요. 폰의 개발자 옵션에서 켜거나 USB로 연결해 주세요.")
        case .unclear: L10n.render("이런 경우일 수 있어요")
        }
    }

    var lines: [String] {
        guard case .unclear(_, let cases) = self else { return [] }
        return cases.map(Self.line)
    }

    private static func line(_ value: Possibility) -> String {
        switch value {
        case .notPrepared: L10n.render("폰을 다시 켠 뒤 아직 준비하지 못했어요. USB로 한 번 연결하거나 폰을 Wi-Fi에 연결해 주세요.")
        case .askingOnPhone: L10n.render("폰이 이 Wi-Fi에서 무선 디버깅을 허용할지 묻고 있어요. 폰에서 허용해 주세요.")
        case .wirelessOff: L10n.render("무선 디버깅이 꺼져 있어요. 폰에서 켜 주세요.")
        case .wirelessStuck: L10n.render("무선 디버깅이 멈춰 있어요. 폰에서 껐다가 다시 켜 주세요.")
        case .approvalRemoved: L10n.render("폰이 이 앱의 디버깅 승인을 풀었어요. 폰 앱에서 다시 페어링해 주세요.")
        case .useUSB: L10n.render("그래도 안 되면 USB로 한 번 연결해 주세요.")
        }
    }

    var fix: PhoneControlNeed.Fix? {
        switch self {
        case .sharingOff(let need), .enableRefused(let need): need.fix
        case .approvalNeeded, .developerOptionsOff: .setUpADB
        case .wirelessOff(_, true): .requestMirrorADBEnable
        case .debuggingPausedForApp, .noWiFi, .wirelessOff(_, false), .unclear: nil
        }
    }

    var fixTitle: String? {
        fix == .requestMirrorADBEnable
            ? L10n.render("무선 디버깅 켜기") : PhoneControlNeed(reason: title, detail: nil, fix: fix).fixTitle
    }

    var need: PhoneControlNeed {
        PhoneControlNeed(
            reason: title, detail: ([detail].compactMap { $0 } + lines).joined(separator: "\n"),
            fix: fix ?? .retryScreen)
    }

    var helperText: String { ([title, detail].compactMap { $0 } + lines).joined(separator: "\n") }

    static func issue(preparation: ScreenOperationFailure?, path: ScreenPathNotice?) -> ScreenGatewayIssue? {
        if let path, !path.suggestion, let refusal = path.refusal { return refusal }
        guard case .gateway(let error)? = preparation else { return nil }
        return ScreenGatewayIssue.classify(error)
    }

    @MainActor static func current(root: ProductRoot) -> Self? {
        guard root.mirror.wantsScreen, let status = root.service.status, status.deviceID == root.pairings.main?.deviceID
        else { return nil }
        return resolve(
            issue(preparation: root.mirror.preparationFailure, path: .current(root: root)),
            ScreenNotReadyFacts(
                status: status, macScreenOn: root.preferences.policy.permits(.screen),
                canEnablePhoneFeature: root.service.canEnablePhoneFeaturesForSetup,
                enableRefusal: root.service.mirrorADBEnableFailure))
    }
}
