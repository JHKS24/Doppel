import AVKit
import AndroidRelayCore
import SwiftUI

struct PhoneMediaPreviewPane: View {
    let service: ProductService
    let item: ProductRecentItem
    let kind: ProductRecentKind
    @StateObject private var playback = PhoneMediaPlaybackController()
    var body: some View {
        VStack {
            if let player = playback.player {
                PhoneMediaPlayerView(player: player).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Image(systemName: item.mime.baseMIMEType.hasPrefix("video/") ? "video" : "music.note").font(.largeTitle)
                    .foregroundStyle(.secondary)
            }
            if playback.loading { ProgressView().controlSize(.small) }
            Text(playback.message).font(.caption).foregroundStyle(.secondary)
            if !playback.loading && playback.player == nil {
                Button(L10n.render("직접 재생 다시 시도")) { playback.open(service: service, item: item, kind: kind) }
            }
        }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: item.id) { playback.open(service: service, item: item, kind: kind) }
            .onDisappear { playback.close() }
    }
}
private struct PhoneMediaPlayerView: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .floating
        view.videoGravity = .resizeAspect
        view.player = player
        return view
    }
    func updateNSView(_ view: AVPlayerView, context: Context) { if view.player !== player { view.player = player } }
    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) { view.player = nil }
}
