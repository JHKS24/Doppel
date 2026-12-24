import AndroidRelayCore
import SwiftUI

struct MacNotificationPermissionSection: View {
    let enabled: Bool
    @ObservedObject var pairings: PairedDeviceStore
    let controller: MacNotificationController
    let producer: RelayUserNotifications
    @ObservedObject var operationalProducer: MacOperationalStatusProducer
    @ObservedObject var bannerSource: MacBannerNotificationSource
    @State private var preview = false
    @State private var message = ""
    @State private var posting = false
    @State private var remember = MacNotificationRemember.State.checking
    @State private var failedRemember: Bool?
    @State private var saving = false
    @State private var revoking = false
    @State private var readGeneration = 0
    private var pairingID: String? {
        guard let device = pairings.main, device.cleanupPending != true else { return nil }
        return try? RelayPairingCredentials(device: device, commitFloor: { _ in }).pairingID
    }
    private func readRemember() {
        readGeneration += 1
        let generation = readGeneration
        let principal = pairingID
        remember = .checking
        Task {
            let state = await MacNotificationRemember.settledRead(controller, pairingID: principal)
            guard generation == readGeneration, principal == pairingID else { return }
            remember = state
            if let saved = state.preview { preview = saved }
        }
    }
    private func setRemember(_ value: Bool) {
        guard let pairingID, !saving else { return }
        saving = true
        let current = remember
        let chosen = preview
        Task {
            let outcome = await MacNotificationRemember.set(
                value, pairingID: pairingID, preview: chosen, current: current, editor: controller)
            saving = false
            guard self.pairingID == pairingID else {
                readRemember()
                return
            }
            failedRemember = {
                if case .failed = outcome { return value }
                return nil
            }()
            if let line = MacNotificationRemember.message(outcome) { message = line }
            readRemember()
        }
    }
    private var storageLocked: Bool { !enabled || pairingID == nil || remember == .checking || saving || revoking }
    private func setPreview(_ value: Bool) {
        guard !storageLocked, let principal = pairingID else { return }
        preview = value
        guard remember.preview != nil else { return }
        saving = true
        let scope = MacNotificationRemember.approvalScope(remember)
        Task {
            let saved = (try? await controller.setGrant(principal, preview: value, scope: scope)) != nil
            saving = false
            guard self.pairingID == principal else {
                readRemember()
                return
            }
            if !saved { message = L10n.render("Mac 알림 권한을 저장하지 못했어요. 다시 시도해 주세요.") }
            readRemember()
        }
    }
    var body: some View {
        Section(L10n.render("폰에서 Mac 알림")) {
            Toggle(
                L10n.render("다른 앱의 보이는 배너"),
                isOn: Binding(
                    get: { bannerSource.isSupported && bannerSource.isEnabled }, set: { bannerSource.setEnabled($0) })
            )
            .disabled(!enabled || !bannerSource.isSupported)
            if !bannerSource.isSupported {
                Text(L10n.render("이 macOS의 배너 형식은 아직 확인되지 않았어요")).font(.caption).foregroundStyle(.secondary)
            } else if bannerSource.state == .permissionRequired {
                Text(L10n.render("시스템 설정에서 손쉬운 사용 권한을 허용해 주세요")).font(.caption).foregroundStyle(.secondary)
            }

            Toggle(L10n.render("연결과 전송 상태 알림 만들기"), isOn: $operationalProducer.enabled)
            Toggle(L10n.render("본문도 표시"), isOn: Binding(get: { preview }, set: { setPreview($0) }))
                .disabled(storageLocked)
            Toggle(
                L10n.render(LocalizedContent(stringLiteral: MacNotificationRemember.title)),
                isOn: Binding(get: { remember.remembered }, set: { setRemember($0) })
            )
            .disabled(storageLocked)
            .help(L10n.render(LocalizedContent(stringLiteral: MacNotificationRemember.explanation)))
            Text(L10n.render(LocalizedContent(stringLiteral: MacNotificationRemember.explanation)))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if remember == .checking {
                HStack(spacing: RelayMetrics.Spacing.xs) {
                    ProgressView().controlSize(.small)
                    Text(
                        L10n.render(
                            LocalizedContent(
                                stringLiteral: revoking ? "Mac 알림 권한을 끄는 중이에요" : MacNotificationRemember.checkingLine))
                    ).font(.caption)
                }
            }
            if remember == .unavailable {
                HStack {
                    Text(L10n.render(LocalizedContent(stringLiteral: MacNotificationRemember.unavailableLine))).font(
                        .caption)
                    Spacer(minLength: 0)
                    Button(L10n.render("다시 시도")) {
                        if let failedRemember { setRemember(failedRemember) } else { readRemember() }
                    }.disabled(!enabled || pairingID == nil)
                }
            }
            Button(L10n.render("주 기기에 Mac 알림 보기 허용")) {
                guard let principal = pairingID, !saving else { return }
                let scope = MacNotificationRemember.approvalScope(remember)
                let chosen = preview
                saving = true
                Task {
                    let approved = (try? await controller.setGrant(principal, preview: chosen, scope: scope)) != nil
                    saving = false
                    guard self.pairingID == principal else {
                        readRemember()
                        return
                    }
                    message =
                        !approved
                        ? L10n.render("Mac 알림 권한을 저장하지 못했어요. 다시 시도해 주세요.")
                        : scope == .pairing ? L10n.render("이 기기의 허용을 기억해요") : L10n.render("현재 연결에 Mac 알림 보기를 허용했어요")
                    readRemember()
                }
            }.disabled(storageLocked).settingsTrailing()
            Button(L10n.render("Mac 알림 권한 끄기")) {
                guard !revoking else { return }
                revoking = true
                message = ""
                failedRemember = nil
                remember = .checking
                Task {
                    let controller = controller
                    let outcome = await MacNotificationRemember.revoke { try await controller.revokeConsent() }
                    revoking = false
                    message = MacNotificationRemember.message(outcome)
                    readRemember()
                }
            }.disabled(revoking).settingsTrailing()
            Button(L10n.render("Mac 상태 알림 보내기")) {
                guard !posting else { return }
                posting = true
                message = ""
                Task {
                    defer { posting = false }
                    guard await producer.requestAuthorization() else {
                        message = L10n.render("Mac 알림 권한이 필요해요")
                        return
                    }
                    let submitted = await producer.postStatus(
                        title: L10n.render("\(ProductName.app) 상태"), body: L10n.render("Mac 상태 알림 전달을 확인할 수 있어요"))
                    message =
                        submitted
                        ? L10n.render("알림을 보냈어요. Mac 알림 센터에서 확인해 주세요")
                        : L10n.render("상태 알림을 보내지 못했어요. Mac 알림 표시 설정을 확인해 주세요")
                }
            }.disabled(!enabled || posting).settingsTrailing()
            Text(L10n.render("최근 2개, 보이는 배너만, 과거 기록과 답장 제외, 잠금 시 내용 숨김"))
                .font(.caption).foregroundStyle(.secondary)
            if !message.isEmpty { Text(message).font(.caption) }
        }
        .onAppear { readRemember() }
        .onChange(of: MacNotificationSelection(device: pairings.main?.id, pairing: pairingID)) { _, _ in
            preview = false
            failedRemember = nil
            message = ""
            readRemember()
        }
    }
}

struct MacNotificationSelection: Equatable {
    let device: String?
    let pairing: String?
}
