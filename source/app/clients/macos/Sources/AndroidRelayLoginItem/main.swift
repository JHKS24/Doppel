import AndroidRelayCore
import AppKit
import Darwin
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
            var pid: pid_t
            if let index = CommandLine.arguments.firstIndex(of: AppLaunchContract.superviseArgument) {
                guard CommandLine.arguments.indices.contains(index + 1),
                    let requested = Int32(CommandLine.arguments[index + 1]),
                    try journal.read().pid == requested
                else { return }
                if let running = NSRunningApplication(processIdentifier: requested), !running.isTerminated {
                    guard running.bundleIdentifier == AppLaunchContract.applicationBundleIdentifier,
                        running.bundleURL == applicationURL
                    else { return }
                }
                pid = requested
            } else if let existing = NSRunningApplication.runningApplications(
                withBundleIdentifier: AppLaunchContract.applicationBundleIdentifier
            )
            .first(where: { $0.bundleURL == applicationURL && !$0.isTerminated }) {
                pid = existing.processIdentifier
            } else {
                pid = try await NSWorkspace.shared.openApplication(at: applicationURL, configuration: configuration)
                    .processIdentifier
            }
            while true {
                await waitForExit(pid)
                guard try journal.admitRelaunch(terminatedPID: pid) else { break }
                pid = try await NSWorkspace.shared.openApplication(at: applicationURL, configuration: configuration)
                    .processIdentifier
            }
        } catch { try? journal.record(.parentOpen) }
        withExtendedLifetime(lease) {}
    }

    @MainActor private static func waitForExit(_ pid: pid_t) async {
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            source.setCancelHandler { continuation.resume() }
            source.setEventHandler { source.cancel() }
            source.setRegistrationHandler {
                if kill(pid, 0) == -1 && errno == ESRCH { source.cancel() }
            }
            source.activate()
        }
    }

    private static func parentApplicationURL() -> URL? {
        guard Bundle.main.bundleIdentifier == AppLaunchContract.loginItemBundleIdentifier,
            let candidate = AppLaunchContract.parentApplicationURL(for: Bundle.main.bundleURL),
            Bundle(url: candidate)?.bundleIdentifier == AppLaunchContract.applicationBundleIdentifier
        else { return nil }
        return candidate
    }
}
