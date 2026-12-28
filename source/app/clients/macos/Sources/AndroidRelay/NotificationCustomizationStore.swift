import AndroidRelayCore
import Combine
import CryptoKit
import Darwin
import Foundation
import ImageIO

struct NotificationCustomizationKey: Hashable, Codable, Sendable {
    let deviceID: String
    let profileID: String?
    let packageName: String
    init(deviceID: String, profileID: String?, packageName: String) {
        self.deviceID = deviceID
        self.profileID = profileID
        self.packageName = packageName
    }
    var isValid: Bool {
        !deviceID.isEmpty && deviceID.utf8.count <= 256
            && !deviceID.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            && AndroidPackageName.isNotificationSource(packageName)
            && (profileID == nil
                || (!profileID!.isEmpty && profileID!.utf8.count <= 128
                    && !profileID!.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)))
    }
    var storageID: String {
        let data = (try? Self.encoder.encode(self)) ?? Data()
        return V2Bytes.hex(Data(SHA256.hash(data: data)))
    }
    private static var encoder: JSONEncoder {
        let value = JSONEncoder()
        value.outputFormatting = .sortedKeys
        return value
    }
}
typealias NotificationSourceIdentity = NotificationCustomizationKey

struct NotificationCustomization: Codable, Equatable, Sendable {
    var displayName: String?
    private(set) var iconDigest: String?
    var hideContent: Bool
    var deliveryMode: MacNotificationMode?
    init(displayName: String? = nil, hideContent: Bool = false, deliveryMode: MacNotificationMode? = nil) {
        self.displayName = displayName
        self.hideContent = hideContent
        self.deliveryMode = deliveryMode
        iconDigest = nil
    }
    fileprivate mutating func setIconDigest(_ value: String?) { iconDigest = value }
    fileprivate func withIconDigest(_ value: String?) -> Self {
        var copy = self
        copy.iconDigest = value
        return copy
    }
}
enum NotificationIconChange: Sendable { case keep, remove, replace(Data) }
enum NotificationCustomizationError: Error {
    case authority, invalidSource, invalidName, invalidIcon, capacity, storage
}

@MainActor final class NotificationCustomizationStore: ObservableObject {
    @Published private(set) var revision: UInt64 = 0
    @Published private(set) var entries: [NotificationCustomizationKey: NotificationCustomization] = [:]
    private(set) var sourceNames: [NotificationCustomizationKey: String] = [:]
    private struct Saved: Codable {
        let key: NotificationCustomizationKey
        let value: NotificationCustomization
        let appName: String
        let currentProfile: Bool?
    }
    private var loadError: Error?
    private var currentProfiles: [String: String] = [:]
    private let directory: URL
    private let authority: Bool
    private let write: (Data, URL) throws -> Void
    private static let maximumEntries = 1_024, maximumIcons = 128, maximumIconBytes = 16 * 1_024 * 1_024
    init(
        directory: URL? = nil, identity: RelayIdentity = .current,
        applicationSupport: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0],
        authority: Bool = true, write: ((Data, URL) throws -> Void)? = nil
    ) {
        let directory =
            directory
            ?? applicationSupport.appending(path: identity.storageName, directoryHint: .isDirectory)
            .appending(path: "notification-customizations-v1", directoryHint: .isDirectory)
        self.directory = directory
        self.authority = authority
        self.write = write ?? Self.atomicWrite
        let file = directory.appending(path: "settings.json")
        let rows: [Saved]
        do {
            let size = try file.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey])
            guard size.isSymbolicLink != true, (size.fileSize ?? Int.max) <= 1_048_576 else {
                throw NotificationCustomizationError.storage
            }
            rows = try JSONDecoder().decode([Saved].self, from: Data(contentsOf: file))
            guard rows.count <= Self.maximumEntries else { throw NotificationCustomizationError.storage }
        } catch CocoaError.fileReadNoSuchFile { return } catch {
            loadError = error
            return
        }
        for row in rows where row.key.isValid {
            guard row.value.displayName.map({ $0.count <= 128 }) ?? true,
                row.value.iconDigest.map(Self.validDigest) ?? true
            else { continue }
            entries[row.key] = row.value
            sourceNames[row.key] = row.appName
            if row.currentProfile == true, let profile = row.key.profileID {
                observeCurrentProfile(deviceID: row.key.deviceID, profileID: profile)
            }
        }
    }
    func observeCurrentProfile(deviceID: String, profileID: String) {
        guard
            NotificationCustomizationKey(deviceID: deviceID, profileID: profileID, packageName: "profile.identity")
                .isValid
        else { return }
        if currentProfiles.count >= 128, currentProfiles[deviceID] == nil, let oldest = currentProfiles.keys.first {
            currentProfiles[oldest] = nil
        }
        currentProfiles[deviceID] = profileID
    }
    func currentProfile(for deviceID: String) -> String? { currentProfiles[deviceID] }
    func isCurrentProfile(_ key: NotificationCustomizationKey) -> Bool? {
        key.profileID.flatMap { profile in currentProfiles[key.deviceID].map { $0 == profile } }
    }
    private func resolvedKey(_ key: NotificationCustomizationKey, isCurrentProfile: Bool?)
        -> NotificationCustomizationKey
    {
        if entries[key] != nil { return key }
        let isCurrent = isCurrentProfile ?? (key.profileID != nil && currentProfiles[key.deviceID] == key.profileID)
        if isCurrent, key.profileID != nil {
            let fallback = NotificationCustomizationKey(
                deviceID: key.deviceID, profileID: nil, packageName: key.packageName)
            if entries[fallback] != nil { return fallback }
        }
        return key
    }
    func customization(for key: NotificationCustomizationKey, isCurrentProfile: Bool? = nil)
        -> NotificationCustomization
    {
        entries[resolvedKey(key, isCurrentProfile: isCurrentProfile)] ?? .init()
    }
    func iconData(for key: NotificationCustomizationKey, isCurrentProfile: Bool? = nil) async -> Data? {
        guard key.isValid, let digest = entries[resolvedKey(key, isCurrentProfile: isCurrentProfile)]?.iconDigest,
            Self.validDigest(digest)
        else { return nil }
        let file = directory.appending(path: digest + ".png")
        return await Task.detached(priority: .utility) {
            guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey]),
                values.isSymbolicLink != true,
                (values.fileSize ?? Int.max) <= 262_144, let data = try? Data(contentsOf: file),
                Self.digest(data) == digest, Self.validPNG(data)
            else { return nil }
            return data
        }.value
    }
    func save(
        _ customization: NotificationCustomization, for key: NotificationCustomizationKey, appName: String,
        iconChange: NotificationIconChange = .keep
    ) throws {
        guard authority else { throw NotificationCustomizationError.authority }
        guard key.isValid else { throw NotificationCustomizationError.invalidSource }
        var value = customization
        let name = value.displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.map(Self.validDisplayName) ?? true else {
            throw NotificationCustomizationError.invalidName
        }
        value.displayName = name?.isEmpty == false ? name : nil
        value.setIconDigest(self.customization(for: key).iconDigest)
        var newIcon: (String, Data)?
        switch iconChange {
        case .keep: break
        case .remove: value.setIconDigest(nil)
        case .replace(let bytes):
            guard Self.validPNG(bytes) else { throw NotificationCustomizationError.invalidIcon }
            let digest = Self.digest(bytes)
            value.setIconDigest(digest)
            newIcon = (digest, bytes)
        }
        var next = entries
        next[key] = value
        var names = sourceNames
        names[key] = String(appName.prefix(200))
        try commit(next, names: names, newIcon: newIcon)
    }
    func reset(for key: NotificationCustomizationKey) throws {
        guard authority else { throw NotificationCustomizationError.authority }
        let resolved = resolvedKey(key, isCurrentProfile: nil)
        var next = entries
        next[resolved] = nil
        var names = sourceNames
        names[resolved] = nil
        if key.profileID != nil, currentProfiles[key.deviceID] == key.profileID {
            let fallback = NotificationCustomizationKey(
                deviceID: key.deviceID, profileID: nil, packageName: key.packageName)
            next[fallback] = nil
            names[fallback] = nil
        }
        try commit(next, names: names, newIcon: nil)
    }
    func takeDeliveryModes() throws -> [(packageName: String, appName: String, mode: MacNotificationMode)] {
        guard authority else { throw NotificationCustomizationError.authority }
        if let loadError { throw loadError }
        let moved = entries.compactMap { key, value in
            value.deliveryMode.map {
                (packageName: key.packageName, appName: sourceNames[key] ?? key.packageName, mode: $0)
            }
        }
        guard !moved.isEmpty else { return [] }
        try commit(
            entries.mapValues { value in
                NotificationCustomization(displayName: value.displayName, hideContent: value.hideContent)
                    .withIconDigest(value.iconDigest)
            }, names: sourceNames, newIcon: nil)
        return Dictionary(grouping: moved, by: \.packageName).values.compactMap { rows in
            guard let first = rows.first, rows.allSatisfy({ $0.mode == first.mode }) else { return nil }
            return rows.min { $0.appName < $1.appName }
        }
    }
    func resetAll(deviceID: String? = nil) throws {
        guard authority else { throw NotificationCustomizationError.authority }
        let next = deviceID.map { device in entries.filter { $0.key.deviceID != device } } ?? [:]
        let names = deviceID.map { device in sourceNames.filter { $0.key.deviceID != device } } ?? [:]
        try commit(next, names: names, newIcon: nil)
    }
    private func commit(
        _ next: [NotificationCustomizationKey: NotificationCustomization],
        names: [NotificationCustomizationKey: String],
        newIcon: (String, Data)?
    ) throws {
        guard next.count <= Self.maximumEntries else { throw NotificationCustomizationError.capacity }
        let digests = Set(next.values.compactMap(\.iconDigest))
        guard digests.count <= Self.maximumIcons else { throw NotificationCustomizationError.capacity }
        var total = 0
        for digest in digests {
            total +=
                newIcon?.0 == digest
                ? newIcon!.1.count
                : ((try? directory.appending(path: digest + ".png").resourceValues(forKeys: [.fileSizeKey]).fileSize)
                    ?? 0)
            guard total <= Self.maximumIconBytes else { throw NotificationCustomizationError.capacity }
        }
        let rows = next.map { key, value in
            (
                id: key.storageID,
                row: Saved(
                    key: key, value: value, appName: names[key] ?? key.packageName,
                    currentProfile: isCurrentProfile(key) == true ? true : nil)
            )
        }.sorted { $0.id < $1.id }.map(\.row)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(rows)
        guard data.count <= 1_048_576 else { throw NotificationCustomizationError.capacity }
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard (try directory.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true else {
            throw NotificationCustomizationError.storage
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        do {
            if let (digest, bytes) = newIcon { try write(bytes, directory.appending(path: digest + ".png")) }
            try write(data, directory.appending(path: "settings.json"))
        } catch {
            if let (digest, _) = newIcon, !entries.values.contains(where: { $0.iconDigest == digest }) {
                try? FileManager.default.removeItem(at: directory.appending(path: digest + ".png"))
            }
            throw error
        }
        entries = next
        sourceNames = names
        revision &+= 1
        for file in (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        where file.pathExtension == "png" && !digests.contains(file.deletingPathExtension().lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }
    nonisolated private static func validDisplayName(_ name: String) -> Bool {
        name.count <= 128
            && name.allSatisfy { character in
                character.unicodeScalars.allSatisfy { scalar in
                    if scalar == "\u{200D}" {
                        return character.unicodeScalars.last != scalar
                            && character.unicodeScalars.first?.properties.isEmoji == true
                    }
                    return !CharacterSet.controlCharacters.contains(scalar)
                }
            }
    }
    nonisolated private static func validDigest(_ value: String) -> Bool {
        value.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    nonisolated private static func digest(_ data: Data) -> String { V2Bytes.hex(Data(SHA256.hash(data: data))) }
    nonisolated static func validPNG(_ data: Data) -> Bool {
        guard data.count <= 262_144, data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
            let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) == 1,
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int,
            (1...256).contains(width), (1...256).contains(height),
            CGImageSourceCreateImageAtIndex(source, 0, nil) != nil
        else { return false }
        return true
    }
    nonisolated private static func atomicWrite(_ data: Data, _ file: URL) throws {
        let temporary = file.deletingLastPathComponent().appending(path: ".write-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard
            FileManager.default.createFile(
                atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600])
        else {
            throw NotificationCustomizationError.storage
        }
        guard rename(temporary.path, file.path) == 0 else { throw NotificationCustomizationError.storage }
    }
}

extension AndroidNotificationSnapshot {
    func customizationKey(device: String) -> NotificationCustomizationKey {
        .init(deviceID: device, profileID: sourceProfileID, packageName: packageName)
    }
    func preview(_ policy: NotificationPreviewPolicy, customization: NotificationCustomization) -> Self {
        applying(customization).preview(customization.hideContent ? .hideContent : policy)
    }
    func applying(_ customization: NotificationCustomization) -> Self {
        let name = customization.displayName ?? NotificationSource.displayName(appName, package: packageName)
        return .init(
            id: id, packageName: packageName, appName: name,
            title: customization.hideContent || title == appName
                || (NotificationSource.isWebApp(packageName) && NotificationSource.isWebApp(title)) ? name : title,
            body: customization.hideContent ? "" : body,
            postedAtEpochMilliseconds: postedAtEpochMilliseconds, isClearable: isClearable, actions: actions,
            isOngoing: isOngoing, usesChronometer: usesChronometer, canDismiss: canDismiss,
            canDismissAll: canDismissAll,
            hasExpandedContent: hasExpandedContent, fieldsV2: fieldsV2, groupAlertBehavior: groupAlertBehavior,
            sourceProfileID: sourceProfileID, sourceIsCurrentProfile: sourceIsCurrentProfile,
            sourceProfileKind: sourceProfileKind,
            category: category, hasMessages: hasMessages, appPart: appPart, hasMediaSession: hasMediaSession,
            hiddenByAndroid: hiddenByAndroid,
            contentHidden: contentHidden, ownReply: customization.hideContent ? nil : ownReply,
            incomingRevision: incomingRevision)
    }
}

@MainActor final class NotificationIconBudgetWaiter {
    private var continuation: CheckedContinuation<Data?, Never>?
    private var result: Task<Void, Never>?, timeout: Task<Void, Never>?
    func wait(_ task: Task<Data?, Never>, budget: Duration) async -> Data? {
        guard !Task.isCancelled, budget > .zero else { return nil }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                self.continuation = continuation
                result = Task { [self] in finish(await task.value) }
                timeout = Task { [self] in
                    do {
                        try await Task.sleep(for: budget)
                        finish(nil)
                    } catch {}
                }
            }
        } onCancel: {
            Task { @MainActor [self] in finish(nil) }
        }
    }
    private func finish(_ value: Data?) {
        guard let continuation else { return }
        self.continuation = nil
        result?.cancel()
        timeout?.cancel()
        result = nil
        timeout = nil
        continuation.resume(returning: value)
    }
    static func value(_ task: Task<Data?, Never>, budget: Duration) async -> Data? {
        await Self().wait(task, budget: budget)
    }
}
