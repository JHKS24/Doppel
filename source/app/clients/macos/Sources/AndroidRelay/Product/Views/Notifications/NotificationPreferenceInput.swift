import AndroidRelayCore
import Foundation

struct NotificationPreferenceInput: Equatable, Sendable {
    let names: [String: String]
    let applications: [AndroidApplication]
    let sources: [NotificationSource]
    let packages: Set<String>
    var deviceID: String? = nil
    var displayNames: [String: String] = [:]

    func sortedApps() -> [NotificationSource] {
        var names = names
        for app in applications { names[app.packageName] = app.name }
        for source in sources
        where source.sourceIsCurrentProfile == true
            || (source.sourceIsCurrentProfile == nil && source.sourceProfileID == nil)
        { names[source.packageName] = source.appName }
        for package in packages where names[package] == nil { names[package] = package }
        var unprofiled: [String: NotificationSource] = [:]
        var currentProfile: [String: NotificationSource] = [:]
        for source in sources {
            if source.sourceIsCurrentProfile != false && source.sourceProfileID == nil,
                unprofiled[source.packageName] == nil
            {
                unprofiled[source.packageName] = source
            }
            if source.sourceIsCurrentProfile == true, currentProfile[source.packageName] == nil {
                currentProfile[source.packageName] = source
            }
        }
        var rows = names.map { package, name in
            let current = unprofiled[package] ?? currentProfile[package]
            return NotificationSource(
                packageName: package, appName: name, activeCount: current?.activeCount ?? 0,
                deviceID: current?.deviceID ?? deviceID, sourceProfileID: current?.sourceProfileID,
                sourceIsCurrentProfile: current?.sourceIsCurrentProfile)
        }
        var seen = Set(rows.map(\.id))
        for source in sources where seen.insert(source.id).inserted { rows.append(source) }
        return rows.sorted {
            if ($0.activeCount > 0) != ($1.activeCount > 0) { return $0.activeCount > 0 }
            let order = $0.appName.localizedStandardCompare($1.appName)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }
}

struct NotificationPreferenceRequest: Sendable {
    let input: NotificationPreferenceInput
    let search: String
}

actor NotificationPreferenceBuilder {
    struct Result: Sendable {
        let matches: [NotificationSource]
        let destinationIDs: Set<String>
    }

    private var destinationIDs = Set<String>()
    private var lastInput: NotificationPreferenceInput?
    private var sorted: [NotificationSource] = []
    func build(_ request: NotificationPreferenceRequest) throws -> Result {
        let start = ProcessInfo.processInfo.systemUptime
        defer {
            RelayRuntimeMetrics.shared.record(
                "settings.notificationProjectionMs", maximum: (ProcessInfo.processInfo.systemUptime - start) * 1_000)
        }
        try Task.checkCancellation()
        if lastInput != request.input {
            let next = request.input.sortedApps()
            try Task.checkCancellation()
            destinationIDs = Set(NotificationPackageRows.packageWide(next).map(\.id))
            sorted = next
            lastInput = request.input
        }
        let result =
            request.search.isEmpty
            ? sorted
            : sorted.filter {
                $0.appName.localizedStandardContains(request.search)
                    || $0.packageName.localizedStandardContains(request.search)
                    || request.input.displayNames[$0.id]?.localizedStandardContains(request.search) == true
            }
        try Task.checkCancellation()
        return Result(matches: result, destinationIDs: destinationIDs)
    }
}
