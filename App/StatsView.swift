import Charts
import JlangReader
import SwiftUI

struct StatsView: View {
    let model: ReaderModel

    @Environment(\.dismiss) private var dismiss
    @Environment(\.calendar) private var calendar
    @State private var period = StudyPeriod.week
    @State private var selectedDate: Date?
    @State private var metric = Metric.wordsRead
    @State private var result: StudyStatistics?
    @State private var error: String?
    @State private var attempts = 0
    private var date: Date { selectedDate ?? model.latestStudyDate }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Picker("Activity period", selection: $period) {
                        ForEach(StudyPeriod.allCases, id: \.self) { option in
                            Text(option.rawValue).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("activityPeriod")

                    if let component = period.calendarComponent {
                        dateNavigation(component)
                    }

                    if let result {
                        overview(result)
                        activity(result)
                        if period != .day, result.activeDays > 0 {
                            history(result)
                        }
                    } else if let error {
                        Text(error).foregroundStyle(Paper.secondary)
                        Button("Try again") { attempts += 1 }
                    } else {
                        ProgressView().frame(maxWidth: .infinity, minHeight: 120)
                    }
                }
                .padding(20)
                .frame(maxWidth: 620)
                .frame(maxWidth: .infinity)
            }
            .background(Paper.background)
            .foregroundStyle(Paper.ink)
            .tint(Paper.accent)
            .navigationTitle("Stats")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.tint(Paper.accent)
                }
            }
        }
        .task(id: Query(period: period, date: date, attempts: attempts)) {
            result = nil
            error = nil
            do {
                let stats = try await model.statistics(for: period, containing: date)
                if !Task.isCancelled { result = stats }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func dateNavigation(_ component: Calendar.Component) -> some View {
        HStack {
            dateButton("Previous period", icon: "chevron.left", amount: -1, component: component)
            Spacer(minLength: 4)
            Text(dateTitle(component))
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("activityDate")
            Spacer(minLength: 4)
            dateButton("Next period", icon: "chevron.right", amount: 1, component: component)
                .disabled(calendar.isDate(date, equalTo: model.latestStudyDate, toGranularity: component))
        }
    }

    private func dateButton(
        _ label: String, icon: String, amount: Int, component: Calendar.Component
    ) -> some View {
        Button {
            if let next = calendar.date(byAdding: component, value: amount, to: date) {
                selectedDate = calendar.compare(next, to: model.latestStudyDate, toGranularity: component) == .orderedAscending
                    ? next : nil
            }
        } label: {
            Image(systemName: icon)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(label)
    }

    private func dateTitle(_ component: Calendar.Component) -> String {
        switch component {
        case .weekOfYear:
            guard let week = calendar.dateInterval(of: component, for: date),
                  let last = calendar.date(byAdding: .day, value: -1, to: week.end) else { return "" }
            return week.start.formatted(.dateTime.month(.abbreviated).day()) + " – "
                + last.formatted(.dateTime.month(.abbreviated).day().year())
        case .year:
            return date.formatted(.dateTime.year())
        default:
            return date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().year())
        }
    }

    private func overview(_ stats: StudyStatistics) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 16) {
                Image(systemName: "flame")
                    .font(.title2.weight(.medium))
                    .foregroundStyle(Paper.accent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Current streak").font(.subheadline.weight(.semibold))
                    Text(dayCount(stats.currentStreak))
                        .font(.system(.title, design: .serif).monospacedDigit())
                        .accessibilityIdentifier("currentStreak")
                    Text("Longest streak · \(dayCount(stats.longestStreak))")
                        .font(.footnote)
                        .foregroundStyle(Paper.secondary)
                }
                Spacer(minLength: 0)
            }
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                DailyStudyGoalView(progress: stats.dailyProgress, title: "Today’s study goal")
                if stats.todayKeepsStreak {
                    Label("Today counts toward your streak", systemImage: "checkmark.circle")
                        .font(.footnote)
                        .foregroundStyle(Paper.accent)
                }
            }
            Divider()
            statRow("Known words", stats.knownWords)
            statRow("Currently learning", stats.learningWords)
        }
        .padding(16)
        .background(Paper.surface, in: RoundedRectangle(cornerRadius: 14))
    }

    private func activity(_ stats: StudyStatistics) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("Activity")
                .font(.system(.title3, design: .serif))
                .accessibilityAddTraits(.isHeader)
            ForEach(Metric.allCases, id: \.self) { item in
                if let count = item.count(in: stats.totals) {
                    statRow(item.rawValue, count)
                }
            }
            statRow("Sentences read", stats.totals.sentencesRead)
            if let speed = stats.totals.readingPace.wordsPerMinute {
                statRow("Reading speed", "\(speed.formatted(.number.precision(.fractionLength(0)))) wpm")
            } else {
                statRow("Reading speed", "No timed reading")
            }
            statRow("Active study time", studyTime(stats.totals.activeSeconds))
            statRow("Active days", stats.activeDays)
            if stats.activeDays == 0 {
                Text("No recorded activity in this period.")
                    .font(.footnote)
                    .foregroundStyle(Paper.secondary)
            }
        }
    }

    private func statRow(_ label: String, _ count: Int) -> some View {
        statRow(label, count.formatted())
    }

    private func studyTime(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        let minutes = total / 60
        let remainder = total % 60
        return minutes == 0 ? "\(remainder) sec" : "\(minutes.formatted()) min \(remainder) sec"
    }

    private func statRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
            Spacer(minLength: 12)
            Text(value)
                .fontWeight(.semibold)
                .monospacedDigit()
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }

    private func history(_ stats: StudyStatistics) -> some View {
        let unit: Calendar.Component = period == .week ? .day : period == .year ? .month : .year
        let buckets = Dictionary(grouping: stats.days) {
            calendar.dateInterval(of: unit, for: $0.date)?.start ?? $0.date
        }
        let first = buckets.keys.min()
        let years = first.flatMap { calendar.dateComponents([.year], from: $0, to: .now).year } ?? 0
        let axisStride = period == .week ? 1 : period == .year ? 3 : max(1, (years + 4) / 5)
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Activity over time")
                    .font(.system(.title3, design: .serif))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Picker("Chart metric", selection: $metric) {
                    ForEach(Metric.allCases, id: \.self) { choice in
                        Text(choice.rawValue).tag(choice)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }
            if metric == .readingSpeed, stats.totals.readingPace.wordsPerMinute == nil {
                Text("No timed reading in this period.")
                    .font(.footnote)
                    .foregroundStyle(Paper.secondary)
            } else {
                Chart(buckets.keys.sorted(), id: \.self) { day in
                    let days = buckets[day, default: []]
                    if metric == .readingSpeed {
                        let pace = days.reduce(into: ReadingPace()) { $0.add($1.totals.readingPace) }
                        if let speed = pace.wordsPerMinute {
                            LineMark(x: .value("Date", day, unit: unit), y: .value("Words per minute", speed))
                                .foregroundStyle(Paper.accent)
                                .symbol(.circle)
                        }
                    } else {
                        let count = days.compactMap { metric.count(in: $0.totals) }.reduce(0, +)
                        BarMark(x: .value("Date", day, unit: unit), y: .value(metric.rawValue, count), width: .fixed(16))
                            .foregroundStyle(Paper.accent)
                    }
                }
                .chartXScale(domain: chartRange(unit: unit, first: first))
                .chartXAxis {
                    AxisMarks(values: .stride(by: unit, count: axisStride)) {
                        AxisGridLine()
                        if period == .week {
                            AxisValueLabel(format: .dateTime.weekday(.narrow))
                        } else if period == .year {
                            AxisValueLabel(format: .dateTime.month(.abbreviated))
                        } else {
                            AxisValueLabel(format: .dateTime.year())
                        }
                    }
                }
                .frame(height: 142)
            }
        }
    }

    private func chartRange(unit: Calendar.Component, first: Date?) -> ClosedRange<Date> {
        if let component = period.calendarComponent, let bounds = calendar.dateInterval(of: component, for: date) {
            return bounds.start...bounds.end
        }
        let now = Date.now
        let end = calendar.dateInterval(of: unit, for: now)?.end ?? now
        return (first ?? now)...end
    }

    private struct Query: Equatable {
        let period: StudyPeriod
        let date: Date
        let attempts: Int
    }

    private enum Metric: String, CaseIterable {
        case wordsRead = "Words read"
        case wordsAdded = "Words added"
        case wordsLearned = "Words learned"
        case newKnownWords = "New known words"
        case readingSpeed = "Reading speed (wpm)"

        func count(in totals: StudyTotals) -> Int? {
            switch self {
            case .wordsRead: totals.wordsRead
            case .wordsAdded: totals.wordsAdded
            case .wordsLearned: totals.wordsLearned
            case .newKnownWords: totals.newKnownWords
            case .readingSpeed: nil
            }
        }
    }
}

struct ReadingStudyProgress: View {
    let model: ReaderModel

    var body: some View {
        DailyStudyGoalView(progress: model.studyProgress, title: "Today", compact: true)
            .accessibilityIdentifier("readerStudyProgress")
    }
}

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

func dayCount(_ count: Int) -> String {
    "\(count.formatted()) \(count == 1 ? "day" : "days")"
}
