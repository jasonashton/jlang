import JlangReader
import SwiftUI
import Translation

struct ListeningPracticeView: View {
    let books: [LibraryBook]
    @Environment(\.dismiss) private var dismiss
    @Environment(StudyModel.self) private var study

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(books) { book in
                        NavigationLink {
                            PracticeSession(book: book)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(book.title).font(.headline)
                                Text(book.finishedAt == nil ? "Before your bookmark" : "Finished book")
                                    .font(.subheadline).foregroundStyle(Paper.secondary)
                            }
                        }
                        .disabled(book.sentenceNumber <= 1 && book.finishedAt == nil)
                    }
                } header: {
                    Text("Choose a book")
                } footer: {
                    Text("Listen to passages before your bookmark or anywhere in a finished book. Questions use on-device English translations and Apple Intelligence when available. Audio uses your usual Polish voice. Your bookmark stays put.")
                }
                .listRowBackground(Paper.surface)
            }
            .paperForm()
            .overlay {
                if books.isEmpty {
                    ContentUnavailableView("No books yet", systemImage: "books.vertical",
                                           description: Text("Read a few sentences in a book to start listening."))
                }
            }
            .navigationTitle("Listening practice")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .tint(Paper.accent)
        .onDisappear { Task { await study.refreshDisplay(isLibrary: true) } }
    }
}

private struct PracticeSession: View {
    let book: LibraryBook
    @Environment(LibraryModel.self) private var library
    @State private var passages: [ListeningPassage]?
    @State private var index = 0
    @State private var error: String?
    @State private var reload = UUID()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let error {
                    Text(error)
                    Button("Try again") { reload = UUID() }
                } else if let passages {
                    if passages.indices.contains(index) {
                        ProgressView(value: Double(index + 1), total: Double(passages.count))
                        Text("Passage \(index + 1) of \(passages.count) · Chapter \(passages[index].chapter + 1)")
                            .font(.subheadline).foregroundStyle(Paper.secondary)
                        PracticePlayer(book: book, passage: passages[index],
                                       last: index + 1 == passages.count) { index += 1 }
                            .id(index)
                    } else {
                        Text(passages.isEmpty ? "No matching passages" : "Session complete")
                            .font(.title2.weight(.semibold))
                        if !passages.isEmpty {
                            Button("Another session") { reload = UUID() }.buttonStyle(.borderedProminent)
                        }
                    }
                } else {
                    ProgressView("Finding familiar passages…")
                }
            }
            .padding(20)
            .frame(maxWidth: 620, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(Paper.background)
        .foregroundStyle(Paper.ink)
        .navigationTitle(book.title)
        .task(id: reload) {
            passages = nil
            index = 0
            error = nil
            do {
                let all = try await library.store.listeningPassages(for: book.id)
                try Task.checkCancellation()
                let suitable = all.filter { $0.text.split(whereSeparator: \.isWhitespace).count >= 5 }
                passages = Array((suitable.isEmpty ? all : suitable).shuffled().prefix(5))
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}

private struct PracticePlayer: View {
    let book: LibraryBook
    let passage: ListeningPassage
    let last: Bool
    let next: () -> Void
    @Environment(PolishSpeech.self) private var speech
    @Environment(StudyModel.self) private var study
    @Environment(\.scenePhase) private var phase
    @State private var visit = UUID()
    @State private var plays = 0
    @State private var started = false
    @State private var revealed = false
    @State private var question: PracticeQuestionResult?
    @State private var retry = 0
    @State private var choice: Int?
    @State private var answered = false
    @State private var flagged = false
    @State private var clock = StudyClock()
    private var telemetry: LearningTelemetry { speech.telemetry }
    private var playing: Bool { speech.playing == .practice }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Listen for what happened").font(.title2.weight(.semibold))
            Button {
                if playing {
                    interact()
                    speech.stop(.practice)
                } else {
                    if !started { begin() }
                    interact()
                    speech.play(.practice, text: passage.text) { finished in
                        if finished, telemetry.practice == visit { plays += 1 }
                    }
                }
            } label: {
                Label(playing ? "Stop" : plays == 0 ? "Play passage" : "Listen again",
                      systemImage: playing ? "stop.fill" : "play.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).controlSize(.large).foregroundStyle(Paper.accentInk)
            .modifier(SpeechPlaybackAlert(speech: speech, target: .practice))

            if plays > 0 {
                switch question {
                case .ready(let item): quiz(item)
                case .unavailable(let reason):
                    Text(PracticeQuestionResult.unavailable(reason).message).foregroundStyle(Paper.secondary)
                    if reason == "translation", #available(iOS 26.4, *) {
                        PreparePracticeTranslation { retry += 1 }
                    }
                case nil: ProgressView("Preparing a question…")
                }
                if !revealed && !answered {
                    Button("Show Polish transcript", systemImage: "text.alignleft") {
                        interact()
                        telemetry.log(.reveal)
                        revealed = true
                    }
                }
                if revealed || answered {
                    Text(passage.text).font(.system(.title3, design: .serif)).lineSpacing(6)
                        .frame(maxWidth: .infinity, alignment: .leading).paperCard()
                }
            }
            Button(last ? "Finish session" : "Next passage", systemImage: "arrow.right") {
                end("next")
                next()
            }
            .frame(minHeight: 44)
        }
        .task(id: started ? retry : -1) {
            guard started else { return }
            question = nil
            let result = await PracticeQuestionResult.generate(passage.text)
            guard !Task.isCancelled, telemetry.practice == visit else { return }
            question = result
        }
        .onChange(of: phase) { _, new in
            if new != .active {
                clock = StudyClock()
                speech.stop(.practice)
            } else if started { startClock() }
        }
        .onDisappear { end("dismissed") }
    }

    @ViewBuilder
    private func quiz(_ item: ListeningQuestion) -> some View {
        Text(item.prompt).font(.headline)
            .onAppear {
                let key = LearningEvent.key(([item.prompt] + item.options).joined(separator: "\n"), salt: telemetry.recorder.salt)
                telemetry.log(.practiceQuestion(state: "ready", key: key))
            }
        ForEach(item.options.indices, id: \.self) { i in
            Button {
                answer(i, item)
            } label: {
                HStack {
                    Text(item.options[i]).multilineTextAlignment(.leading)
                    Spacer()
                    if answered && i == item.answer {
                        Image(systemName: "checkmark.circle.fill").accessibilityLabel("Suggested answer")
                    } else if choice == i {
                        Image(systemName: "xmark.circle").accessibilityLabel("Your answer")
                    }
                }
                .frame(minHeight: 24).paperCard()
            }
            .buttonStyle(.plain)
            .disabled(answered || playing)
        }
        if answered {
            Text(choice == item.answer ? "That matches the translation." : "Suggested answer: \(item.options[item.answer])")
                .font(.headline)
            Text("“\(item.evidence)”").italic()
            Button(flagged ? "Excluded from results" : "Question seems wrong", systemImage: "flag") {
                flagged = true
                telemetry.log(.practiceFlagged)
            }
            .disabled(flagged)
        } else {
            Button("I’m not sure") { answer(nil, item) }.disabled(playing)
        }
        Text("Generated from an English translation. Check the Polish if something seems off.")
            .font(.footnote).foregroundStyle(Paper.secondary)
    }

    private func answer(_ index: Int?, _ item: ListeningQuestion) {
        guard !answered else { return }
        interact()
        choice = index
        answered = true
        telemetry.log(.practiceAnswer(choice: index, correct: item.answer, plays: plays, transcript: revealed))
        telemetry.recorder.commit()
    }

    private func begin() {
        started = true
        telemetry.practice = visit
        telemetry.log(.listeningPractice(book: book.id, chapter: passage.chapter, start: passage.sentences.startIndex,
                                         end: passage.sentences.endIndex, confirmed: nil))
        startClock()
    }

    private func startClock() {
        clock.begin(idleLimit: 60, date: .now, uptime: ProcessInfo.processInfo.systemUptime)
    }

    private func interact() {
        if let span = clock.interact(date: .now, uptime: ProcessInfo.processInfo.systemUptime) {
            study.recordStudy(span, isLibrary: true)
        }
    }

    private func end(_ reason: String) {
        guard telemetry.practice == visit else { return }
        interact()
        speech.stop(.practice)
        if case .unavailable(let code) = question { telemetry.log(.practiceQuestion(state: code, key: nil)) }
        telemetry.log(.practiceEnded(reason: reason))
        telemetry.practice = nil
        telemetry.recorder.commit()
    }
}

@available(iOS 26.4, *)
private struct PreparePracticeTranslation: View {
    let ready: @MainActor @Sendable () -> Void
    @State private var configuration: TranslationSession.Configuration?
    @State private var failed = false

    var body: some View {
        Button("Download translation languages", systemImage: "arrow.down.circle") {
            failed = false
            configuration = .init(source: Locale.Language(identifier: "pl"), target: Locale.Language(identifier: "en"))
        }
        .disabled(configuration != nil)
        .translationTask(configuration) { @Sendable session in
            let success: Bool
            do {
                try await session.prepareTranslation()
                success = true
            } catch {
                success = false
            }
            await MainActor.run {
                configuration = nil
                guard !Task.isCancelled else { return }
                if success { ready() } else { failed = true }
            }
        }
        if failed { Text("Download didn’t finish. Try again or use Apple Translate.").font(.footnote) }
    }
}
