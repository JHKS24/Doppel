import Foundation

extension ProductRoot {
    func refreshPhoneControlSurface() {
        phoneControl.statusChanged()
        uiControls.controls.device = service.isConnected ? .ready : .offline
        Task { [weak self] in await self?.uiControls.controls.refresh() }
    }
}
