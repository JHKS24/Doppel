import AndroidRelayCore
import SwiftUI

struct MediaOutputPopover: View {
    @ObservedObject var service: ProductService
    @ObservedObject var audio: AudioSharingController
    @ObservedObject var output: MacMediaOutputController
    @ObservedObject private var phoneControl: PhoneControlCoordinator
    @ObservedObject private var controls: RelayControlSurfaceModel
    let audioMode: AudioCaptureMode
    let canChangeAudio: Bool
    let selectAudio: (AudioCaptureMode) -> Void
    let toggleAudio: () -> Void
    @State private var volumeEdit = MediaOutputVolumeEdit()

    init(
        service: ProductService, audio: AudioSharingController, output: MacMediaOutputController,
        audioMode: AudioCaptureMode, canChangeAudio: Bool,
        selectAudio: @escaping (AudioCaptureMode) -> Void, toggleAudio: @escaping () -> Void,
        phoneControl: PhoneControlCoordinator, controls: RelayControlSurfaceModel
    ) {
        self.service = service
        self.audio = audio
        self.output = output
        self.audioMode = audioMode
        self.canChangeAudio = canChangeAudio
        self.selectAudio = selectAudio
        self.toggleAudio = toggleAudio
        self.phoneControl = phoneControl
        self.controls = controls
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.l) {
                Text(L10n.render("소리")).font(.headline)
                macSection
                Divider()
                phoneSection
                Divider()
                DisclosureGroup(L10n.render("고급 설정")) {
                    Picker(
                        L10n.render("소리 가져오기 방식"),
                        selection: Binding(get: { audio.effectiveCaptureMode(audioMode) }, set: { selectAudio($0) })
                    ) {
                        Text(L10n.render("앱 재생 소리")).tag(AudioCaptureMode.compatible)
                        Text(L10n.render("폰 전체 소리")).tag(AudioCaptureMode.systemOutput)
                    }.disabled(!canChangeAudio).padding(.top, RelayMetrics.Spacing.m)
                }.font(.callout)
            }.padding(RelayMetrics.Spacing.xl)
        }.frame(width: 340).frame(maxHeight: 560)
            .foregroundStyle(.primary)
            .onChange(of: output.selectedID) {
                volumeEdit.cancel()
            }
            .task {
                repeat {
                    await output.refresh()
                    await controls.refresh()
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                } while !Task.isCancelled
            }
    }

    private func finishVolumeEdit() {
        let current = output.devices.first { $0.id == output.selectedID }
        guard let edit = volumeEdit.finish(for: current, canChangeVolume: output.canChangeVolume) else { return }
        Task {
            await output.setVolume(edit.value, for: edit.device)
            if !volumeEdit.isEditing && volumeEdit.value == edit.value { volumeEdit = MediaOutputVolumeEdit() }
        }
    }

    private var macSection: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
            HStack {
                Text("Mac").font(.headline)
                Spacer()
                Text(macPlayback).font(.caption).foregroundStyle(.secondary)
            }
            Button(L10n.render(audio.isRequested ? "Mac에서 듣기 중지" : "이 Mac에서 듣기")) {
                if audio.isRequested { audio.stop() } else { toggleAudio() }
            }.disabled(!audio.isRequested && (!service.allows(.screen) || service.playbackRoute == nil))
            ForEach(output.devices) { device in
                Button {
                    Task { await output.select(device) }
                } label: {
                    HStack {
                        Text(device.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if output.pendingSelection?.id == device.id { ProgressView().controlSize(.small) }
                        if output.selectedID == device.id { Image(systemName: "checkmark") }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(output.isSelecting || output.isChangingVolume)
            }
            if output.devices.isEmpty { detail(L10n.render("Mac 출력 장치가 없어요.")) }
            if let state = output.volumeState,
                let device = output.devices.first(where: { $0.id == output.selectedID })
            {
                HStack {
                    Slider(
                        value: Binding(
                            get: { volumeEdit.value ?? output.shownVolume ?? state.volume },
                            set: { value in
                                volumeEdit.update(value, for: device)
                                if !volumeEdit.isEditing { finishVolumeEdit() }
                            }),
                        in: 0...1,
                        onEditingChanged: { editing in
                            if editing { volumeEdit.begin(device) } else { finishVolumeEdit() }
                        }
                    ).accessibilityLabel(L10n.render("Mac 출력 음량"))
                        .disabled(!output.canChangeVolume)
                        .onDisappear { volumeEdit = MediaOutputVolumeEdit() }
                    Text("\(Int(((volumeEdit.value ?? output.shownVolume ?? state.volume) * 100).rounded()))%")
                        .monospacedDigit()
                    Button {
                        if let muted = state.muted { Task { await output.setVolume(muted: !muted, for: device) } }
                    } label: {
                        Image(systemName: state.muted == true ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    }.disabled(!output.canChangeMute)
                        .help(
                            L10n.render(
                                output.volumeCapabilities?.canSetMute != true || state.muted == nil
                                    ? "음소거를 지원하지 않아요." : state.muted == true ? "Mac 음소거 해제" : "Mac 음소거")
                        )
                        .accessibilityLabel(L10n.render(state.muted == true ? "Mac 음소거 해제" : "Mac 음소거"))
                }
            }
            if output.isChangingVolume { ProgressView(L10n.render("Mac 음량 확인 중")).controlSize(.small) }
            if let failure = output.failure { detail(failure.message) }
            if let failure = output.volumeFailure { detail(failure.message) }
            if case .failed = audio.state { detail(audio.failureDetail) }
        }
    }

    private var phoneSection: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
            Text(L10n.render("폰")).font(.headline)
            if let outputs = phoneControl.connectedMediaOutputs {
                ForEach(outputs) { device in
                    Label(
                        device.kind == "speaker" ? L10n.render("폰 스피커") : device.name,
                        systemImage: device.kind == "speaker" ? "iphone" : "hifispeaker"
                    )
                    .font(.callout).lineLimit(1).truncationMode(.middle)
                }
                if outputs.isEmpty { detail(L10n.render("연결된 폰 출력 장치가 없어요.")) }
            } else {
                detail(L10n.render("폰 출력 장치를 확인할 수 없어요."))
            }
            DisclosureGroup(L10n.render("출력 선택 방법")) {
                detail(L10n.render("폰의 미디어 알림에서 출력 장치를 선택해 주세요. 여기는 연결된 장치 목록이며, Mac 재생을 멈춰도 폰 스피커로 자동 전환되지는 않아요."))
                    .padding(.top, RelayMetrics.Spacing.m)
            }.font(.caption)
            HStack(spacing: RelayMetrics.Spacing.m) {
                Text(Self.phoneVolume(phoneControl, controls: controls)).font(.caption).monospacedDigit()
                Spacer(minLength: RelayMetrics.Spacing.m)
                ControlGroup {
                    phoneButton(.volumeDown, icon: "speaker.minus", label: L10n.render("볼륨 작게"))
                    let mute = PhoneMutePresentation.resolve(confirmedMuted: phoneControl.confirmedMediaVolume?.muted)
                    phoneButton(.volumeMute, icon: mute.symbol, label: mute.title)
                    phoneButton(.volumeUp, icon: "speaker.plus", label: L10n.render("볼륨 크게"))
                }.controlSize(.small)
            }
            if phoneControl.isChangingMediaVolume { ProgressView(L10n.render("폰 음량 확인 중")).controlSize(.small) }
            if case .blocked = phoneControl.mediaVolumeOutcome {
                detail(L10n.render("폰 음량 변경을 확인하지 못했어요. 폰의 권한과 출력 장치를 확인해 주세요."))
            }
        }
    }

    static func phoneVolume(_ phone: PhoneControlCoordinator, controls: RelayControlSurfaceModel) -> String {
        if let state = phone.confirmedMediaVolume { return "\(state.volume) / \(state.maximum)" }
        return RelayControlPresentation.message(controls.state(of: .volumeUp).availability) ?? L10n.render("음량 확인 전")
    }

    static func pressPhoneVolume(
        _ command: RelayControlCommand, phone: PhoneControlCoordinator, controls: RelayControlSurfaceModel
    ) {
        onSamePhone({ phone.deviceID }) { await controls.perform(command) }
    }

    private func phoneButton(_ command: RelayControlCommand, icon: String, label: String) -> some View {
        Button {
            Self.pressPhoneVolume(command, phone: phoneControl, controls: controls)
        } label: {
            Image(systemName: icon)
        }
        .accessibilityLabel(label).help(label)
        .disabled(phoneControl.confirmedMediaVolume == nil || !controls.volumeEnabled(command, phone: phoneControl))
    }

    private var macPlayback: String {
        switch audio.state {
        case .off: L10n.render("공유 꺼짐")
        case .connecting: L10n.render("연결 중")
        case .sharing: L10n.render("Mac에서 재생 중")
        case .failed: audio.reconnectingTitle ?? L10n.render("재생 실패")
        }
    }
    private func detail(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

struct MediaOutputVolumeEdit {
    private(set) var value: Double?
    private(set) var isEditing = false
    private var device: MacMediaOutputDevice?
    private var cancelled = false

    mutating func begin(_ device: MacMediaOutputDevice) {
        self = Self()
        self.device = device
        isEditing = true
    }
    mutating func update(_ value: Double, for device: MacMediaOutputDevice) {
        guard !cancelled, value.isFinite, (0...1).contains(value) else { return }
        if self.device == nil { self.device = device }
        guard self.device == device else {
            cancel()
            return
        }
        self.value = value
    }
    mutating func cancel() {
        if device != nil { cancelled = true }
        value = nil
    }
    mutating func finish(for current: MacMediaOutputDevice?, canChangeVolume: Bool = true) -> (
        device: MacMediaOutputDevice, value: Double
    )? {
        guard canChangeVolume, !cancelled, let device, device == current, let value else {
            self = Self()
            return nil
        }
        self.device = nil
        isEditing = false
        return (device, value)
    }
}
