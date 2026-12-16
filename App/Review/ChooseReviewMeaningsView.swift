import JlangReader
import SwiftUI

struct ChooseReviewMeaningsView: View {
    let newLimit: Int
    let rankedWords: () async throws -> [String]
    @Environment(LibraryModel.self) private var library
    @State private var words: [String]?
    @State private var limit = 25
    @State private var errorMessage: String?

    var body: some View {
        List {
            if let words {
                if words.isEmpty {
                    ContentUnavailableView("No words need a meaning", systemImage: "checkmark.circle")
                } else {
                    ForEach(words.prefix(limit), id: \.self) { spelling in
                        NavigationLink {
                            WordReviewView(spelling: spelling, status: .learning, newLimit: newLimit,
                                           markKnown: library.markReviewWordKnown)
                        } label: {
                            Text(spelling)
                        }
                        .listRowBackground(Paper.surface)
                    }
                    if words.count > limit {
                        Button("Show more") { limit += 25 }
                            .listRowBackground(Paper.surface)
                    }
                }
            } else if let errorMessage {
                Text(errorMessage).foregroundStyle(Paper.secondary)
                Button("Try again") { Task { await reload() } }
            } else {
                ProgressView("Finding words with multiple meanings")
            }
        }
        .paperForm()
        .navigationTitle("Choose meanings")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: limit) { await reload() }
        .onAppear {
            if words != nil { Task { await reload() } }
        }
    }

    private func reload() async {
        do {
            let results = try await library.store.ambiguousReviewWords(rankedWords: rankedWords(), limit: limit + 1)
            if !Task.isCancelled {
                words = results
                errorMessage = nil
            }
        } catch {
            if !Task.isCancelled {
                words = nil
                errorMessage = error.localizedDescription
            }
        }
    }
}
