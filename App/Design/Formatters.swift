import Foundation

enum Formatters {
    static func dayCount(_ count: Int) -> String {
        "\(count.formatted()) \(count == 1 ? "day" : "days")"
    }

    static func remainingDuration(_ seconds: TimeInterval) -> String {
        guard seconds >= 60 else { return seconds > 0 ? "Under 1 min" : "0 min" }
        let minutes = (seconds / 60).rounded(.up)
        return Duration.seconds(minutes * 60).formatted(
            .units(allowed: [.hours, .minutes], width: .abbreviated, maximumUnitCount: 2)
        )
    }
}
