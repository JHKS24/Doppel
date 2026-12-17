enum MessageLoadingState: Equatable, Sendable {
    case notRequested, loading, loaded, failed

    func presentation(hasContent: Bool) -> MessageLoadingPresentation {
        if hasContent { return .content }
        switch self {
        case .notRequested, .loading: return .loading
        case .loaded: return .empty
        case .failed: return .failed
        }
    }
}

enum MessageLoadingPresentation: Equatable, Sendable {
    case loading, content, empty, failed
}
