import AVFoundation
import JlangReader
import Security
import SwiftUI

struct ElevenLabsSettingsView: View {
    let sample: String

    @Environment(PolishSpeech.self) private var speech
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AppStorageKeys.elevenLabsVoiceID) private var voiceID = ""
    @AppStorage(AppStorageKeys.polishVoiceProvider) private var voiceProvider = PolishVoiceProvider.apple
    @State private var keyDraft = ""
    @State private var hasKey = false
    @State private var keyError: String?

    var body: some View {
        Form {
            Section("ElevenLabs account") {
                SecureField(hasKey ? "Replace API key" : "API key", text: $keyDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Save API key") { updateKey() }
                    .disabled(keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if hasKey {
                    Button("Remove API key", role: .destructive) { updateKey(remove: true) }
                }
                TextField("Voice ID", text: $voiceID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            .listRowBackground(Paper.surface)

            Section {
                Text(sample).font(.system(.body, design: .serif))
                SpeechPlaybackButton(speech: speech, target: .applePreview, text: sample,
                                     title: "Play Apple sample", showsTitle: true)
                SpeechPlaybackButton(speech: speech, target: .elevenLabsPreview, text: sample,
                                     title: "Play ElevenLabs sample", showsTitle: true)
                .disabled(!hasKey || voiceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if let error = keyError {
                    Text(error).font(.footnote).foregroundStyle(Paper.secondary)
                }
            } header: {
                Text("Compare voices")
            } footer: {
                Text("The preview sends this sample to ElevenLabs and uses your account credits. Find the voice ID under My Voices.")
            }
            .listRowBackground(Paper.surface)
        }
        .paperForm()
        .navigationTitle("ElevenLabs voice")
        .navigationBarTitleDisplayMode(.inline)
        .task { readKeyStatus() }
        .onChange(of: voiceID) { _, _ in speech.stop(.elevenLabsPreview) }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { speech.stop(.elevenLabsPreview) }
        }
    }

    private func readKeyStatus() {
        do {
            hasKey = try ElevenLabsKeychain.read() != nil
            keyError = nil
        } catch {
            keyError = error.localizedDescription
        }
    }

    private func updateKey(remove: Bool = false) {
        do {
            if remove {
                try ElevenLabsKeychain.remove()
                voiceProvider = .apple
            } else {
                try ElevenLabsKeychain.save(keyDraft.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            speech.resetElevenLabsAudio()
            keyDraft = ""
            readKeyStatus()
        } catch {
            keyError = error.localizedDescription
        }
    }
}

@MainActor
final class ElevenLabsPlayback: NSObject, AVAudioPlayerDelegate {
    static var hasCredentials: Bool { (try? ElevenLabsKeychain.read()) != nil }

    private var request: Task<Void, Never>?
    private var player: AVAudioPlayer?
    var position: (seconds: Double, duration: Double)? {
        player.map { ($0.currentTime, $0.duration) }
    }
    private var isPaused = false
    private var ownsAudioSession = false
    private var completion: ((Result<Void, Error>) -> Void)?
    private let cache: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        cache.totalCostLimit = 16 * 1024 * 1024
        cache.countLimit = 64
        return cache
    }()

    func play(
        text: String, speed: SpeechSpeed, onReady: @escaping (Bool) -> Void,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        stop()
        self.completion = completion
        let voiceID = (UserDefaults.standard.string(forKey: AppStorageKeys.elevenLabsVoiceID) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cacheKey = "\(voiceID)\n\(text)" as NSString
        request = Task {
            do {
                let data: Data
                if let cached = cache.object(forKey: cacheKey) {
                    data = cached as Data
                } else {
                    guard let key = try ElevenLabsKeychain.read() else { throw ElevenLabsError.missingKey }
                    data = try await ElevenLabsClient.synthesize(text: text, voiceID: voiceID, apiKey: key)
                }
                try Task.checkCancellation()
                let player = try AVAudioPlayer(data: data)
                player.delegate = self
                player.enableRate = true
                player.rate = speed.multiplier
                self.player = player
                cache.setObject(data as NSData, forKey: cacheKey, cost: data.count)
                request = nil
                if !isPaused { try startAudio(player) }
                onReady(!isPaused)
            } catch {
                guard !Task.isCancelled else { return }
                finish(.failure(error))
            }
        }
    }

    func pause() {
        isPaused = true
        player?.pause()
    }

    func resume() {
        isPaused = false
        guard let player else { return }
        do { try startAudio(player) }
        catch { finish(.failure(error)) }
    }

    func stop() {
        request?.cancel()
        request = nil
        completion = nil
        isPaused = false
        player?.stop()
        player = nil
        if ownsAudioSession {
            ownsAudioSession = false
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    func clearCache() {
        cache.removeAllObjects()
    }

    private func startAudio(_ player: AVAudioPlayer) throws {
        if !ownsAudioSession {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, options: .mixWithOthers)
            try session.setActive(true)
            ownsAudioSession = true
        }
        guard player.play() else { throw ElevenLabsError.invalidAudio }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let finishedPlayer = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            guard let self, let player = self.player, ObjectIdentifier(player) == finishedPlayer else { return }
            finish(flag ? .success(()) : .failure(ElevenLabsError.invalidAudio))
        }
    }

    private func finish(_ result: Result<Void, Error>) {
        let callback = completion
        request = nil
        stop()
        callback?(result)
    }
}

private enum ElevenLabsKeychain {
    private static var item: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.jasonashton.jlang.elevenlabs",
         kSecAttrAccount as String: "personal-preview"]
    }

    static func read() throws -> String? {
        var query = item
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data, let key = String(data: data, encoding: .utf8) else {
            throw ElevenLabsError.keychain
        }
        return key
    }

    static func save(_ key: String) throws {
        guard ElevenLabsClient.isValidAPIKey(key) else {
            throw ElevenLabsError.invalidKey
        }
        let attributes: [String: Any] = [
            kSecValueData as String: Data(key.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let updated = SecItemUpdate(item as CFDictionary, attributes as CFDictionary)
        if updated == errSecItemNotFound {
            let query = item.merging(attributes) { _, new in new }
            guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else { throw ElevenLabsError.keychain }
        } else if updated != errSecSuccess {
            throw ElevenLabsError.keychain
        }
    }

    static func remove() throws {
        let status = SecItemDelete(item as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw ElevenLabsError.keychain }
    }
}
