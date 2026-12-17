import AndroidRelayCore
import AppKit
import SwiftUI

struct MouseMappingSettings: View {
    @ObservedObject private var model: MouseMappingModel
    @ObservedObject private var controls: RelayControlSurfaceModel
    @State private var monitor: Any?

    init(hub: RelayUIControlsHub) {
        model = hub.mouse
        controls = hub.controls
    }

    var body: some View {
        Section(L10n.render("마우스 버튼")) {
            ForEach(MouseSideRole.allCases, id: \.self) { role in row(role) }
            if model.mapping.conflict {
                Label(L10n.render("두 동작이 같은 버튼을 써요. 먼저 정한 동작만 실행돼요."), systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(RelayStatusColor.warning)
            }
            if case .rejected(_, let error) = model.capture {
                Text(
                    error == .reservedButton
                        ? L10n.render("왼쪽, 오른쪽, 가운데 버튼은 바꿀 수 없어요. 다른 버튼을 눌러 주세요.")
                        : L10n.render("지원하지 않는 버튼 번호예요.")
                ).font(.caption).foregroundStyle(RelayStatusColor.warning)
            }
            Text(L10n.render("화면 창이 선택돼 있을 때만 적용돼요. 다른 앱과 왼쪽, 오른쪽, 가운데 클릭은 그대로예요."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button(L10n.render("기본값 복원")) { model.reset() }.settingsTrailing()
        }
        .settingsSearchTarget("mouse-buttons")
        .onChange(of: model.capture) { _, state in state == .idle ? stopCapture() : startCapture() }
        .onDisappear {
            model.cancelCapture()
            stopCapture()
        }
    }

    private func row(_ role: MouseSideRole) -> some View {
        let binding = model.mapping.binding(for: role)
        let title = RelayControlPresentation.title(role)
        let listening = model.listeningRole == role
        return LabeledContent {
            HStack(spacing: RelayMetrics.Spacing.m) {
                Picker(title, selection: Binding(get: { binding.action }, set: { model.choose($0, for: role) })) {
                    ForEach(MouseButtonAction.allCases, id: \.self) { action in
                        Text(RelayControlPresentation.title(action)).tag(action)
                    }
                }.labelsHidden().fixedSize()
                Button(listening ? L10n.render("버튼을 눌러 주세요") : L10n.render("버튼 다시 지정: \(binding.buttonNumber)번")) {
                    listening ? model.cancelCapture() : model.beginCapture(role)
                }.accessibilityLabel(L10n.render("\(title) 버튼 다시 지정"))
                Button(L10n.render("지우기")) { model.clear(role) }.disabled(binding.action == .none)
                    .accessibilityLabel(L10n.render("\(title) 지우기"))
            }
            if let note = capabilityNote(binding.action) { Text(note).font(.caption).foregroundStyle(.secondary) }
        } label: {
            Text(title)
        }
    }

    private func capabilityNote(_ action: MouseButtonAction) -> String? {
        guard action.needsCapability, let command = action.command else { return nil }
        return RelayControlPresentation.message(controls.state(of: command).availability)
    }

    private func startCapture() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.otherMouseDown]) { event in
            MainActor.assumeIsolated { model.captured(buttonNumber: event.buttonNumber) }
            return event.buttonNumber >= MouseButtonMapping.firstMappableButton ? nil : event
        }
    }
    private func stopCapture() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
