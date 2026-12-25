import AndroidRelayCore
import AppKit
import Combine
import SwiftUI

struct MenuBarNotificationIcon: View {
    let item: AndroidNotificationSnapshot
    let collection: ProductCollections

    var body: some View {
        NotificationAppIcon(item: item, collection: collection, edge: RelayMetrics.Size.iconLarge)
    }
}
