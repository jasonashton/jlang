import AVFoundation
import JlangReader
import SwiftUI

struct SettingsView: View {
    private static let speechSample = "Gdy słońce zaszło, ścieżkę oświetlił księżyc."
    @AppStorage(AppStorageKeys.dailyNewReviewLimit) private var dailyNewReviewLimit = 5
    @Binding var appearance: AppAppearance

    @Environment(LibraryModel.self) private var library
    @Environment(StudyModel.self) private var study
    @Environment(PolishSpeech.self) private var speech
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppStorageKeys.readingMode) private var readingMode = ReaderMode.sentence
    @AppStorage(AppStorageKeys.polishSpeechVoice) private var voiceIdentifier = ""
    @AppStorage(AppStorageKeys.polishVoiceProvider) private var voiceProvider = PolishVoiceProvider.apple
    @AppStorage(AppStorageKeys.polishSpeechSpeed) private var speechSpeed = SpeechSpeed.normal
    @State private var previewMode = ReaderMode.sentence
    private var preferences = ReaderPreferences()

    private var studyDayEndTime: Binding<Date> {
        // The picker represents a wall-clock time without a date or UTC offset.
        Binding(
            get: { Date(timeIntervalSinceReferenceDate: TimeInterval(study.studyDayEnd.minutesAfterMidnight * 60)) },
            set: { time in
                var clock = Calendar(identifier: .gregorian)
                clock.timeZone = .gmt
                let parts = clock.dateComponents([.hour, .minute], from: time)
                guard let hour = parts.hour, let minute = parts.minute,
                      let dayEnd = StudyDayEnd(minutesAfterMidnight: hour * 60 + minute) else { return }
                Task { await study.setStudyDayEnd(dayEnd) }
            }
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Display") {
                    Picker("Appearance", selection: $appearance) {
                        ForEach(AppAppearance.allCases, id: \.self) { choice in
                            Text(choice.rawValue).tag(choice)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("appAppearance")
                }
                .listRowBackground(Paper.surface)

                Section {
                    Picker("Daily study goal", selection: Binding(
                        get: { study.studyGoal }, set: { goal in Task { await study.setStudyGoal(goal, isLibrary: library.session == nil) } }
                    )) {
                        ForEach(StudyGoal.allCases, id: \.self) { goal in
                            Text("\(goal.rawValue) minutes").tag(goal)
                        }
                    }
                    .accessibilityIdentifier("dailyStudyGoal")

                    DatePicker("Study day ends", selection: studyDayEndTime, displayedComponents: .hourAndMinute)
                        .environment(\.timeZone, .gmt)
                        .accessibilityIdentifier("studyDayEnd")
                } header: {
                    Text("Streak")
                } footer: {
                    Text("Active reading and review time count toward your daily goal. Set a time after midnight to count late-night study toward the previous day. Saved activity keeps its original dates.")
                }
                .listRowBackground(Paper.surface)

                Section("Review") {
                    Stepper("New cards per study day · \(dailyNewReviewLimit)", value: $dailyNewReviewLimit, in: 0...50)
                }
                .listRowBackground(Paper.surface)

                Section("Reading") {
                    Picker("Book font", selection: preferences.$font) {
                        ForEach(BookFont.allCases, id: \.self) { choice in
                            Text(choice.rawValue).tag(choice)
                        }
                    }
                    .accessibilityIdentifier("bookFont")

                    Picker("Line spacing", selection: preferences.$lineSpacing) {
                        ForEach(BookLineSpacing.allCases, id: \.self) { choice in
                            Text(choice.rawValue).tag(choice)
                        }
                    }
                    .accessibilityIdentifier("bookLineSpacing")

                    Toggle("Highlight unknown words", isOn: preferences.$highlightsUnknownWords)
                        .accessibilityIdentifier("highlightUnknownWords")
                }
                .listRowBackground(Paper.surface)

                Section {
                    Picker("Voice provider", selection: $voiceProvider) {
                        ForEach(PolishVoiceProvider.allCases, id: \.self) { provider in
                            Text(provider.rawValue).tag(provider)
                        }
                    }
                    .accessibilityIdentifier("polishVoiceProvider")

                    if voiceProvider == .apple {
                        Picker("Apple voice", selection: $voiceIdentifier) {
                            Text("Automatic · best available").tag("")
                            ForEach(speech.voices, id: \.identifier) { voice in
                                Text(PolishSpeech.label(for: voice)).tag(voice.identifier)
                            }
                            if !voiceIdentifier.isEmpty && !speech.voices.contains(where: { $0.identifier == voiceIdentifier }) {
                                Text("Saved voice unavailable").tag(voiceIdentifier)
                            }
                        }
                        .accessibilityIdentifier("polishSpeechVoice")
                    }

                    Picker("Playback speed", selection: $speechSpeed) {
                        ForEach(SpeechSpeed.allCases, id: \.self) { speed in
                            Text(speed.rawValue).tag(speed)
                        }
                    }
                    .accessibilityIdentifier("polishSpeechSpeed")

                    SpeechPlaybackButton(
                        speech: speech,
                        target: .preview,
                        text: Self.speechSample,
                        title: "Preview voice",
                        showsTitle: true
                    )
                    .accessibilityIdentifier("previewPolishSpeech")

                    NavigationLink("ElevenLabs voice") {
                        ElevenLabsSettingsView(sample: Self.speechSample)
                    }
                    .accessibilityIdentifier("openElevenLabsPreview")
                } header: {
                    Text("Polish audio")
                } footer: {
                    if voiceProvider == .elevenLabs {
                        Text("Text you play is sent to ElevenLabs. Generating audio uses your account credits.")
                    } else {
                        Text("Automatic uses the highest quality available. Download more Polish voices in iPhone Settings → Accessibility → Read & Speak → Voices.")
                    }
                }
                .listRowBackground(Paper.surface)

                Section("Text size and preview") {
                    Picker("Preview mode", selection: $previewMode) {
                        ForEach([ReaderMode.sentence, .page, .chapter], id: \.self) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("settingsPreviewMode")

                    let size = preferences.textSize(for: previewMode)
                    Stepper(value: size, in: 14...56, step: 2) {
                        Text("Text size · \(size.wrappedValue) pt")
                            .monospacedDigit()
                    }
                    .accessibilityIdentifier("bookTextSize")

                    sample
                }
                .listRowBackground(Paper.surface)

                Section {
                    Button("Reset reading preferences") { preferences.reset() }
                }
                .listRowBackground(Paper.surface)

                Section("Data") {
                    NavigationLink("Backup & Restore") { BackupView() }
                    NavigationLink("Learning data") { LearningDataView() }
                    NavigationLink("Import from LingQ") { LingQImportView() }
                        .accessibilityIdentifier("importFromLingQ")
                }
                .listRowBackground(Paper.surface)
            }
            .paperForm()
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.tint(Paper.accent)
                }
            }
        }
        .onAppear { previewMode = readingMode.autoplaysSentence ? .sentence : readingMode }
        .task { speech.refreshVoices() }
        .onDisappear { library.telemetry.settings(study) }
        .onChange(of: voiceIdentifier) { _, _ in speech.stop(.preview) }
        .onChange(of: voiceProvider) { _, _ in speech.stop() }
        .onChange(of: speechSpeed) { _, _ in speech.stop(.preview) }
    }

    private var sample: some View {
        let typography = preferences.typography(for: previewMode)
        let sample = previewMode == .sentence
            ? "Gdy słońce zaszło, ścieżkę oświetlił księżyc."
            : "Gdy słońce zaszło, ścieżkę oświetlił księżyc. Wiatr poruszył liśćmi, a las powoli ucichł."
        return Text(sample)
            .font(Font(typography.font.uiFont(size: typography.size)))
            .lineSpacing(typography.lineSpacing)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("readingSample")
    }
}
