import AndroidRelayCore
import AppKit
import RelayDesktop
import SwiftUI

@main enum AndroidRelayMain {
    @MainActor static func main() async {
        if let status = AppLifecycleReplacementCommand.runIfRequested(CommandLine.arguments) { exit(status) }
        if CommandLine.arguments.contains("--installation-identity") {
            let identity = RelayIdentity.current
            let values: [String: String] = [
                "bundleIdentifier": identity.bundleIdentifier, "name": identity.name,
                "companionPackage": identity.companionPackage, "adbPort": String(identity.adbPort),
                "keychainService": identity.pairingKeychainService,
                "preferencesSuite": identity.scoped("local.androidrelay.product"),
                "bonjourType": identity.discoveryType,
            ]
            if let data = try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]),
                let text = String(data: data, encoding: .utf8)
            {
                print(text)
            }
            return
        }
        do { try RelayIdentity.current.prepareDoppelProcess() } catch {
            NSLog("Doppel ADB isolation could not be prepared")
            return
        }
        if let status = ClonePairingAuthorizationCommand.runIfRequested(CommandLine.arguments) {
            exit(status)
        }
        if NotificationReplyMaintenanceCommand.isRequested(CommandLine.arguments) {
            exit(await NotificationReplyMaintenanceCommand.runIfRequested(CommandLine.arguments) ?? 1)
        }
        if RelayEnrollmentMigrationCommand.isRequested(CommandLine.arguments) {
            exit(await RelayEnrollmentMigrationCommand.runIfRequested(CommandLine.arguments) ?? 1)
        }
        let lockURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "\(RelayIdentity.current.storageName)/Runtime/main-app.lock")
        do {
            guard let lease = try ApplicationInstanceLock.acquire(at: lockURL) else {
                if !CommandLine.arguments.contains(AppLaunchContract.backgroundSyncArgument),
                    let pid = ApplicationInstanceLock.ownerPID(at: lockURL),
                    let owner = NSRunningApplication(processIdentifier: pid),
                    owner.bundleIdentifier == RelayIdentity.current.scoped("local.androidrelay.app"),
                    let url = owner.bundleURL
                {
                    let configuration = NSWorkspace.OpenConfiguration()
                    configuration.activates = UserWindowActivation.allowed()
                    _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
                    if UserWindowActivation.allowed() { owner.activate(options: [.activateAllWindows]) }
                }
                return
            }
            StartupController.shared.begin()
            withExtendedLifetime(lease) {
                if #available(macOS 15, *) { HostApp.main() } else { LegacyHostApp.main() }
            }
        } catch {
            try? AppLifecycleJournal().record(.instanceLock)
            NSLog("%@ startup failed: instanceLock", RelayIdentity.current.name)
        }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    let root: ProductRoot
    let inputArbiter: MacPhysicalInputArbiter
    let screenSharing: MacScreenSharingFeature
    let mainWindow = RelayMainWindowPresenter()
    private var quitting = false
    override init() {
        let inputArbiter = MacPhysicalInputArbiter()
        self.inputArbiter = inputArbiter
        root = ProductRoot(phone: false, inputArbiter: inputArbiter)
        screenSharing = root.makeMacScreenSharingFeature(
            inputPlatform: CGReverseScreenInputPlatform(arbiter: inputArbiter))
        super.init()
        if MacScreenViewing.offered { screenSharing.install() }
        if #unavailable(macOS 15) { mainWindow.hidesFirstWindow = StartupController.shared.backgroundLaunch }
    }
    func applicationWillFinishLaunching(_ notification: Notification) {
        ProductAppearanceCoordinator.applyStored(from: root)
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        root.startDesktopHooks()
        NSApp.setActivationPolicy(.regular)
        if !root.startup.backgroundLaunch && UserWindowActivation.allowed() { NSApp.activate(ignoringOtherApps: true) }
        Task { await root.startup.startSupervisor() }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !quitting else { return .terminateLater }
        quitting = true
        Task { @MainActor in
            let stopped = await root.closeScreenSessionsBeforeQuit()
            if !stopped {
                quitting = false
                root.appUpdate.cancelRelaunch()
            }
            sender.reply(toApplicationShouldTerminate: stopped)
        }
        return .terminateLater
    }
    func applicationWillTerminate(_ notification: Notification) {
        screenSharing.stop()
        StartupController.shared.finish()
    }
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        !StartupController.shared.backgroundLaunch
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        mainWindow.show()
        return false
    }
}
@MainActor enum HostScenes {
    static func main(_ delegate: AppDelegate) -> some Scene {
        Window(ProductName.app, id: "main") {
            ZStack {
                Color.clear.frame(minWidth: RelayShellWindowLayout.minimumWidth)
                RelayMainWindowContent(root: delegate.root).environment(
                    \.macScreenSharingFeature, delegate.screenSharing)
            }.frame(minHeight: RelayShellWindowLayout.minimumHeight).productLocalization()
                .background(
                    RelayMainWindowRegistration(presenter: delegate.mainWindow).frame(width: .zero, height: .zero))
        }
        .defaultSize(width: RelayShellWindowLayout.defaultWidth, height: RelayShellWindowLayout.defaultHeight)
        .windowResizability(.contentMinSize)
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified)
        .commands {
            RelayShellCommands(root: delegate.root)
            RelayMainWindowOpenerCommands(presenter: delegate.mainWindow)
        }
    }
    static func settings(_ delegate: AppDelegate) -> some Scene {
        Settings {
            RelaySettingsView(root: delegate.root)
                .environment(\.macScreenSharingFeature, delegate.screenSharing)
                .productLocalization()
        }
    }
    static func menuBar(_ delegate: AppDelegate) -> some Scene {
        MenuBarExtra {
            RelayMenuContent(root: delegate.root, showMainWindow: { delegate.mainWindow.show() }).productLocalization()
                .background(
                    RelayMainSceneRegistration(presenter: delegate.mainWindow).frame(width: .zero, height: .zero)
                )
                .background(SettingsNavigationRegistration())
        } label: {
            RelayMenuBarLabel(root: delegate.root)
                .background(
                    RelayMainSceneRegistration(presenter: delegate.mainWindow).frame(width: .zero, height: .zero)
                )
                .background(SettingsNavigationRegistration())
        }.menuBarExtraStyle(.window)
    }
}

@available(macOS 15, *)
struct HostApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private let suppressed = StartupController.shared.backgroundLaunch
    var body: some Scene {
        HostScenes.main(delegate)
            .defaultLaunchBehavior(suppressed ? .suppressed : .automatic)
            .restorationBehavior(suppressed ? .disabled : .automatic)
        HostScenes.settings(delegate)
        HostScenes.menuBar(delegate)
    }
}

struct LegacyHostApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    var body: some Scene {
        HostScenes.main(delegate)
        HostScenes.settings(delegate)
        HostScenes.menuBar(delegate)
    }
}
