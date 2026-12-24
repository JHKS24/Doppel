import AndroidRelayCore

struct MenuBarMediaControl {
    let action: String
    let symbol: String
    let title: String
    let mask: Int64
    let focus: MenuBarFocus
}

struct MenuBarPlayerPresentation {
    let item: ProductMedia
    let allowed: Bool
    let stale: Bool
    let pending: Bool

    static func visibleItem(_ item: ProductMedia?, allowed: Bool) -> ProductMedia? {
        allowed ? item : nil
    }

    var controls: [MenuBarMediaControl] {
        [
            MenuBarMediaControl(
                action: "previous", symbol: "backward.end.fill", title: L10n.render("이전 곡"),
                mask: 16, focus: .previous),
            MenuBarMediaControl(
                action: item.playing ? "pause" : "play", symbol: item.playing ? "pause.fill" : "play.fill",
                title: item.playing ? L10n.render("일시 정지") : L10n.render("재생"), mask: item.playing ? 2 : 4,
                focus: .playback),
            MenuBarMediaControl(
                action: "next", symbol: "forward.end.fill", title: L10n.render("다음 곡"),
                mask: 32, focus: .next),
        ]
    }

    func isEnabled(_ control: MenuBarMediaControl) -> Bool {
        allowed && !pending && MediaActionMask.permits(control.action, actions: item.actions)
    }

    var focusOrder: [MenuBarFocus] {
        guard Self.visibleItem(item, allowed: allowed) != nil else { return [] }
        return controls.filter(isEnabled).map(\.focus)
    }
}

enum MediaActionMask {
    static let playPause: Int64 = 512
    static func mask(_ action: String) -> Int64? {
        switch action {
        case "previous": 16
        case "next": 32
        case "pause": 2
        case "play": 4
        case "seek": 256
        default: nil
        }
    }
    static func permits(_ action: String, actions: Int64) -> Bool {
        guard let mask = mask(action) else { return false }
        if actions & mask != 0 { return true }
        return (action == "play" || action == "pause") && actions & playPause != 0
    }
}

enum MediaStalePresentation {
    static func line(_ failure: ProductCollections.MediaReadFailure?) -> String {
        switch failure {
        case .unavailable?: L10n.render("폰에 연결할 수 없어 재생 상태를 확인하지 못했어요. 마지막 상태를 표시해요.")
        case .timeout?: L10n.render("폰이 제때 응답하지 않아 재생 상태를 확인하지 못했어요. 마지막 상태를 표시해요.")
        case .invalidResponse?: L10n.render("폰의 재생 정보를 읽지 못했어요. 마지막 상태를 표시해요.")
        case nil: L10n.render("재생 상태를 확인하지 못했어요. 마지막 상태를 표시해요.")
        }
    }
}
