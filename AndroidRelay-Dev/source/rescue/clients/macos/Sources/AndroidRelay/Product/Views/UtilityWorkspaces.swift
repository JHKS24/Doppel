import AndroidRelayCore
import SwiftUI

struct DirectClipboardWorkspace: View {
    let root: ProductRoot
    @ObservedObject var service: ProductService
    @ObservedObject var controller: DirectSharingController
    var body: some View {
        ClipboardWorkspace(
            root: root,
            draft: $controller.draft,
            isBusy: controller.isBusy,
            isReceiving: controller.isReceivingClipboard,
            phoneStatus: service.status,
            connected: service.isConnected,
            copyFromMac: controller.copyFromMac,
            receiveFromPhone: { await controller.receiveClipboardCompletion() },
            cancelReceive: controller.cancelClipboardReceive
        )
    }
}
struct ProductNotificationDeliveryMenu: View {
    private struct EditorSnapshot: Identifiable {
        let id = UUID()
        let sources: [NotificationSource]
    }
    @ObservedObject var collection: ProductCollections
    @State private var editor: EditorSnapshot?
    var body: some View {
        Button {
            editor = EditorSnapshot(sources: NotificationPackageRows.packageWide(collection.notificationSources))
        } label: {
            Label(L10n.render("수신 설정"), systemImage: "slider.horizontal.3")
        }
        .help(L10n.render("앱마다 소리, 무음, 알림센터 전송 여부를 선택해요."))
        .sheet(item: $editor) { snapshot in
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xl) {
                HStack {
                    Text(L10n.render("앱별 알림")).font(.headline)
                    Spacer()
                    Button(L10n.render("완료")) { editor = nil }.keyboardShortcut(.defaultAction)
                }
                if snapshot.sources.isEmpty {
                    Text(L10n.render("활성 알림 앱이 없어요")).foregroundStyle(.secondary)
                } else {
                    Form {
                        ForEach(snapshot.sources) { source in
                            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
                                Text(source.appName)
                                NotificationAppModePicker(
                                    collection: collection, packageName: source.packageName,
                                    appName: source.appName, inline: true
                                )
                                .pickerStyle(.segmented).labelsHidden()
                            }
                        }
                    }.formStyle(.grouped)
                }
            }
            .padding(RelayMetrics.Spacing.xxl)
            .frame(
                minWidth: RelayMetrics.Size.inspectorMinWidth,
                idealWidth: RelayMetrics.Size.utilityNotificationSheetWidth,
                idealHeight: min(
                    RelayMetrics.Size.utilityNotificationSheetHeight,
                    CGFloat(snapshot.sources.count) * RelayMetrics.Size.utilityNotificationRowHeight
                        + RelayMetrics.Size.utilityNotificationHeaderHeight))
        }
    }
}

struct NotificationAppModePicker: View {
    @EnvironmentObject private var prefs: ProductPreferences
    let collection: ProductCollections
    let packageName: String
    let appName: String
    var inline = false
    var phoneOnly: Bool? = nil

    var body: some View {
        let isPhoneOnly = self.phoneOnly ?? collection.isPhoneOnlyDestination(packageName)
        Picker(
            appName,
            selection: Binding<MacNotificationMode?>(
                get: {
                    if !isPhoneOnly, !collection.isNotificationEnabled(for: packageName) { return .off }
                    return prefs.policy.macNotificationOverrides[packageName]
                },
                set: { mode in
                    guard prefs.isAuthority else { return }
                    collection.setNotificationEnabled(true, for: packageName)
                    prefs.setMacNotificationMode(mode, for: packageName, appName: appName)
                }
            )
        ) {
            Text(inline ? L10n.render("기본값") : L10n.render("기본값 따르기")).tag(MacNotificationMode?.none)
            ForEach(MacNotificationMode.allCases, id: \.self) { mode in
                Text(
                    inline
                        ? (mode == .sound
                            ? L10n.render("소리") : mode == .silent ? L10n.render("무음") : L10n.render("전송 안 함"))
                        : mode.title
                )
                .tag(Optional(mode))
            }
        }
        .disabled(!prefs.isAuthority)
        .accessibilityLabel(L10n.render("\(appName) 알림 방식"))
    }
}
extension RelayMetrics.Size {
    fileprivate static let utilityNotificationSheetWidth: CGFloat = 500
    fileprivate static let utilityNotificationSheetHeight: CGFloat = 600
    fileprivate static let utilityNotificationRowHeight: CGFloat = 88
    fileprivate static let utilityNotificationHeaderHeight: CGFloat = 110
}
