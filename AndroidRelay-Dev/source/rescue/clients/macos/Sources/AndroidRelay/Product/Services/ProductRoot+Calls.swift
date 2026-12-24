import AndroidRelayCore
import AppKit
import Combine
import Foundation
import SwiftUI

extension ProductRoot {
    func answerOnMac() async {
        let epoch = mainEpoch
        let identity = phone.callState.identity
        let session = phone.callSessionID
        guard phone.callState.isRinging, service.allows(.calls), !connectedExternalPhoneHeadset,
            await phone.answerUsingPhoneControl(), phone.overlayPreferences.listenOnMac, mainEpoch == epoch,
            phone.callState.identity == identity, phone.callSessionID == session
        else { return }
        await moveCallAudioToMac()
    }

    func moveCallAudioToMac(isCurrent: @escaping () -> Bool = { true }) async {
        let epoch = mainEpoch
        phone.callAudioFailure = nil
        guard service.allows(.calls), let expected = phone.callState.identity else {
            phone.callAudioFailure = .staleEvidence
            return
        }
        if isPhone {
            await forwardCallAudioToOwner(expected)
            return
        }
        guard phone.overlayPreferences.listenOnMac else {
            phone.callAudioFailure = .disabled
            return
        }
        guard pairings.main?.bluetoothID != nil else {
            phone.callAudioFailure = .phoneNotSelected
            return
        }
        let controller = prepareBluetooth()
        await phone.moveCallAudioToMac(using: controller) { [weak self] in
            self?.mainEpoch == epoch && self?.phone.overlayPreferences.listenOnMac == true && isCurrent()
        }
    }

    func moveCallAudioToPhone() {
        if isPhone {
            Task { await forwardCallAudioReleaseToOwner() }
            return
        }
        bluetooth?.routeAudioToPhone()
    }

    func previewIncomingCall() { if !phone.callState.isRinging { incomingCallPanel.preview() } }

    func reconcileIncomingCall(_ state: ProductCallState) {
        incomingCallPanel.trackCalls(from: phone)
        phone.callPanelTracker.postMissed = nil
        phone.onConfirmedMissedCall = { [weak self] row in
            guard let self, !isPhone else { return }
            let epoch = mainEpoch
            Task { [weak self] in
                guard self?.mainEpoch == epoch else { return }
                await RelayUserNotifications.shared.postMissedCall(
                    name: row.displayName, number: row.number,
                    time: Date(timeIntervalSince1970: Double(row.startedAtEpochMilliseconds) / 1000), sessionID: row.id)
            }
        }
        let epoch = mainEpoch
        let session = phone.callSessionID
        let newlyRinging = state.isRinging && !incomingCallPanel.isTrackingIncoming
        let number = state.isRinging ? state.incomingNumber : phone.currentCallNumber
        let contactName = number.flatMap { phone.contactName(for: $0) }
        let currentName = phone.currentCallNumber.flatMap { number in
            phone.currentCallDisplayName == number ? nil : phone.currentCallDisplayName
        }
        let activeRoute: CallPanelAudioRoute =
            connectedExternalPhoneHeadset
            ? .phoneHeadset : (bluetooth?.panelUsesMacAudio == true ? .mac : .phone)
        _ = incomingCallPanel.reconcile(
            state: state, context: epoch.uuidString,
            name: (incomingProfileKey == "\(epoch)|\(number ?? "")" ? incomingProfile?.name : nil) ?? contactName
                ?? currentName,
            number: number, route: activeRoute,
            callsAllowed: service.allows(.calls), actionPending: phone.callActionPending,
            activeCallStartedAt: phone.activeCallStartedAt,
            activeAudio: CallActiveAudio.current(
                outcome: phone.callAudioOutcome,
                macConfirmed: bluetooth?.panelUsesMacAudio == true, externalPhoneAudio: confirmedExternalPhoneAudio),
            showOverlay: phone.shouldShowCallOverlay,
            hideOverlay: { [weak self] in self?.phone.hideOverlayForCurrentCall() },
            message: { [weak self] in
                guard let self, mainEpoch == epoch, phone.callSessionID == session, phone.callState.state == .active,
                    let number = CallPanelSession.messageNumber(incomingCallPanel.session.number)
                else { return }
                openMessages(number: number)
            },
            end: { [weak self] in
                guard let self, mainEpoch == epoch, phone.callState.state == .active else { return }
                Task {
                    guard self.phone.callSessionID == session else { return }
                    await self.phone.endCall()
                }
            })
        if !isPhone, state.isRinging, service.allows(.calls) {
            let session = phone.callSessionID
            Task { [weak self] in
                guard let self, phone.callSessionID == session, phone.callState.isRinging, mainEpoch == epoch else {
                    return
                }
                await RelayUserNotifications.shared.postIncomingCall(
                    caller: contactName ?? number, sessionID: session,
                    control: .current(state: phone.callState, capabilities: service.status?.callCapabilities),
                    phoneHeadset: connectedExternalPhoneHeadset)
            }
        }
        if newlyRinging, phone.overlayPreferences.listenOnMac, service.allows(.calls), pairings.main?.bluetoothID != nil
        {
            prepareBluetooth().refresh()
        }
        guard state.isRinging, service.allows(.calls) else {
            if !incomingCallPanel.isPreview { incomingCallPanel.dismiss() }
            incomingProfileKey = nil
            incomingProfile = nil
            incomingProfileTask?.cancel()
            incomingProfileTask = nil
            if !isPhone {
                RelayUserNotifications.shared.removeIncomingCall(connectionLost: state.state == .unavailable)
            }
            return
        }
        let key = "\(mainEpoch)|\(number ?? "")"
        if incomingProfileKey != key {
            incomingProfileKey = key
            incomingProfile = nil
            incomingProfileTask?.cancel()
            if let number, !number.isEmpty, let target = service.status?.deviceID {
                incomingProfileTask = Task { [weak self] in
                    guard let self else { return }
                    let profile: ProductContactProfile? = try? await service.request(
                        "contactProfile", parameters: ["number": number], feature: .calls, target: target)
                    guard !Task.isCancelled, incomingProfileKey == key, phone.callState.isRinging else { return }
                    incomingProfile = profile
                    showIncomingPanel(phone.callState, number: number)
                }
            }
        }
        showIncomingPanel(state, number: number)
    }

    private func showIncomingPanel(_ state: ProductCallState, number: String?) {
        let epoch = mainEpoch
        let session = phone.callSessionID
        let profilePhoto = incomingProfile?.photo.flatMap { $0.count <= 24_576 ? $0 : nil }
        let route: CallPanelAudioRoute =
            connectedExternalPhoneHeadset
            ? .phoneHeadset : (bluetooth?.panelUsesMacAudio == true ? .mac : .phone)
        let presentation = IncomingCallPresentation(
            route: route, callsAllowed: service.allows(.calls),
            controlReady: state.controlReady, listenOnMac: phone.overlayPreferences.listenOnMac,
            preparingAudio: phone.preparingMacAudio,
            actionPending: phone.callActionPending,
            control: CallControlAvailability.current(state: state, capabilities: service.status?.callCapabilities),
            fields: state.fieldsV2,
            sim: CallSimPresentation.resolve(
                subscriptionID: state.fieldsV2?.subscriptionID,
                roster: phone.subscriptionRosterState, subscriptions: phone.subscriptions))
        incomingCallPanel.show(
            name: incomingProfile?.name ?? incomingCallPanel.session.name,
            number: number, photo: profilePhoto, presentation: presentation,
            answer: { [weak self] in
                guard let self, mainEpoch == epoch, phone.callState.isRinging else { return }
                Task {
                    guard self.phone.callSessionID == session else { return }
                    await self.phone.answerIncomingCall()
                }
            },
            reject: { [weak self] in
                guard let self, mainEpoch == epoch, phone.callState.isRinging else { return }
                Task {
                    guard self.phone.callSessionID == session else { return }
                    await self.phone.rejectIncomingCall()
                }
            })
    }

    private var freshPhoneAudio: ProductBluetoothAudio? {
        if let audio = phone.callState.bluetoothAudio, audio.fieldsV2?.isFresh == true { return audio }
        guard let audio = service.status?.bluetoothAudio, audio.fieldsV2?.isFresh == true else { return nil }
        return audio
    }

    var connectedExternalPhoneHeadset: Bool {
        let own = bluetooth?.localAdapterAddress.map(HandsFreeConnectionPolicy.normalizedAddress)
        return freshPhoneAudio?.devices.contains {
            HandsFreeConnectionPolicy.normalizedAddress($0.address) != own
                && ($0.profiles.contains("hfp") || $0.profiles.contains("le_audio"))
        } == true
    }

    var confirmedExternalPhoneAudio: Bool {
        let own = bluetooth?.localAdapterAddress.map(HandsFreeConnectionPolicy.normalizedAddress)
        return freshPhoneAudio?.fieldsV2?.audioAddresses?.contains {
            HandsFreeConnectionPolicy.normalizedAddress($0) != own
        } == true
    }

    func requestPhoneBluetoothSettings() async -> PhoneBluetoothSettingsResult {
        guard service.status?.bluetoothAudio?.fieldsV2 != nil else {
            return .init(state: .updatePhone, confirmed: false)
        }
        do { return try await service.request("bluetoothSettings", feature: .calls) } catch {
            return .init(state: .unavailable, confirmed: false)
        }
    }

    @discardableResult
    func prepareBluetooth() -> BluetoothCallController {
        if let bluetooth { return bluetooth }
        let controller = BluetoothCallController.forInstallation(canOwnHandsFree: !isPhone)
        let preferences = self.preferences
        controller.setMainDeviceBluetooth(pairings.main?.bluetoothID)
        controller.isActionAllowed = { [weak self, weak controller, weak preferences] in
            guard let self, let policy = preferences?.policy, let address = pairings.main?.bluetoothID else {
                return false
            }
            return policy.connectionPermitted && policy.permits(.calls) && service.status?.policy["calls"] != false
                && controller?.selectedPhoneID == address
        }
        controller.callObservation = { [weak phone] in
            guard let phone else { return (.unknown, nil) }
            let state: HandsFreeConnectionPolicy.CallState =
                switch phone.callState.state {
                case .idle: .idle
                case .ringing: .ringing
                case .active: .active
                case .unavailable: .unknown
                }
            return (state, phone.callStateObservedAt)
        }
        controller.onMainBluetoothSelected = { [weak self] address in
            guard let self, let id = pairings.main?.id else { return }
            Task {
                do { try await pairings.update { $0.setBluetooth(address, for: id) } } catch { service.report(error) }
            }
        }
        controller.$audioState.removeDuplicates().sink { [weak self] state in
            self?.phone.callAudioOutcome = state
        }.store(in: &subscriptions)
        controller.$failure.removeDuplicates().sink { [weak self] failure in
            self?.phone.callAudioFailure = failure
        }.store(in: &subscriptions)
        controller.requestPhoneAnswer = { [weak phone] in Task { await phone?.answerIncomingCall() } }
        controller.requestPhoneEnd = { [weak phone] in Task { await phone?.endCall() } }
        bluetooth = controller
        return controller
    }

    func updateBluetoothLifecycle(createIfEnabled: Bool = false) {
        incomingCallPanel.observe(phone: phone, service: service) { [weak self] in
            guard let self else { return }
            reconcileIncomingCall(phone.callState)
        }
        let policy = preferences.policy
        let enabled =
            phone.overlayPreferences.listenOnMac && pairings.main?.bluetoothID != nil && policy.connectionPermitted
            && policy.permits(.calls)
            && service.status?.policy["calls"] != false
        if !isPhone { installCallAudioOwner() }
        if enabled, createIfEnabled, !isPhone {
            prepareBluetooth().setAutomaticConnectionEnabled(true)
        } else {
            bluetooth?.setAutomaticConnectionEnabled(enabled)
        }
    }
}
