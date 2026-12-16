import SwiftUI

private struct ErrorAlertModifier: ViewModifier {
    let title: String
    @Binding var message: String?

    func body(content: Content) -> some View {
        content.alert(title, isPresented: Binding(
            get: { message != nil },
            set: { if !$0 { message = nil } }
        )) {
            Button("OK", role: .cancel) { message = nil }
        } message: {
            Text(message ?? "")
        }
    }
}

extension View {
    func errorAlert(_ title: String, message: Binding<String?>) -> some View {
        modifier(ErrorAlertModifier(title: title, message: message))
    }
}
