import AndroidRelayCore
import Foundation
import SwiftUI

extension View {
    func trackListDate(_ reference: Binding<Date>) -> some View {
        onAppear { reference.wrappedValue = Date() }
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
                reference.wrappedValue = Date()
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
                reference.wrappedValue = Date()
            }
    }
}

extension RelayFormat {
    static func listDate(_ date: Date, now: Date = Date(), calendar: Calendar = .current, heading: Bool = false)
        -> String
    {
        let today = calendar.isDate(date, inSameDayAs: now)
        let yesterday =
            !today
            && calendar.date(byAdding: .day, value: -1, to: now).map { calendar.isDate(date, inSameDayAs: $0) } == true
        if heading && today { return L10n.render("오늘") }
        if heading && yesterday { return L10n.render("어제") }
        let template =
            today || yesterday ? "jm" : calendar.isDate(date, equalTo: now, toGranularity: .year) ? "MMMd" : "yMMMd"
        let formatter: DateFormatter = cached("list." + template) { locale in
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.setLocalizedDateFormatFromTemplate(template)
            return formatter
        }
        if formatter.calendar != calendar { formatter.calendar = calendar }
        if formatter.timeZone != calendar.timeZone { formatter.timeZone = calendar.timeZone }
        return (yesterday ? L10n.render("어제") + " " : "") + formatter.string(from: date)
    }
}
