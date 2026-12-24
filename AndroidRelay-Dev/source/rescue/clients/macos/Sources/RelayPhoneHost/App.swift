import AndroidRelayCore
import AppKit
import RelayDesktop
import SwiftUI

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        if !ProcessInfo.processInfo.arguments.contains("--quick"), UserWindowActivation.allowed() {
            NSApp.activate(ignoringOtherApps: true)
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
@main struct HostApp: App {
    init() {
        do { try RelayIdentity.current.prepareDoppelProcess() } catch {
            fatalError("Clone ADB isolation could not be prepared")
        }
    }
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var root = ProductRoot(phone: true)
    var body: some Scene {
        Window(L10n.render("전화와 문자"), id: "main") {
            RelayPhoneView(root: root).task {
                root.startDesktopHooks()
            }.productLocalization()
        }
        .defaultSize(width: RelayPhoneHandoffMetrics.width, height: RelayPhoneHandoffMetrics.height)
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button(MacAboutPanel.title) { MacAboutPanel.show() }
            }
        }
    }
}
