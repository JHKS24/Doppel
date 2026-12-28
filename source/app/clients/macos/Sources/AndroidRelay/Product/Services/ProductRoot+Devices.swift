import AndroidRelayCore
import AppKit
import Combine
import Foundation
import SwiftUI

extension ProductRoot {
    func selectMainDevice(_ id: String?) {
        Task { do { try await pairings.update { try $0.select(id) } } catch { service.report(error) } }
    }

    func setDeviceMode(_ mode: PairedDeviceMode) {
        Task { do { try await pairings.update { $0.setMode(mode) } } catch { service.report(error) } }
    }

    func assignDevice(_ id: String?, to role: PairedDeviceMode) {
        Task { do { try await pairings.update { try $0.assign(id, to: role) } } catch { service.report(error) } }
    }

    func renamePairedDevice(_ id: String, name: String) {
        Task { do { try await pairings.update { $0.rename(id, name: name) } } catch { service.report(error) } }
    }

    func stopPreviousMainDevice() async {
        if let device = pairings.main,
            let credentials = try? RelayPairingCredentials(device: device, commitFloor: { _ in })
        {
            await MacFinderController.shared.retire(principal: credentials.pairingID)
        }
        offlineContentSyncTask?.cancel()
        await offlineContentWriteTask?.value
        invalidateOfflineContentContext()
        externalPhoneLinks.deviceChanged()
        audio.stop()
        if pairings.main != nil { screenRestoration.clear() }
        mainEpoch = UUID()
        screenGeneration = UUID()
        nextScreenAttempt = .distantPast
        cancelScreenAttempt()
        pendingScreenApplication = nil
        applicationLaunchAttempts.cancelPending()
        appWindows.stopAll(reason: .deviceChanged)
        mirror.stop(reason: .deviceChanged)
        _ = await mirror.protection.finishPendingRelease()
        await mirror.finishInputRelease()
        service.setMainDevice(nil)
        mobileData.stop()
        backgroundClipboard.reconcile(enabled: false, status: nil, serial: nil, adbURL: nil)
        resetClipboardDeviceContext()
        collections.reset()
        phone.reset()
        recentContent.reset()
        if recentContent.range.days != nil { recentContent.range = .all }
        if recentContent.fileRange.days != nil { recentContent.fileRange = .all }
        bluetooth?.setAutomaticConnectionEnabled(false)
        bluetooth?.setMainDeviceBluetooth(nil)
        localStatusNotifications.setMainDevice(nil)
    }

    func activateMainDevice() {
        activateClipboardHistory()
        connection.setMainDevice(
            serials: pairings.main?.adbSerials ?? [], deviceID: pairings.main?.deviceID,
            adbPort: pairings.main?.configuration.screenADBPort ?? 5555,
            wirelessBootstrapEnabled: pairings.main?.wirelessBootstrapEnabled == true)
        service.setMainDevice(pairings.main?.deviceID)
        localStatusNotifications.setMainDevice(pairings.main?.id, sourceDeviceID: pairings.main?.deviceID)
        bluetooth?.setMainDeviceBluetooth(pairings.main?.bluetoothID)
        if !isPhone, preferences.policy.connectionPermitted,
            preferences.policy.automaticTransport || preferences.policy.connectionMode == .mobileData
        {
            mobileData.start()
        }
    }

    func toggleAudio() {
        if audio.isRequested {
            audio.stop()
            return
        }
        guard service.allows(.screen), let identity = service.status?.deviceID,
            let route = service.playbackRoute
        else { return }
        audio.start(deviceID: identity, route: route, captureMode: preferences.policy.audioCaptureMode)
    }

    func reconcileAudio() {
        audio.reconcile(
            deviceID: pairings.main?.deviceID, route: service.playbackRoute,
            permitted: preferences.policy.connectionPermitted && preferences.policy.permits(.screen)
                && service.status?.policy[ProductFeature.screen.rawValue] != false,
            captureMode: preferences.policy.audioCaptureMode)
    }
}
