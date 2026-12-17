import AndroidRelayCore
import SwiftUI

struct EngineSelectionSettings: View {
    @ObservedObject private var mirror: MirroringController

    init(mirror: MirroringController) { self.mirror = mirror }

    var body: some View {
        if mirror.state.isActive,
            let receipt = MirrorActiveReceipt.line(route: mirror.activeRoute, decoder: mirror.decoderSelection)
        {
            Section(L10n.render("화면 엔진")) {
                Text(receipt).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
