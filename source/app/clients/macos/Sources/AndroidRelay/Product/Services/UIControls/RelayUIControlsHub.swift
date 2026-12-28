import AndroidRelayCore
import Foundation

@MainActor final class RelayUIControlsHub: ObservableObject {
    let controls: RelayControlSurfaceModel
    let toolbar: MirrorToolbarModel
    let chrome: MirrorChromeModel
    let mouse: MouseMappingModel
    let notifications: NotificationPolicyModel
    let bulk: BulkEnableModel

    init(
        defaults: UserDefaults, chromeStore: MirrorChromeStore? = nil, controlPort: (any RelayControlPort)? = nil,
        notificationPort: (any NotificationPolicyPort)? = nil,
        bulkFeatures: @escaping () -> [any BulkEnableFeature] = { [] }
    ) {
        controls = RelayControlSurfaceModel(port: controlPort)
        toolbar = MirrorToolbarModel(store: MirrorToolbarStore(defaults: defaults))
        chrome = MirrorChromeModel(store: chromeStore ?? MirrorChromeStore(defaults: defaults))
        mouse = MouseMappingModel(store: MouseButtonMappingStore(defaults: defaults))
        notifications = NotificationPolicyModel(
            store: NotificationDestinationStore(defaults: defaults), port: notificationPort)
        bulk = BulkEnableModel(features: bulkFeatures)
    }

    var mirrorPresentation: MirrorControlsPresentation {
        MirrorControlsPresentation(layout: toolbar.layout, snapshot: controls.effective, mapping: mouse.mapping)
    }

    func attach(to mirror: MirroringController) {
        mirror.controlsProvider = { [weak self] in self?.mirrorPresentation ?? MirrorControlsPresentation() }
        mirror.onToolbarLayoutChanged = { [weak self] layout in self?.toolbar.receive(layout) }
        mirror.onCommandRequested = { [weak self, weak mirror] command in
            guard let request = mirror?.requestID else { return }
            Task { [weak self, weak mirror] in
                guard let self, let mirror, mirror.requestID == request else { return }
                await self.controls.perform(command) { [weak mirror] feedback in
                    guard let mirror, mirror.requestID == request else { return }
                    mirror.showControlFeedback(RelayControlPresentation.message(feedback))
                }
            }
        }
        let republish: () -> Void = { [weak mirror] in mirror?.republishControls() }
        controls.onChange = republish
        toolbar.onChange = republish
        mouse.onChange = republish
    }
}
