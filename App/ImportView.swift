import SwiftUI
import UniformTypeIdentifiers

struct ImportView: View {
    let importBook: (URL) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var showsFiles = false
    @State private var isImporting = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 17) {
                    Image(systemName: "book.pages")
                        .font(.system(size: 32, weight: .light))
                        .foregroundStyle(Paper.accent)
                        .accessibilityHidden(true)
                    Text("Add a book")
                        .font(.system(.largeTitle, design: .serif))
                        .accessibilityAddTraits(.isHeader)
                    Text("Choose an EPUB from Files. The book will be available offline.")
                        .font(.body)
                        .foregroundStyle(Paper.secondary)

                    if isImporting {
                        ProgressView("Importing book…")
                            .tint(Paper.accent)
                    } else {
                        Button {
                            errorMessage = nil
                            showsFiles = true
                        } label: {
                            Label("Choose EPUB", systemImage: "folder")
                                .font(.subheadline.weight(.semibold))
                                .padding(.vertical, 12)
                                .padding(.horizontal, 16)
                                .foregroundStyle(Paper.accentInk)
                                .background(Paper.accent, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("chooseEPUB")
                    }

                    if let errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.circle")
                            .font(.subheadline)
                            .foregroundStyle(Paper.ink)
                            .accessibilityIdentifier("importError")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)
            }
            .background(Paper.background)
            .foregroundStyle(Paper.ink)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(isImporting)
                }
            }
        }
        .tint(Paper.accent)
        .interactiveDismissDisabled(isImporting)
        .fileImporter(isPresented: $showsFiles, allowedContentTypes: [.epub]) { result in
            switch result {
            case .success(let url):
                isImporting = true
                Task {
                    defer { isImporting = false }
                    do {
                        try await importBook(url)
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }
    }
}
