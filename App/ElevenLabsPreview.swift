import AVFoundation
import Security
import SwiftUI

struct ElevenLabsPreviewView: View {
    let speech: PolishSpeech
    let sample: String

    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(ElevenLabsPlayback.voiceIDKey) private var voiceID = ""
    @AppStorage(PolishSpeech.providerKey) private var voiceProvider = PolishVoiceProvider.apple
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
        .scrollContentBackground(.hidden)
        .background(Paper.background)
        .navigationTitle("ElevenLabs preview")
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
    static let voiceIDKey = "elevenLabsPreviewVoiceID"

    private var request: Task<Void, Never>?
    private var player: AVAudioPlayer?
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
        text: String, speed: SpeechSpeed, onReady: @escaping () -> Void,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        stop()
        self.completion = completion
        let voiceID = (UserDefaults.standard.string(forKey: Self.voiceIDKey) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cacheKey = "\(voiceID)\n\(text)" as NSString
        request = Task {
            do {
                let data: Data
                if let cached = cache.object(forKey: cacheKey) {
                    data = cached as Data
                } else {
                    guard let key = try ElevenLabsKeychain.read() else { throw ElevenLabsPreviewError.missingKey }
                    data = try await ElevenLabsSpeech.sample(text: text, voiceID: voiceID, apiKey: key)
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
                onReady()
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
        guard player.play() else { throw ElevenLabsPreviewError.invalidAudio }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let finishedPlayer = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            guard let self, let player = self.player, ObjectIdentifier(player) == finishedPlayer else { return }
            finish(flag ? .success(()) : .failure(ElevenLabsPreviewError.invalidAudio))
        }
    }

    private func finish(_ result: Result<Void, Error>) {
        let callback = completion
        request = nil
        stop()
        callback?(result)
    }
}

private enum ElevenLabsSpeech {
    private struct RequestBody: Encodable {
        let text: String
        let model_id = "eleven_flash_v2_5"
        let language_code = "pl"
    }

    private struct APIError: Decodable {
        struct Detail: Decodable {
            let code: String?
            let status: String?
            let message: String?
        }
        let detail: Detail
    }

    private final class DirectConnection: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    private static let session = URLSession(configuration: .ephemeral, delegate: DirectConnection(), delegateQueue: nil)

    static func sample(text: String, voiceID: String, apiKey: String) async throws -> Data {
        guard !voiceID.isEmpty, voiceID.utf8.allSatisfy({
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }), let url = URL(string: "https://api.elevenlabs.io/v1/text-to-speech/\(voiceID)?output_format=mp3_44100_128") else {
            throw ElevenLabsPreviewError.invalidVoice
        }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "xi-api-key")
        request.httpBody = try JSONEncoder().encode(RequestBody(text: text))
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ElevenLabsPreviewError.invalidAudio }
        guard http.statusCode == 200 else {
            throw responseError(http.statusCode, data: data, apiKey: apiKey)
        }
        guard !data.isEmpty, http.mimeType?.hasPrefix("audio/") == true else {
            throw ElevenLabsPreviewError.invalidAudio
        }
        return data
    }

    static func responseError(_ status: Int, data: Data, apiKey: String) -> ElevenLabsPreviewError {
        let detail = (try? JSONDecoder().decode(APIError.self, from: data))?.detail
        switch detail?.code ?? detail?.status {
        case "quota_exceeded", "insufficient_credits":
            return .quota
        case "invalid_voice_id", "voice_not_found", "voice_access_denied", "paid_plan_required":
            return .voiceUnavailable
        case "subscription_required", "feature_not_available", "model_access_denied":
            return .planUnavailable
        default:
            guard status == 402 else { return .service(status) }
            let message = detail?.message?
                .replacingOccurrences(of: apiKey, with: "[redacted]")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return .paymentRequired(message.flatMap { $0.isEmpty ? nil : String($0.prefix(400)) })
        }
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
            throw ElevenLabsPreviewError.keychain
        }
        return key
    }

    static func save(_ key: String) throws {
        guard !key.isEmpty, key.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw ElevenLabsPreviewError.invalidKey
        }
        let attributes: [String: Any] = [
            kSecValueData as String: Data(key.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let updated = SecItemUpdate(item as CFDictionary, attributes as CFDictionary)
        if updated == errSecItemNotFound {
            let query = item.merging(attributes) { _, new in new }
            guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else { throw ElevenLabsPreviewError.keychain }
        } else if updated != errSecSuccess {
            throw ElevenLabsPreviewError.keychain
        }
    }

    static func remove() throws {
        let status = SecItemDelete(item as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw ElevenLabsPreviewError.keychain }
    }
}

private enum ElevenLabsPreviewError: LocalizedError {
    case missingKey, invalidKey, keychain, invalidVoice, voiceUnavailable, planUnavailable
    case quota, paymentRequired(String?), invalidAudio, service(Int)

    var errorDescription: String? {
        switch self {
        case .missingKey: "Save your ElevenLabs API key first."
        case .invalidKey: "Copy the API key again and paste it as a single line."
        case .keychain: "jlang couldn’t access the API key in Keychain."
        case .invalidVoice: "Copy a voice ID from ElevenLabs My Voices and try again."
        case .voiceUnavailable: "This voice may be unavailable on your ElevenLabs plan. Try another voice from My Voices."
        case .planUnavailable: "Your ElevenLabs plan doesn’t include this voice or model. Check voice access in My Voices."
        case .quota: "Your ElevenLabs account or API key has reached its credit limit."
        case .paymentRequired(let detail):
            detail ?? "ElevenLabs requires payment for this request. Check your remaining credits, API key limit, and voice access."
        case .invalidAudio: "ElevenLabs didn’t return playable audio."
        case .service(401), .service(403): "ElevenLabs denied this request. Check the key and its Text to Speech permission."
        case .service(429): "ElevenLabs is receiving too many requests. Try again in a moment."
        case .service(let status): "ElevenLabs returned HTTP \(status)."
        }
    }
}
