import JlangReader
import SwiftUI

struct WordCardView: View {
    let word: ReaderWord
    let speech: PolishSpeech
    let lookup: ReadingVocabulary?
    let lookupError: String?
    let contextualMeaning: String?
    let studyInteraction: () -> Void
    let save: (WordCard) async throws -> Void
    let close: () -> Void

    @State private var errorMessage: String?
    @State private var isSaving = false
    @State private var editingMeaning = false
    @State private var showsAllMeanings = false
    @State private var draft = ""

    private var card: WordCard? { lookup?.card }
    private var meanings: [DictionaryMeaning] { lookup?.meanings ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 0) {
                Text(word.form)
                    .font(.system(.headline, design: .serif))
                    .accessibilityIdentifier("wordCardForm")
                Spacer(minLength: 8)
                SpeechPlaybackButton(
                    speech: speech,
                    target: .word(word.id),
                    text: word.form,
                    title: "Speak word",
                    onInteraction: studyInteraction
                )
                .foregroundStyle(Paper.accent)
                .accessibilityIdentifier("speakWord")
                if let card {
                    Button {
                        draft = card.meaning
                        editingMeaning = true
                    } label: {
                        Image(systemName: "square.and.pencil")
                            .foregroundStyle(Paper.accent)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Edit optional custom meaning")
                }
            }

            if let card {
                if !card.meaning.isEmpty {
                    Text(card.meaning).font(.subheadline)
                } else if !meanings.isEmpty {
                    if showsAllMeanings {
                        ScrollView {
                            meaningList(expanded: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(height: 150)
                    } else {
                        meaningList(expanded: false)
                    }
                    HStack(alignment: .top) {
                        if let url = meanings.first?.wiktionaryURL {
                            Link("Wiktionary · CC BY-SA 4.0", destination: url)
                        }
                        Spacer(minLength: 5)
                        if meanings.count > 2 || meanings.contains(where: { $0.gloss.split(separator: "\n").count > 2 }) {
                            Button(showsAllMeanings ? "Fewer meanings" : "More meanings") {
                                showsAllMeanings.toggle()
                                speech.telemetry.log(.dictionary(expanded: showsAllMeanings))
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(Paper.accent)
                        }
                    }
                    .font(.caption2)
                } else if let contextualMeaning {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("In this sentence")
                            .font(.caption2)
                            .foregroundStyle(Paper.secondary)
                        Text(contextualMeaning)
                            .font(.subheadline)
                            .accessibilityIdentifier("wordCardContextualMeaning")
                    }
                } else {
                    Text("No dictionary meaning found.")
                        .font(.subheadline)
                        .foregroundStyle(Paper.secondary)
                }

                HStack(spacing: 8) {
                    statusButton(.ignored, current: card)
                    statusButton(.learning, current: card)
                    statusButton(.learned, current: card)
                }
                .disabled(isSaving)
            } else if lookupError == nil {
                Text("Looking up…")
                    .font(.subheadline)
                    .foregroundStyle(Paper.secondary)
            }

            if let errorMessage = errorMessage ?? lookupError {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(Paper.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(Paper.ink)
        .tint(Paper.accent)
        .accessibilityIdentifier("wordCard")
        .alert("Custom meaning (optional)", isPresented: $editingMeaning) {
            TextField("Meaning", text: $draft)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                guard var card else { return }
                card.meaning = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                persist(card, dismiss: false)
            }
        }
    }

    private func meaningList(expanded: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(meanings.prefix(expanded ? meanings.count : 2)) { meaning in
                VStack(alignment: .leading, spacing: 2) {
                    let glosses = meaning.gloss.split(separator: "\n")
                    Text(glosses.prefix(expanded ? glosses.count : 2).joined(separator: " · "))
                        .font(.subheadline)
                        .lineLimit(expanded ? nil : 3)
                    if meanings.count > 1 || WordForms.key(for: word.form) != WordForms.key(for: meaning.headword) {
                        Text("\(meaning.headword) · \(meaning.partOfSpeech)")
                            .font(.caption2)
                            .foregroundStyle(Paper.secondary)
                    }
                }
            }
        }
    }

    private func statusButton(_ status: WordCard.Status, current: WordCard) -> some View {
        let selected = current.status == status
        let label = status.displayLabel
        let icon = status.systemImage ?? "circle"
        return Button {
            var updated = current
            updated.status = status
            persist(updated, dismiss: true)
        } label: {
            ViewThatFits(in: .horizontal) {
                Text(label).font(.subheadline.weight(.medium)).fixedSize()
                Image(systemName: icon).font(.body)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .foregroundStyle(selected ? Paper.accentInk : Paper.ink)
            .background(selected ? Paper.accent : Paper.surface, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func persist(_ updated: WordCard, dismiss: Bool) {
        guard !isSaving else { return }
        isSaving = true
        errorMessage = nil
        Task {
            defer { isSaving = false }
            do {
                try await save(updated)
                if dismiss { close() }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
