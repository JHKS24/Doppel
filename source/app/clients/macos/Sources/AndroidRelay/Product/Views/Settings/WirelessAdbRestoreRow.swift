import AndroidRelayCore
import SwiftUI

struct WirelessAdbRestoreRow: View {
    @ObservedObject var service: ProductService
    @State private var state: PhoneWirelessAdbRestoreConsent.State?
    @State private var failure: WirelessAdbRestoreWords.Failure?
    @State private var saving = false
    @State private var reading = false

    private var deviceID: String? { service.isConnected ? service.mainDeviceID : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
            Toggle(
                L10n.render(LocalizedContent(stringLiteral: WirelessAdbRestoreWords.title)),
                isOn: Binding(get: { state?.allowed ?? false }, set: { save($0) })
            )
            .disabled(deviceID == nil || state == nil || saving)
            .settingsSearchTarget("wireless-restore")
            Text(L10n.render(LocalizedContent(stringLiteral: WirelessAdbRestoreWords.explanation)))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text(WirelessAdbRestoreWords.line(state: state, failure: failure, connected: deviceID != nil))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if failure == .readFailed || (failure == .changedOwner && state == nil), deviceID != nil {
                Button(L10n.render("다시 읽기")) { Task { await read() } }.disabled(saving || reading)
            }
        }
        .task(id: deviceID) { await read() }
        .onChange(of: deviceID) {
            state = nil
            failure = nil
        }
    }

    private func read() async {
        guard let device = deviceID else {
            state = nil
            failure = nil
            return
        }
        reading = true
        defer { reading = false }
        do {
            let value = try await service.wirelessAdbRestoreConsent(deviceID: device)
            guard deviceID == device else { return }
            state = value
            failure = nil
        } catch {
            guard deviceID == device else { return }
            state = nil
            failure = WirelessAdbRestoreWords.failure(error, reading: true)
        }
    }

    private func save(_ allowed: Bool) {
        guard let device = deviceID, !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                let value = try await service.setWirelessAdbRestoreConsent(allowed, deviceID: device)
                guard deviceID == device else { return }
                state = value
                failure = nil
            } catch {
                guard deviceID == device else { return }
                let reason = WirelessAdbRestoreWords.failure(error)
                await read()
                guard deviceID == device else { return }
                if failure == nil { failure = reason }
            }
        }
    }
}

enum WirelessAdbRestoreWords {
    enum Failure: Equatable { case unsupported, changedOwner, notReady, saveFailed, readFailed }

    static let title = "폰 재시작 후 무선 디버깅 자동 복원"
    static let explanation =
        "켜 두면 다음 재시작부터 지금 페어링으로 폰의 무선 디버깅을 다시 켜요. 폰에서 무선 디버깅을 끄면 다시 재시작하거나 켜기를 누를 때까지 꺼진 채로 둬요. 이 스위치를 꺼도 지금 켜진 무선 디버깅은 그대로예요."

    static func failure(_ error: any Error, reading: Bool = false) -> Failure {
        if case ProductError.changedDevice = error { return .changedOwner }
        let text = String(describing: error).lowercased()
        if text.contains("capability") || text.contains("unsupported") { return .unsupported }
        if reading { return .readFailed }
        switch error {
        case ProductError.remote("permission"), ProductError.remote("unavailable"): return .notReady
        default: return .saveFailed
        }
    }

    static func line(state: PhoneWirelessAdbRestoreConsent.State?, failure: Failure?, connected: Bool) -> String {
        switch failure {
        case .unsupported?: return L10n.render("폰 앱을 업데이트해야 이 기능을 쓸 수 있어요.")
        case .changedOwner?: return L10n.render("폰 연결이 바뀌었어요. 지금 연결된 폰을 확인해 주세요.")
        case .notReady?: return L10n.render("지금은 복원할 수 없어요. 폰 연결과 개발자 옵션, 설정 권한을 확인해 주세요.")
        case .saveFailed?: return L10n.render("저장하지 못했어요. 다시 시도해 주세요.")
        case .readFailed?: return L10n.render("저장된 선택을 읽지 못했어요.")
        case nil: break
        }
        guard connected else { return L10n.render("폰과 연결되면 바꿀 수 있어요.") }
        guard let state else { return L10n.render("확인하는 중") }
        switch state.status {
        case .disabled: return L10n.render("자동 복원을 쓰지 않아요.")
        case .nextBoot: return L10n.render("다음 재시작부터 복원해요.")
        case .pending: return L10n.render("재시작 뒤 복원 조건을 기다리고 있어요.")
        case .blockedThisBoot: return L10n.render("이번 부팅에서는 자동으로 켜지 않아요. 지금 연결하려면 폰 조작의 켜기를 눌러 주세요.")
        case .wirelessEnabled: return L10n.render("지금 무선 디버깅이 켜져 있어요.")
        case .unavailable: return L10n.render("지금은 복원할 수 없어요. 폰 연결과 개발자 옵션, 설정 권한을 확인해 주세요.")
        }
    }
}
