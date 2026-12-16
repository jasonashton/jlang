import JlangReader
import SwiftUI

struct ReviewQueueView: View {
    @Environment(LibraryModel.self) private var library
    @Environment(StudyModel.self) private var study
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppStorageKeys.dailyNewReviewLimit) private var newLimit = 5
    @State private var enrolled: [VocabularyReviewItem] = []
    @State private var progress: VocabularyReviewProgress?
    @State private var rankedWords: [String]?
    @State private var selection: VocabularyReviewItem?
    @State private var isStarting = false
    @State private var sessionComplete = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TimelineView(.periodic(from: .now, by: 15)) { context in
                        let due = enrolled.filter { ($0.card.due ?? .distantFuture) <= context.date }.count
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .top, spacing: 12) { reviewStats(due: due) }
                            VStack(alignment: .leading, spacing: 16) { reviewStats(due: due) }
                        }
                        .padding(.vertical, 8)
                    }
                    DailyStudyGoalView(progress: study.studyProgress, title: "Study goal")
                        .padding(.vertical, 4)
                } header: {
                    Text("Today")
                }
                .listRowBackground(Paper.surface)

                Section {
                    Button("Start review", systemImage: "play.fill") { Task { await start() } }
                        .disabled(isStarting)
                        .accessibilityIdentifier("startReview")
                    NavigationLink {
                        ChooseReviewMeaningsView(newLimit: newLimit, rankedWords: reviewRanking)
                    } label: {
                        Label("Choose meanings", systemImage: "list.bullet.rectangle")
                    }
                    .accessibilityIdentifier("chooseReviewMeanings")
                    if isStarting {
                        ProgressView()
                    } else if sessionComplete {
                        Text("You’re caught up for now.")
                            .foregroundStyle(Paper.secondary)
                    }
                }
                .listRowBackground(Paper.surface)

                if !enrolled.isEmpty {
                    Section("Enrolled words") {
                        ForEach(enrolled) { item in
                            Button {
                                selection = item
                            } label: {
                                LabeledContent {
                                    if let due = item.card.due {
                                        Text(due, format: .dateTime.month().day().hour().minute())
                                            .foregroundStyle(Paper.secondary)
                                    }
                                } label: {
                                    VStack(alignment: .leading) {
                                        Text(item.id).foregroundStyle(Paper.ink)
                                        Text(item.status.displayLabel).font(.caption).foregroundStyle(Paper.secondary)
                                    }
                                }
                            }
                            .swipeActions(edge: .trailing) {
                                if item.status != .learned {
                                    Button("Mark Known", systemImage: "checkmark") {
                                        Task { await markKnown(item.id) }
                                    }
                                    .tint(Paper.accent)
                                }
                            }
                            .contextMenu {
                                if item.status != .learned {
                                    Button("Mark Known", systemImage: "checkmark") {
                                        Task { await markKnown(item.id) }
                                    }
                                }
                            }
                        }
                    }
                    .listRowBackground(Paper.surface)
                }
            }
            .paperForm()
            .navigationTitle("Review")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .task(id: study.latestStudyDate) { await reload() }
            .onAppear {
                if progress != nil { Task { await reload() } }
            }
            .sheet(item: $selection, onDismiss: { Task { await reload() } }) { item in
                NavigationStack {
                    WordReviewView(spelling: item.id, status: item.status, initialCard: item.card,
                                   newLimit: newLimit, advance: next, markKnown: library.markReviewWordKnown)
                }
                .tint(Paper.accent)
            }
            .errorAlert("Review", message: $errorMessage)
        }
        .tint(Paper.accent)
    }

    @ViewBuilder
    private func reviewStats(due: Int) -> some View {
        reviewStat(progress == nil ? "—" : due.formatted(), title: "Due now")
        reviewStat(progress?.reviewed.formatted() ?? "—", title: "Answers")
        reviewStat(progress?.recallRate?.formatted(.percent.precision(.fractionLength(0))) ?? "—", title: "Recall")
    }

    private func reviewStat(_ value: String, title: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value).font(.system(.title, design: .serif).monospacedDigit()).foregroundStyle(Paper.accent)
            Text(title).font(.subheadline).foregroundStyle(Paper.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func reload() async {
        rankedWords = nil
        do {
            enrolled = try await library.store.enrolledReviews()
            progress = try await library.store.reviewProgress()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func markKnown(_ spelling: String) async {
        do {
            try await library.markReviewWordKnown(spelling)
            await reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func start() async {
        guard !isStarting else { return }
        isStarting = true
        defer { isStarting = false }
        do { selection = try await next() }
        catch { errorMessage = error.localizedDescription }
    }

    private func next() async throws -> VocabularyReviewItem? {
        if let due = try await library.store.nextReview(rankedWords: [], newLimit: newLimit) {
            sessionComplete = false
            return due
        }
        if newLimit > 0 {
            if let item = try await library.store.nextReview(rankedWords: reviewRanking(), newLimit: newLimit) {
                sessionComplete = false
                return item
            }
        }
        sessionComplete = true
        return nil
    }

    private func reviewRanking() async throws -> [String] {
        if let rankedWords { return rankedWords }
        let words = try await library.store.rankedNewReviewWords()
        rankedWords = words
        return words
    }
}
