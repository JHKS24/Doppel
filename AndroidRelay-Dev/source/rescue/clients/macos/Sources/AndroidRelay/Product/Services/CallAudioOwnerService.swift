import AndroidRelayCore
import Foundation

extension ProductRoot {
    private var callAudioDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "\(RelayIdentity.current.storageName)/Runtime")
    }
    func installCallAudioOwner() {
        guard !isPhone, callAudioOwner == nil, !ProductDiagnostics.isTestExecutable(CommandLine.arguments.first ?? "")
        else { return }
        do {
            callAudioOwner = try CallAudioOwnerIPC(directory: callAudioDirectory) { [weak self] request in
                await self?.handleCallAudioOwnerRequest(request) ?? .unavailable
            }
        } catch { callAudioOwnerUnavailable = true }
    }
    func handleCallAudioOwnerRequest(_ request: CallAudioOwnerRequest) async -> CallAudioOwnerReply {
        guard !Task.isCancelled, (try? request.validate()) != nil else { return .unknown }
        guard !isPhone, service.allows(.calls), phone.callState.identity == request.call else { return .staleCall }
        if request.action == .moveToPhone {
            bluetooth?.routeAudioToPhone()
        } else {
            await moveCallAudioToMac {
                !Task.isCancelled && request.expiresAtUptime > ProcessInfo.processInfo.systemUptime
            }
        }
        for _ in 0..<100 {
            guard !Task.isCancelled, request.expiresAtUptime > ProcessInfo.processInfo.systemUptime else {
                return .unknown
            }
            guard phone.callState.identity == request.call else { return .staleCall }
            switch bluetooth?.audioState {
            case .macConfirmed: return .macConfirmed
            case .returnUnconfirmed: return .unknown
            case .phoneControlled, nil: return request.action == .moveToPhone ? .phoneControlled : .unavailable
            default: break
            }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return .unknown }
        }
        return .unknown
    }
    func forwardCallAudioToOwner(_ call: CallIdentity) async {
        let reply = await CallAudioOwnerIPC.request(
            CallAudioOwnerRequest(action: .moveToMac, call: call), directory: callAudioDirectory)
        guard phone.callState.identity == call else { return }
        phone.callAudioOwnerResult = reply
        phone.callAudioOutcome = reply == .macConfirmed ? .macConfirmed : .returnUnconfirmed
    }
    func forwardCallAudioReleaseToOwner() async {
        guard let call = phone.callState.identity else { return }
        let reply = await CallAudioOwnerIPC.request(
            CallAudioOwnerRequest(action: .moveToPhone, call: call), directory: callAudioDirectory)
        guard phone.callState.identity == call else { return }
        phone.callAudioOwnerResult = reply
        phone.callAudioOutcome = reply == .phoneControlled ? .phoneControlled : .returnUnconfirmed
    }
}
