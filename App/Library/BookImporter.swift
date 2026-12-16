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
                        .paperCard(padding: 24)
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
            .errorAlert("Couldn’t import book", message: $errorMessage)
    }
}
