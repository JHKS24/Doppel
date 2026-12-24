import AndroidRelayCore
import Foundation

struct MacNotificationRevisionStore {
    private struct Version {
        let value: MacLocalNotification
        let revision: String
    }
    private var versions: [String: Version] = [:]
    private var admission: (lease: UUID, at: Date, versions: [String: Version])?
    mutating func snapshot(
        _ rawValues: [MacLocalNotification], lease: MacNotificationGrantStore.Lease,
        locked: Bool, dismissedID: String? = nil, now: Date = Date()
    ) -> MacNotificationSnapshot {
        var ids = Set<String>()
        let values = rawValues.filter { ids.insert($0.id).inserted }.prefix(128).map { $0 }
        versions = versions.filter { id, _ in values.contains(where: { $0.id == id }) }
        for value in values.prefix(128) where versions[value.id]?.value != value {
            versions[value.id] = .init(value: value, revision: UUID().uuidString)
        }
        let selected = values.compactMap { versions[$0.id] }
        admission = (lease.id, now, Dictionary(uniqueKeysWithValues: selected.map { ($0.value.id, $0) }))
        let rows = selected.map { version in
            let hidden = locked || !lease.preview
            return MacNotificationRow(
                id: version.value.id, revision: version.revision,
                title: locked ? L10n.render("Mac 상태 알림") : Self.text(version.value.title, limit: 64),
                body: hidden ? nil : Self.text(version.value.body, limit: 128),
                createdAtEpochMilliseconds: version.value.createdAt, previewHidden: hidden)
        }
        return .init(rows: rows, hasMore: rawValues.count > values.count, locked: locked, dismissedID: dismissedID)
    }
    func resolve(_ input: MacNotificationInput, lease: MacNotificationGrantStore.Lease, now: Date = Date()) throws
        -> MacLocalNotification
    {
        guard input.source == MacNotificationContract.namespace, let id = input.id, let admission,
            admission.lease == lease.id, now.timeIntervalSince(admission.at) >= 0,
            now.timeIntervalSince(admission.at) < 10,
            let version = admission.versions[id], version.revision == input.revision
        else { throw MacControlErrorCode.stale }
        return version.value
    }
    mutating func clear() {
        versions = [:]
        admission = nil
    }
    private static func text(_ value: String, limit: Int) -> String {
        var result = ""
        for character in value
        where !character.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            if result.utf8.count + character.utf8.count > limit { break }
            result.append(character)
        }
        return result.isEmpty ? L10n.render("Mac 상태 알림") : result
    }
}
