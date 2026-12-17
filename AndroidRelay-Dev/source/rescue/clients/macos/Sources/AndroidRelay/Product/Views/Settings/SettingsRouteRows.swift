import AndroidRelayCore
import SwiftUI

struct ConnectionRouteRows: View {
    let root: ProductRoot
    let isVisible: Bool
    @ObservedObject private var service: ProductService
    @ObservedObject private var connection: ConnectionController
    @ObservedObject private var mirror: MirroringController
    @State private var loaded: Loaded?

    private struct Loaded: Equatable {
        let key: RefreshKey
        let presentation: ConnectionRouteRowsPresentation
    }
    private struct RefreshKey: Equatable {
        let connected: Bool
        let transport: ProductConnectionMode
        let screenRoute: ProductScreenRoute?
        let mirrorActive: Bool
        let identity: Int
    }

    private struct PollKey: Equatable {
        let route: RefreshKey
        let visible: Bool
    }

    init(root: ProductRoot, isVisible: Bool = true) {
        self.isVisible = isVisible
        self.root = root
        service = root.service
        connection = root.connection
        mirror = root.mirror
    }

    private var key: RefreshKey {
        RefreshKey(
            connected: service.isConnected, transport: service.activeTransport, screenRoute: service.screenRoute,
            mirrorActive: mirror.state.isActive, identity: service.identityEpoch)
    }

    var body: some View {
        Group {
            if !service.isConnected {
                LabeledContent(L10n.render("현재 경로"), value: ConnectionRouteLabel.disconnected.title)
            } else if let loaded, loaded.key == key {
                ForEach(loaded.presentation.rows) { row in LabeledContent(row.title, value: row.route.title) }
                if let note = loaded.presentation.note {
                    Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let warning = loaded.presentation.warning {
                    Label(warning, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(
                        RelayStatusColor.warning)
                }
            } else {
                let fallback = ConnectionRouteLabel.current(
                    connected: true, local: service.activeTransport == .local,
                    device: connection.localRecoverySnapshot?.device)
                LabeledContent(L10n.render("현재 경로"), value: fallback.title)
                if let warning = fallback.warning {
                    Label(warning, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(
                        RelayStatusColor.warning)
                }
            }
        }
        .task(id: PollKey(route: key, visible: isVisible)) {
            let request = key
            guard request.connected else {
                loaded = nil
                return
            }
            guard isVisible else { return }
            while !Task.isCancelled {
                let snapshot = await root.routeSnapshot()
                guard !Task.isCancelled, request == key else { return }
                guard snapshot != .disconnected else {
                    loaded = nil
                    return
                }
                let next = Loaded(
                    key: request,
                    presentation: ConnectionRouteRowsPresentation(
                        snapshot: snapshot,
                        internet: request.transport == .mobileData))
                if loaded != next { loaded = next }
                do { try await Task.sleep(for: .seconds(SettingsTiming.diagnosticsRefreshSeconds)) } catch { return }
            }
        }
    }
}
