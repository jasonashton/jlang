import SwiftUI
import UniformTypeIdentifiers

struct BookImporter: ViewModifier {
    @Binding var isPresented: Bool
    let importBook: (URL) async throws -> Void

    @State private var isImporting = false
    @State private var errorMessage: String?

    func body(content: Content) -> some View {
        content
            .disabled(isImporting)
            .overlay {
                if isImporting {
                    ProgressView("Importing book…")
                        .padding(24)
                        .background(Paper.surface, in: RoundedRectangle(cornerRadius: 14))
                }
            }
            .fileImporter(isPresented: $isPresented, allowedContentTypes: [.epub]) { result in
                isImporting = true
                Task {
                    defer { isImporting = false }
                    do {
                        try await importBook(result.get())
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
            }
            .alert("Couldn’t import book", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
    }
}
