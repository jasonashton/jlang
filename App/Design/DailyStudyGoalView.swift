import JlangReader
import SwiftUI

struct DailyStudyGoalView: View {
    let progress: DailyStudyProgress
    let title: String
    var compact = false

    private var time: String {
        let seconds = Int(progress.activeSeconds)
        return "\(seconds / 60):\(String(format: "%02d", seconds % 60)) / \(progress.goal.rawValue) min"
    }

    var body: some View {
        Group {
            if compact {
                HStack(spacing: 10) {
                    Text(title)
                    meter
                    Text(time).monospacedDigit()
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(title)
                        Spacer(minLength: 8)
                        Text(time).monospacedDigit()
                    }
                    meter
                }
            }
        }
        .font(compact ? .caption : .subheadline)
        .foregroundStyle(Paper.secondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Today’s study goal")
        .accessibilityValue(time)
    }

    private var meter: some View {
        ProgressView(value: min(progress.activeSeconds, progress.goal.seconds), total: progress.goal.seconds)
            .tint(Paper.accent)
    }
}
