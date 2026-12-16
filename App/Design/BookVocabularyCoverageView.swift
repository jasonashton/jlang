import JlangReader
import SwiftUI

struct KnownWordsLabel: View {
    let fraction: Double

    var body: some View {
        Text("\(fraction, format: .percent.precision(.fractionLength(0...1)).rounded(rule: .down)) known")
            .font(.caption.weight(.medium))
            .foregroundStyle(Paper.accent)
            .monospacedDigit()
    }
}

struct BookVocabularyCoverageView: View {
    let coverage: BookVocabularyCoverage?
    let refresh: (Bool) async throws -> Void

    @State private var isRefreshing = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Known words").font(.headline).accessibilityAddTraits(.isHeader)
            if let coverage {
                if let fraction = coverage.fraction {
                    KnownWordsLabel(fraction: fraction)
                    Text("\(coverage.knownWords.formatted()) of \(coverage.totalWords.formatted()) word occurrences")
                        .font(.subheadline)
                        .foregroundStyle(Paper.secondary)
                } else {
                    Text("This book has no words to count.").foregroundStyle(Paper.secondary)
                }
                Text("Checked \(coverage.checkedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(Paper.secondary)
            }
            if isRefreshing {
                ProgressView("Checking vocabulary…").font(.subheadline)
            } else {
                if let errorMessage {
                    Text(errorMessage).font(.footnote).foregroundStyle(Paper.secondary)
                }
                Button(coverage == nil ? "Check known words" : "Refresh known words", systemImage: "arrow.clockwise") {
                    Task { await update(force: true) }
                }
                .font(.subheadline)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .paperCard()
        .task { await update(force: false) }
    }

    private func update(force: Bool) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        errorMessage = nil
        defer { isRefreshing = false }
        do {
            try await refresh(force)
        } catch {
            if !Task.isCancelled { errorMessage = error.localizedDescription }
        }
    }
}
