import JlangReader
import SwiftUI

struct WolneLekturyFilterView: View {
    let catalog: WolneLekturyCatalog
    @Binding var filters: WolneLekturyFilters
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    picker("Gatunek (Genre)", values: catalog.genres, selection: $filters.genre)
                    picker("Epoka (Literary period)", values: catalog.epochs, selection: $filters.epoch)
                    picker("Rodzaj (Literary form)", values: catalog.kinds, selection: $filters.kind)
                    Toggle("Ma audiobook (Has audiobook)", isOn: $filters.hasAudio)
                }
                .listRowBackground(Paper.surface)
                Section {
                    Picker("Trudność (Difficulty)", selection: $filters.difficulty) {
                        Text("Dowolna (Any)").tag(nil as WolneLekturyDifficulty?)
                        ForEach(WolneLekturyDifficulty.allCases, id: \.self) { level in
                            Text(WolneLekturyLabels.difficulty(level)).tag(Optional(level))
                        }
                    }
                    .pickerStyle(.navigationLink)
                } footer: {
                    Text("Difficulty is estimated from genre, literary form, and period.")
                }
                .listRowBackground(Paper.surface)
            }
            .paperForm()
            .navigationTitle("Filters")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Reset") { filters = .init() }
                        .disabled(filters.count == 0)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(Paper.accent)
    }

    private func picker(_ title: String, values: [String], selection: Binding<String?>) -> some View {
        Picker(title, selection: selection) {
            Text("Dowolne (Any)").tag(nil as String?)
            ForEach(values, id: \.self) { Text(WolneLekturyLabels.metadata($0)).tag(Optional($0)) }
        }
        .pickerStyle(.navigationLink)
    }
}
