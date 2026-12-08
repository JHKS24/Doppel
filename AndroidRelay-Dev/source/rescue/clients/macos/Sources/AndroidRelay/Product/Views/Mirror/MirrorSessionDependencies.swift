import AndroidRelayCore
import Foundation

@MainActor protocol MirrorConnectionProviding: AnyObject {
    var selectedDevice: AndroidDevice? { get }
    var currentMainDeviceID: String? { get }
    func tool(_ kind: ExternalTool) -> ToolState
    func isLocalBridge(_ serial: String) -> Bool
    func isVerifiedTLSRoute(_ serial: String) -> Bool
    func protectionSnapshot(fallbackSerial: String) async -> ADBConnectionSnapshot?
}

extension ConnectionController: MirrorConnectionProviding {}
extension MirrorConnectionProviding {
    func isVerifiedTLSRoute(_ serial: String) -> Bool { false }
}

@MainActor protocol MirrorEngineLaunching: AnyObject {
    func launchScrcpy(executableURL: URL, serial: String, options: ScrcpyOptions,
                      stream: ScreenStreamSession.Launch?, wakeDevice: Bool,
                      mirrorUI: MirrorUIPayload?, presentOnStart: Bool,
                      onUIEvent: @escaping @MainActor (MirrorUIEvent) -> Void,
                      onWindowClosed: @escaping @MainActor () -> Void,
                      onFirstFrame: @escaping @MainActor () -> Void,
                      onTermination: @escaping @MainActor (Int32) -> Void) async throws -> ExternalProcessHandle
    func isRunning(_ handle: ExternalProcessHandle) -> Bool
    func activate(_ handle: ExternalProcessHandle)
    func refreshCapture(_ handle: ExternalProcessHandle) throws
    func rotateDevice(_ handle: ExternalProcessHandle) throws
    func guardVerification(_ handle: ExternalProcessHandle) -> MirrorRendererVerification
    func sendMirrorUIState(_ payload: MirrorUIPayload, to handle: ExternalProcessHandle)
    func terminate(_ handle: ExternalProcessHandle)
}

extension ExternalLauncher: MirrorEngineLaunching {}

@MainActor protocol MirrorStartupPresenting: AnyObject {
    var state: MirrorPresentationState { get set }
    var action: ((MirrorUIAction) -> Void)? { get set }
    var onClose: (() -> Void)? { get set }
    func show(title: String, activate: Bool)
    func hide()
}

extension MirrorStartupWindow: MirrorStartupPresenting {}
