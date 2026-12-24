import AndroidRelayCore
import Foundation
@preconcurrency import ScreenCaptureKit

@MainActor enum MirrorWindowDiscovery {
    static func waitForWindows(processIDs: [Int32]) async throws -> [SCWindow] {
        for _ in 0..<60 {
            try Task.checkCancellation()
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            let targets = content.windows.filter {
                processIDs.contains($0.owningApplication?.processID ?? -1) && $0.frame.width >= 100
                    && $0.frame.height >= 100
            }
            if Set(targets.compactMap { $0.owningApplication?.processID }).isSuperset(of: processIDs) {
                return targets
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw ScreenGuardError.rejected("mirror_window_missing")
    }

}
