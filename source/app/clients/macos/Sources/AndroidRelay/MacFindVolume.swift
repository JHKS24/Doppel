import AndroidRelayCore
import AudioToolbox
import CoreAudio
import Foundation

struct MacFindLevels: Codable, Equatable, Sendable {
    var volume: Float?
    var muted: Bool?
}

protocol MacFindVolumeDevice {
    func devices() throws -> MacMediaOutputSnapshot
    func isSpeaker(_ device: MacMediaOutputDevice) -> Bool
    func levels(_ device: MacMediaOutputDevice) throws -> MacFindLevels
    func set(_ value: MacFindLevels, on device: MacMediaOutputDevice) throws
    @MainActor func observe(_ device: MacMediaOutputDevice, changed: @escaping @MainActor @Sendable () -> Void) -> () ->
        Void
}

struct MacFindSystemVolume: MacFindVolumeDevice {
    func devices() throws -> MacMediaOutputSnapshot { try CoreAudioMediaOutputHardware.read() }

    func isSpeaker(_ device: MacMediaOutputDevice) -> Bool {
        let id = device.objectID
        guard
            (try? CoreAudioMediaOutputHardware.integer(id, kAudioDevicePropertyTransportType))
                == kAudioDeviceTransportTypeBuiltIn
        else { return false }
        var property = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams, mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        if AudioObjectGetPropertyDataSize(id, &property, 0, nil, &size) == noErr, size > 0, size <= 4096,
            size.isMultiple(of: UInt32(MemoryLayout<AudioStreamID>.size))
        {
            var streams = [AudioStreamID](repeating: 0, count: Int(size) / MemoryLayout<AudioStreamID>.size)
            let result = streams.withUnsafeMutableBytes {
                AudioObjectGetPropertyData(id, &property, 0, nil, &size, $0.baseAddress!)
            }
            if result == noErr {
                let terminals = streams.compactMap {
                    try? CoreAudioMediaOutputHardware.integer($0, kAudioStreamPropertyTerminalType)
                }
                if terminals.contains(kAudioStreamTerminalTypeHeadphones) { return false }
                if terminals.contains(kAudioStreamTerminalTypeSpeaker) { return true }
            }
        }
        return device.id.localizedCaseInsensitiveContains("speaker")
    }

    @MainActor func observe(_ device: MacMediaOutputDevice, changed: @escaping @MainActor @Sendable () -> Void) -> () ->
        Void
    {
        let changes = MacFindDeviceChanges(device: device.objectID, changed: changed)
        return { changes.cancel() }
    }

    private func check(_ device: MacMediaOutputDevice) throws {
        guard try CoreAudioMediaOutputHardware.text(device.objectID, kAudioDevicePropertyDeviceUID) == device.id
        else { throw MacMediaOutputFailure.deviceGone }
    }

    func levels(_ device: MacMediaOutputDevice) throws -> MacFindLevels {
        try check(device)
        let id = device.objectID
        var volumeAddress = CoreAudioMacVolume.volumeAddress
        let volume = AudioObjectHasProperty(id, &volumeAddress) ? try CoreAudioMacVolume.readVolume(id) : nil
        return .init(volume: volume, muted: try CoreAudioMacVolume.readMuteIfAvailable(id))
    }

    func set(_ value: MacFindLevels, on device: MacMediaOutputDevice) throws {
        try check(device)
        if var volume = value.volume {
            var property = CoreAudioMacVolume.volumeAddress
            guard (0...1).contains(volume),
                AudioObjectSetPropertyData(
                    device.objectID, &property, 0, nil, UInt32(MemoryLayout<Float>.size), &volume) == noErr
            else { throw MacControlHardwareError.unsupported }
        }
        if let muted = value.muted {
            var property = CoreAudioMacVolume.muteAddress
            var data: UInt32 = muted ? 1 : 0
            guard
                AudioObjectSetPropertyData(device.objectID, &property, 0, nil, UInt32(MemoryLayout<UInt32>.size), &data)
                    == noErr
            else { throw MacControlHardwareError.unsupported }
        }
    }
}

@MainActor final class MacFindVolume {
    private struct Backup: Codable {
        let uid: String
        var original: MacFindLevels
        var muteChanged: Bool?
    }

    let hardware: any MacFindVolumeDevice
    let journal: URL
    private var backup: Backup?
    private var pending = MacFindLevels()
    private var settling: (levels: MacFindLevels, until: Date)?
    private var restoringWithMuteKey: Bool?
    private var cancelObservation: (() -> Void)?
    private var ready: (() -> Void)?
    private var onMute: (() -> Void)?

    init(hardware: any MacFindVolumeDevice, journal: URL) {
        self.hardware = hardware
        self.journal = journal
    }

    static let system = MacFindVolume(
        hardware: MacFindSystemVolume(),
        journal: MacFindSoundStore.application.root.appending(path: "volume.json"))

    func target() throws -> MacMediaOutputDevice {
        let inventory = try hardware.devices()
        if let speaker = inventory.devices.first(where: hardware.isSpeaker) { return speaker }
        guard let current = inventory.devices.first(where: { $0.id == inventory.selectedID }) else {
            throw MacControlHardwareError.noAudioDevice
        }
        return current
    }

    private func save(_ value: Backup) throws {
        try FileManager.default.createDirectory(
            at: journal.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: journal, options: .atomic)
    }

    private func observe(_ device: MacMediaOutputDevice) {
        cancelObservation = hardware.observe(device) { [weak self] in
            guard let self, self.backup?.uid == device.id else { return }
            if self.restoringWithMuteKey != nil {
                try? self.restore()
            } else if self.ready != nil {
                try? self.confirmRaise(device)
            } else {
                self.volumeChanged(on: device)
            }
        }
    }

    private func set(_ levels: MacFindLevels, on device: MacMediaOutputDevice) throws {
        if let volume = levels.volume {
            try hardware.set(.init(volume: volume), on: device)
            pending.volume = volume
        }
        if let muted = levels.muted {
            try hardware.set(.init(muted: muted), on: device)
            pending.muted = muted
        }
    }

    private func read(_ device: MacMediaOutputDevice) throws -> MacFindLevels {
        let current = try hardware.levels(device)
        if current.volume == pending.volume {
            pending.volume = nil
        } else if let level = current.volume, level != 1, level != backup?.original.volume {
            pending.volume = nil
            rememberChanges(.init(volume: level))
        }
        if current.muted == pending.muted { pending.muted = nil }
        return current
    }

    func raise(_ device: MacMediaOutputDevice, ready: @escaping () -> Void = {}, muted: @escaping () -> Void = {})
        throws
    {
        try? recover()
        settling = pending == MacFindLevels() ? nil : (pending, Date().addingTimeInterval(1))
        let old = try hardware.levels(device)
        guard hardware.isSpeaker(device) else {
            if old.muted == true || old.volume == 0 { throw MacControlHardwareError.noAudioDevice }
            ready()
            return
        }
        guard backup == nil || backup?.uid == device.id else { throw MacControlHardwareError.executionFailed }
        var entry = backup ?? Backup(uid: device.id, original: old)
        if entry.original.volume == nil { entry.original.volume = old.volume }
        if entry.muteChanged == true {
            entry.original.muted = old.muted
            entry.muteChanged = nil
        }
        try save(entry)
        backup = entry
        restoringWithMuteKey = nil
        self.ready = ready
        onMute = muted
        if cancelObservation == nil { observe(device) }
        do {
            try set(
                .init(
                    volume: old.volume.flatMap { $0 < 1 || pending.volume != nil ? 1 : nil },
                    muted: old.muted == true || pending.muted != nil ? false : nil), on: device)
            try confirmRaise(device)
        } catch {
            try? restore()
            throw error
        }
    }

    private func confirmRaise(_ device: MacMediaOutputDevice) throws {
        let current = try read(device)
        guard pending == MacFindLevels(), current.muted != true else { return }
        let play = ready
        ready = nil
        play?()
    }

    func volumeChanged(on device: MacMediaOutputDevice) {
        guard backup?.uid == device.id, let current = try? hardware.levels(device) else { return }
        rememberChanges(current)
    }

    private func rememberChanges(_ current: MacFindLevels) {
        guard var entry = backup else { return }
        let changedVolume =
            entry.original.volume != nil && current.volume != nil && current.volume != 1
            && current.volume != entry.original.volume
        let restoring = settling.map { $0.until > Date() && $0.levels.muted == current.muted } == true
        let changedMute = entry.muteChanged != true && current.muted == true && !restoring
        guard changedVolume || changedMute else { return }
        if changedVolume { entry.original.volume = nil }
        if changedMute { entry.muteChanged = true }
        backup = entry
        try? save(entry)
        if changedMute { onMute?() }
    }

    func recover() throws {
        if backup == nil {
            guard FileManager.default.fileExists(atPath: journal.path) else { return }
            backup = try JSONDecoder().decode(Backup.self, from: Data(contentsOf: journal))
        }
        try restore()
    }

    func restore(muteKey: Bool = false) throws {
        guard let entry = backup else { return }
        ready = nil
        onMute = nil
        restoringWithMuteKey = restoringWithMuteKey ?? muteKey
        guard let device = try hardware.devices().devices.first(where: { $0.id == entry.uid }),
            hardware.isSpeaker(device)
        else { throw MacMediaOutputFailure.deviceGone }
        if cancelObservation == nil { observe(device) }
        let current = try read(device)
        let original = entry.original
        let volume =
            pending.volume == nil && current.volume == 1 && original.volume != current.volume ? original.volume : nil
        let restoreMute = restoringWithMuteKey == true || (entry.muteChanged != true && current.muted == false)
        let muted = pending.muted == nil && restoreMute && current.muted != original.muted ? original.muted : nil
        if volume != nil || muted != nil {
            try set(.init(volume: volume, muted: muted), on: device)
            let restored = try hardware.levels(device)
            if let volume, restored.volume == volume { pending.volume = nil }
            if let muted, restored.muted == muted { pending.muted = nil }
        }
        guard pending == MacFindLevels() else { return }
        try FileManager.default.removeItem(at: journal)
        cancelObservation?()
        cancelObservation = nil
        restoringWithMuteKey = nil
        backup = nil
    }
}
