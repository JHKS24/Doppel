import AndroidRelayCore
import AppKit
import Foundation

@main
enum AndroidRelayLoginItem {
    @MainActor
    static func main() async {
        do { try RelayIdentity.current.prepareProcess() } catch { return }
        let journal = AppLifecycleJournal()
        guard let applicationURL = parentApplicationURL() else {
            try? journal.record(.parentNotFound)
            return
        }
        let lockURL = AppLifecycleJournal.defaultURL.deletingLastPathComponent().appending(path: "supervisor.lock")
        guard let lease = try? ApplicationInstanceLock.acquire(at: lockURL) else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        configuration.arguments = [AppLaunchContract.backgroundSyncArgument]
        do {
            var parent: NSRunningApplication
            if let index = CommandLine.arguments.firstIndex(of: AppLaunchContract.superviseArgument),
                CommandLine.arguments.indices.contains(index + 1), let pid = Int32(CommandLine.arguments[index + 1]),
                let running = NSRunningApplication(processIdentifier: pid),
                running.bundleIdentifier == AppLaunchContract.applicationBundleIdentifier,
                running.bundleURL == applicationURL
            {
                parent = running
            } else if CommandLine.arguments.contains(AppLaunchContract.superviseArgument) {
                return
            } else if let existing = NSRunningApplication.runningApplications(
                withBundleIdentifier: AppLaunchContract.applicationBundleIdentifier
            )
            .first(where: { $0.bundleURL == applicationURL && !$0.isTerminated }) {
                parent = existing
            } else {
                parent = try await NSWorkspace.shared.openApplication(at: applicationURL, configuration: configuration)
            }
            while true {
                await ParentTermination.wait(parent)
                guard try journal.admitRelaunch(terminatedPID: parent.processIdentifier) else { break }
                parent = try await NSWorkspace.shared.openApplication(at: applicationURL, configuration: configuration)
            }
        } catch { try? journal.record(.parentOpen) }
        withExtendedLifetime(lease) {}
    }

    private static func parentApplicationURL() -> URL? {
        guard Bundle.main.bundleIdentifier == AppLaunchContract.loginItemBundleIdentifier,
            let candidate = AppLaunchContract.parentApplicationURL(for: Bundle.main.bundleURL),
            Bundle(url: candidate)?.bundleIdentifier == AppLaunchContract.applicationBundleIdentifier
        else { return nil }
        return candidate
    }
}

@MainActor private final class ParentTermination {
    private var continuation: CheckedContinuation<Void, Never>?
    private var observer: NSObjectProtocol?
    static func wait(_ parent: NSRunningApplication) async {
        let waiter = ParentTermination()
        await withCheckedContinuation { continuation in
            waiter.continuation = continuation
            waiter.observer = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
            ) { note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                    app.processIdentifier == parent.processIdentifier
                else { return }
                Task { @MainActor in waiter.finish() }
            }
            if parent.isTerminated { waiter.finish() }
        }
    }
    private func finish() {
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observer = nil
        let value = continuation
        continuation = nil
        value?.resume()
    }
}
