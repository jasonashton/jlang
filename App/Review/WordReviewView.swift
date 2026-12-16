import JlangReader
import SwiftUI

struct WordReviewView: View {
    let spelling: String
    let status: WordCard.Status
    var initialCard: VocabularyReviewCard?
    var newLimit: Int?
    var advance: (() async throws -> VocabularyReviewItem?)?
    let markKnown: (String) async throws -> Void

    @Environment(LibraryModel.self) private var library
    @Environment(StudyModel.self) private var study
    @Environment(PolishSpeech.self) private var speech
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var card: VocabularyReviewCard?
    @State private var choices: [VocabularyReviewCard] = []
    @State private var isLoading = true
    @State private var isSaving = false
    @State private var isRevealed = false
    @State private var markedKnown = false
    @State private var isGraded = false
    @State private var errorMessage: String?
    @State private var details: VocabularyReviewDetails?
    @State private var senseExample: VocabularySource?
    @State private var isLookingForExample = false
    @State private var isVisible = false
    @State private var isCardDue = false
    @State private var reviewClock: StudyClock?

    private struct DetailsKey: Equatable {
        let spelling: String
        let meaning: String
        let headword: String?
    }

    private struct DueSchedule: Equatable {
        let card: VocabularyReviewCard?
        let scenePhase: ScenePhase
    }

    private var detailsKey: DetailsKey? {
        card.map { DetailsKey(spelling: $0.spelling, meaning: $0.meaning, headword: $0.headword) }
    }

    private var choosingMeaning: Bool { card == nil && choices.count > 1 }
    private var activeReviewWord: String? {
        guard isVisible, scenePhase == .active, !isGraded, !isSaving, errorMessage == nil,
              isCardDue, let card else { return nil }
        return card.spelling
    }

    var body: some View {
        Form {
            if let card {
                Section {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(card.spelling)
                                .font(.system(.largeTitle, design: .serif))
                                .accessibilityAddTraits(.isHeader)
                            if let headword = details?.headword ?? card.headword, headword != card.spelling {
                                Text(headword).foregroundStyle(Paper.secondary)
                            }
                            if let part = details?.partOfSpeech {
                                Text(part).font(.subheadline).foregroundStyle(Paper.secondary)
                            }
                        }
                        Spacer()
                        SpeechPlaybackButton(speech: speech, target: .reviewWord, text: card.spelling,
                                             title: "Play word", onInteraction: reviewInteraction)
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("playReviewWord")
                    }
                    if let due = card.due {
                        LabeledContent("Next review") { Text(due, format: .dateTime.month().day().hour().minute().second()) }
                    }
                    if !isGraded && isCardDue {
                        if isRevealed {
                            Text(card.meaning)
                        } else {
                            Button("Reveal meaning") {
                                reviewInteraction()
                                isRevealed = true
                            }
                        }
                    }
                    if isRevealed {
                        Button("Forgot") {
                            reviewInteraction()
                            Task { await grade(card, .forgot) }
                        }
                        Button("Recalled") {
                            reviewInteraction()
                            Task { await grade(card, .recalled) }
                        }
                    }
                    if let advance, isGraded || !isCardDue {
                        Button("Next word") {
                            Task {
                                await save {
                                    if let item = try await advance() {
                                        selectCard(item.card)
                                        speech.stop(.reviewWord)
                                        speech.stop(.reviewSentence)
                                        markedKnown = item.status == .learned
                                        isGraded = false
                                        isRevealed = false
                                    } else {
                                        dismiss()
                                    }
                                }
                            }
                        }
                    }
                }
                .listRowBackground(Paper.surface)

                if let example = details?.example {
                    Section("From your library") {
                        Text(example.sentence).font(.system(.body, design: .serif))
                        Text(example.bookTitle).font(.caption).foregroundStyle(Paper.secondary)
                        SpeechPlaybackButton(speech: speech, target: .reviewSentence, text: example.sentence,
                                             title: "Play sentence", showsTitle: true, onInteraction: reviewInteraction)
                            .accessibilityIdentifier("playReviewSentence")
                    }
                    .listRowBackground(Paper.surface)
                }

                if let inflections = details?.inflections, !inflections.isEmpty {
                    Section("Word form") {
                        ForEach(inflections, id: \.self) { form in
                            Text(form).font(.subheadline)
                        }
                    }
                    .listRowBackground(Paper.surface)
                }

                if card.due != nil {
                    Section {
                        if markedKnown {
                            Label("Known", systemImage: "checkmark")
                        } else {
                            Button("Mark Known", systemImage: "checkmark") {
                                Task {
                                    await save {
                                        try await markKnown(card.spelling)
                                        markedKnown = true
                                    }
                                }
                            }
                        }
                    }
                    .listRowBackground(Paper.surface)
                }
            } else if !choices.isEmpty {
                if let senseExample {
                    Section("Book example") {
                        Text(senseExample.sentence).font(.system(.body, design: .serif))
                        Text(senseExample.bookTitle).font(.caption).foregroundStyle(Paper.secondary)
                        SpeechPlaybackButton(speech: speech, target: .reviewSentence, text: senseExample.sentence,
                                             title: "Play sentence", showsTitle: true)
                    }
                    .listRowBackground(Paper.surface)
                } else if isLookingForExample {
                    ProgressView("Looking for a book example")
                        .listRowBackground(Paper.surface)
                }
                Section("Choose a meaning for \(spelling)") {
                    ForEach(choices.indices, id: \.self) { index in
                        let choice = choices[index]
                        Button {
                            selectCard(choice)
                        } label: {
                            VStack(alignment: .leading) {
                                Text(choice.meaning)
                                if let headword = choice.headword {
                                    Text(headword).font(.caption).foregroundStyle(Paper.secondary)
                                }
                            }
                        }
                    }
                }
                .listRowBackground(Paper.surface)
            } else if isLoading {
                ProgressView()
            } else if errorMessage == nil {
                Text("This word is unavailable for review.")
            }
        }
        .disabled(isSaving)
        .paperForm()
        .navigationTitle("Review")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { isVisible = true }
        .onDisappear {
            isVisible = false
            reviewClock = nil
        }
        .onChange(of: activeReviewWord, initial: true) { _, word in
            reviewClock = word.map { _ in beginReviewClock() }
        }
        .toolbar {
            if advance != nil {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .task {
            defer { isLoading = false }
            markedKnown = status == .learned
            if let initialCard {
                selectCard(initialCard)
                return
            }
            do {
                choices = try await library.store.reviewCards(for: spelling)
                if choices.count == 1 { selectCard(choices.first) }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        .task(id: DueSchedule(card: card, scenePhase: scenePhase)) {
            guard let card else {
                isCardDue = false
                return
            }
            guard let due = card.due else {
                isCardDue = true
                return
            }
            let remaining = due.timeIntervalSinceNow
            if remaining <= 0 {
                isCardDue = true
            } else {
                isCardDue = false
                do {
                    try await Task.sleep(for: .seconds(remaining))
                    isCardDue = true
                } catch {}
            }
        }
        .task(id: detailsKey) {
            guard let card else { return }
            do {
                let result = try await library.store.reviewDetails(for: card)
                if !Task.isCancelled { details = result }
            } catch {
                if !Task.isCancelled { errorMessage = error.localizedDescription }
            }
        }
        .task(id: choosingMeaning) {
            guard choosingMeaning else { return }
            isLookingForExample = true
            do {
                let example = try await library.store.reviewExample(for: spelling)
                if !Task.isCancelled { senseExample = example }
            } catch {
                if !Task.isCancelled { errorMessage = error.localizedDescription }
            }
            if !Task.isCancelled { isLookingForExample = false }
        }
        .errorAlert("Review", message: $errorMessage)
    }

    private func beginReviewClock() -> StudyClock {
        var clock = StudyClock()
        clock.begin(idleLimit: StudyClock.reviewIdleLimit, date: .now, uptime: ProcessInfo.processInfo.systemUptime)
        return clock
    }

    private func reviewInteraction() {
        guard activeReviewWord != nil else { return }
        guard var clock = reviewClock else {
            reviewClock = beginReviewClock()
            return
        }
        let interval = clock.interact(date: .now, uptime: ProcessInfo.processInfo.systemUptime)
        reviewClock = clock
        if let interval { study.recordStudy(interval, isLibrary: library.session == nil) }
    }

    private func selectCard(_ next: VocabularyReviewCard?) {
        let oldKey = detailsKey
        card = next
        isCardDue = next.map { ($0.due ?? .distantPast) <= .now } ?? false
        if detailsKey != oldKey {
            details = nil
        }
    }

    private func grade(_ card: VocabularyReviewCard, _ grade: VocabularyReviewGrade) async {
        await save {
            let updated = try await library.store.gradeReview(card, grade, id: UUID(), newLimit: newLimit)
            selectCard(updated)
            isRevealed = false
            isGraded = advance != nil
        }
    }

    private func save(_ operation: () async throws -> Void) async {
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        do { try await operation() }
        catch { errorMessage = error.localizedDescription }
    }
}
