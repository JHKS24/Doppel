import AndroidRelayCore
import SwiftUI

public enum RelayPhoneHandoffMetrics {
    public static let width: CGFloat = 440
    public static let height: CGFloat = 260
}

enum PhoneHandoffPresentation: Equatable {
    case waiting, opening, opened, invalidLink, appMissing, openFailed

    init(result: PhoneLauncher.HandoffResult?, opening: Bool) {
        if opening {
            self = .opening
            return
        }
        switch result {
        case nil: self = .waiting
        case .opened?: self = .opened
        case .invalidRoute?: self = .invalidLink
        case .parentUnavailable?: self = .appMissing
        case .openFailed?: self = .openFailed
        }
    }

    var message: String? {
        switch self {
        case .waiting: nil
        case .opening: L10n.render("\(ProductName.app)을 여는 중이에요.")
        case .opened: L10n.render("\(ProductName.app)을 열었어요. 전화나 문자는 그곳에서 확인한 뒤 진행돼요.")
        case .invalidLink: L10n.render("이 링크는 열 수 없어요.")
        case .appMissing: L10n.render("\(ProductName.app) 앱을 찾지 못했어요. 앱을 다시 설치해 주세요.")
        case .openFailed: L10n.render("앱을 열지 못했어요.")
        }
    }

    var isFailure: Bool { [.invalidLink, .appMissing, .openFailed].contains(self) }
    var retriesLink: Bool { self == .openFailed }
    var buttonTitle: String { retriesLink ? L10n.render("다시 시도") : L10n.render("\(ProductName.app)에서 계속하기") }
}

public struct RelayPhoneView: View {
    private let root: ProductRoot
    @ObservedObject private var preferences: ProductPreferences
    @ObservedObject private var phone: ProductPhoneModel
    @State private var lastLink: URL?
    @State private var opening = false

    public init(root: ProductRoot) {
        self.root = root
        preferences = root.preferences
        phone = root.phone
    }

    private var presentation: PhoneHandoffPresentation {
        PhoneHandoffPresentation(result: phone.helperHandoffResult, opening: opening)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xl) {
            HStack(alignment: .top, spacing: RelayMetrics.Spacing.l) {
                Image(systemName: "phone.bubble").font(.title).foregroundStyle(.secondary).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                    Text(L10n.render("전화와 문자는 \(ProductName.app)에서 이어서 해요.")).font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(
                        L10n.render(
                            "링크의 번호와 내용은 \(ProductName.app)로 넘겨요. 전화와 전송은 \(ProductName.app)에서 직접 확인한 뒤에만 진행돼요.")
                    )
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let message = presentation.message {
                HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.s) {
                    if presentation == .opening {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: presentation.isFailure ? "exclamationmark.circle" : "checkmark.circle")
                            .foregroundStyle(presentation.isFailure ? RelayStatusColor.danger : Color.secondary)
                            .accessibilityHidden(true)
                    }
                    Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button(presentation.buttonTitle, action: continueInParent)
                    .buttonStyle(.borderedProminent).disabled(opening)
            }
        }
        .padding(RelayMetrics.Spacing.xxl)
        .frame(
            minWidth: RelayPhoneHandoffMetrics.width, minHeight: RelayPhoneHandoffMetrics.height, alignment: .topLeading
        )
        .productAppearance(preferences.policy.appearance, accent: preferences.policy.accentColor)
        .onOpenURL { handOff($0) }
        .onChange(of: phone.helperHandoffResult) { _, result in if result != nil { opening = false } }
    }

    private func continueInParent() {
        let quick = URL(string: "\(RelayIdentity.current.phoneURLScheme)://quick")!
        handOff(presentation.retriesLink ? lastLink ?? quick : quick)
    }

    private func handOff(_ url: URL) {
        lastLink = url
        phone.helperHandoffResult = nil
        opening = true
        Task { phone.helperHandoffResult = await PhoneLauncher.forward(url) }
    }
}
