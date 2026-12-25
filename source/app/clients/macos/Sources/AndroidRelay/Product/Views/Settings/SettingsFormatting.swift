import Foundation

extension RelayFormat {
    static func settingsPercent(_ value: Double) -> String {
        let style: FloatingPointFormatStyle<Double>.Percent = cached("settings.percent") { locale in
            .percent.precision(.fractionLength(0)).locale(locale)
        }
        return style.format(value)
    }
}
