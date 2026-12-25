import AndroidRelayCore
import Foundation

#if canImport(FoundationModels)
    import FoundationModels
#endif

enum DoppSummaryMethod: String, CaseIterable, Codable, Sendable {
    case device, extract, provider

    static var preferred: Self { deviceIssue == nil ? .device : .extract }

    static var deviceIssue: String? {
        #if canImport(FoundationModels)
            if #available(macOS 26.0, *) {
                switch SystemLanguageModel.default.availability {
                case .available:
                    return SystemLanguageModel.default.supportsLocale(L10n.language.locale)
                        ? nil : L10n.render("현재 언어는 이 Mac에서 지원되지 않아요.")
                case .unavailable(.appleIntelligenceNotEnabled): return L10n.render("Apple Intelligence가 꺼져 있어요.")
                case .unavailable(.modelNotReady): return L10n.render("Apple Intelligence 모델 준비 중입니다.")
                case .unavailable: return L10n.render("이 Mac에서는 Apple Intelligence를 사용할 수 없어요.")
                }
            }
        #endif
        return L10n.render("기기 내 요약은 macOS 26 이상에서 지원합니다.")
    }

    var title: String {
        switch self {
        case .device: L10n.render("Mac에서 요약")
        case .extract: L10n.render("원문 발췌")
        case .provider: L10n.render("현재 모델로 요약")
        }
    }

    static func onDevice(_ input: String, instructions: String) async throws -> String {
        #if canImport(FoundationModels)
            if #available(macOS 26.0, *), deviceIssue == nil {
                let model = SystemLanguageModel.default
                let guidance = instructions + (L10n.language == .korean ? "\n한국어로 요약하세요." : "\nSummarize in English.")
                var remaining = input[...]
                var handoff = ""
                while !remaining.isEmpty {
                    try Task.checkCancellation()
                    var piece = remaining.prefix(2600)
                    if #available(macOS 26.4, *) {
                        let budget = model.contextSize - 700 - (try await model.tokenCount(for: guidance + handoff))
                        while piece.count > 128, try await model.tokenCount(for: String(piece)) > budget {
                            piece = piece.prefix(piece.count / 2)
                        }
                    } else {
                        piece = piece.prefix(1300)
                    }
                    if piece.count < remaining.count, let split = piece.lastIndex(of: "\n"), split != piece.startIndex {
                        piece = piece[...split]
                    }
                    let session = LanguageModelSession(model: model, instructions: guidance)
                    let prompt = (handoff.isEmpty ? "" : "Previous summary:\n" + handoff + "\n") + piece
                    let response = try await session.respond(
                        to: prompt, options: GenerationOptions(maximumResponseTokens: 440))
                    handoff = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !handoff.isEmpty else { throw AIServiceError.invalidReply }
                    remaining = remaining.dropFirst(piece.count)
                }
                return handoff
            }
        #endif
        throw AIServiceError.unavailable
    }
}
