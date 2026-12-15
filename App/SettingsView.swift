import AVFoundation
import SwiftUI
import JlangReader

enum AppAppearance: String, CaseIterable {
    case system = "System"
    case light = "Light"
    case dark = "Dark"

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

enum ReaderMode: String, CaseIterable {
    case sentence = "Sentence"
    case listenAndRead = "Listen & Read"
    case listen = "Listen & Reveal"
    case page = "Page"
    case chapter = "Chapter"

    var autoplaysSentence: Bool { self == .listenAndRead || self == .listen }
}

enum BookFont: String, CaseIterable {
    case systemSerif = "System Serif"
    case georgia = "Georgia"
    case palatino = "Palatino"
    case systemSans = "System Sans"
    case systemRounded = "System Rounded"

    func uiFont(size: CGFloat) -> UIFont {
        let system = UIFont.systemFont(ofSize: size)
        var serif: UIFont {
            system.fontDescriptor.withDesign(.serif).map { UIFont(descriptor: $0, size: size) } ?? system
        }
        switch self {
        case .systemSerif:
            return serif
        case .georgia:
            return UIFont(name: "Georgia", size: size) ?? serif
        case .palatino:
            return UIFont(name: "Palatino-Roman", size: size) ?? serif
        case .systemSans:
            return system
        case .systemRounded:
            return system.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: size) } ?? system
        }
    }
}

enum BookLineSpacing: String, CaseIterable {
    case compact = "Compact"
    case standard = "Standard"
    case relaxed = "Relaxed"

    var adjustment: CGFloat {
        switch self {
        case .compact: -3
        case .standard: 0
        case .relaxed: 5
        }
    }
}

struct ReaderPreferences: DynamicProperty {
    private static let defaultSentenceSize = 32
    private static let defaultPageSize = 22
    private static let defaultChapterSize = 20

    @AppStorage("bookFont") var font = BookFont.systemSerif
    @AppStorage("bookLineSpacing") var lineSpacing = BookLineSpacing.standard
    @AppStorage("highlightUnknownWords") var highlightsUnknownWords = true
    @AppStorage("sentenceTextSize") private var sentenceSize = Self.defaultSentenceSize
    @AppStorage("pageTextSize") private var pageSize = Self.defaultPageSize
    @AppStorage("chapterTextSize") private var chapterSize = Self.defaultChapterSize

    @ScaledMetric(relativeTo: .title) private var sentenceScale: CGFloat = 1
    @ScaledMetric(relativeTo: .body) private var pageScale: CGFloat = 1
    @ScaledMetric(relativeTo: .title3) private var chapterScale: CGFloat = 1

    func textSize(for mode: ReaderMode) -> Binding<Int> {
        switch mode {
        case .sentence, .listenAndRead, .listen: $sentenceSize
        case .page: $pageSize
        case .chapter: $chapterSize
        }
    }

    func typography(for mode: ReaderMode) -> ReaderTypography {
        let scale: CGFloat
        let spacing: CGFloat
        switch mode {
        case .sentence, .listenAndRead, .listen:
            scale = sentenceScale
            spacing = 7
        case .page:
            scale = pageScale
            spacing = 5
        case .chapter:
            scale = chapterScale
            spacing = 5
        }
        return ReaderTypography(size: CGFloat(textSize(for: mode).wrappedValue) * scale,
                                lineSpacing: spacing + lineSpacing.adjustment, font: font)
    }

    func reset() {
        font = .systemSerif
        lineSpacing = .standard
        highlightsUnknownWords = true
        sentenceSize = Self.defaultSentenceSize
        pageSize = Self.defaultPageSize
        chapterSize = Self.defaultChapterSize
    }
}

struct SettingsView: View {
    private static let speechSample = "Gdy słońce zaszło, ścieżkę oświetlił księżyc."
    @AppStorage("dailyNewReviewLimit") private var dailyNewReviewLimit = 5
    @Binding var appearance: AppAppearance
    let model: ReaderModel

    @Environment(\.dismiss) private var dismiss
    @AppStorage("readingMode") private var readingMode = ReaderMode.sentence
    @AppStorage(PolishSpeech.voiceKey) private var voiceIdentifier = ""
    @AppStorage(PolishSpeech.providerKey) private var voiceProvider = PolishVoiceProvider.apple
    @AppStorage(PolishSpeech.speedKey) private var speechSpeed = SpeechSpeed.normal
    @State private var previewMode = ReaderMode.sentence
    private var preferences = ReaderPreferences()

    private var studyDayEndTime: Binding<Date> {
        // The picker represents a wall-clock time without a date or UTC offset.
        Binding(
            get: { Date(timeIntervalSinceReferenceDate: TimeInterval(model.studyDayEnd.minutesAfterMidnight * 60)) },
            set: { time in
                var clock = Calendar(identifier: .gregorian)
                clock.timeZone = .gmt
                let parts = clock.dateComponents([.hour, .minute], from: time)
                guard let hour = parts.hour, let minute = parts.minute,
                      let dayEnd = StudyDayEnd(minutesAfterMidnight: hour * 60 + minute) else { return }
                Task { await model.setStudyDayEnd(dayEnd) }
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
                        get: { model.studyGoal }, set: { goal in Task { await model.setStudyGoal(goal) } }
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
                            ForEach(model.speech.voices, id: \.identifier) { voice in
                                Text(PolishSpeech.label(for: voice)).tag(voice.identifier)
                            }
                            if !voiceIdentifier.isEmpty && !model.speech.voices.contains(where: { $0.identifier == voiceIdentifier }) {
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
                        speech: model.speech,
                        target: .preview,
                        text: Self.speechSample,
                        title: "Preview voice",
                        showsTitle: true
                    )
                    .accessibilityIdentifier("previewPolishSpeech")

                    NavigationLink("ElevenLabs preview") {
                        ElevenLabsPreviewView(speech: model.speech, sample: Self.speechSample)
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
                    NavigationLink("Import from LingQ") { LingQImportView(model: model) }
                        .accessibilityIdentifier("importFromLingQ")
                }
                .listRowBackground(Paper.surface)
            }
            .scrollContentBackground(.hidden)
            .background(Paper.background)
            .foregroundStyle(Paper.ink)
            .tint(Paper.accent)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.tint(Paper.accent)
                }
            }
        }
        .onAppear { previewMode = readingMode.autoplaysSentence ? .sentence : readingMode }
        .task { model.speech.refreshVoices() }
        .onChange(of: voiceIdentifier) { _, _ in model.speech.stop(.preview) }
        .onChange(of: voiceProvider) { _, _ in model.speech.stop() }
        .onChange(of: speechSpeed) { _, _ in model.speech.stop(.preview) }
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
