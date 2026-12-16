import Foundation

/// Errors surfaced by ElevenLabs Polish speech synthesis.
public enum ElevenLabsError: LocalizedError, Equatable, Sendable {
    case missingKey
    case invalidKey
    case keychain
    case invalidVoice
    case voiceUnavailable
    case planUnavailable
    case quota
    case paymentRequired(String?)
    case invalidAudio
    case service(Int)

    public var errorDescription: String? {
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

/// Stateless HTTP client for ElevenLabs Polish text-to-speech synthesis.
public enum ElevenLabsClient {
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

    private static let defaultSession = URLSession(configuration: .ephemeral, delegate: DirectConnection(), delegateQueue: nil)

    /// Returns `true` when `voiceID` contains only ASCII letters, digits, hyphens, or underscores.
    public static func isValidVoiceID(_ voiceID: String) -> Bool {
        !voiceID.isEmpty && voiceID.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    /// Returns `true` when `key` is a non-empty single-line printable ASCII string.
    public static func isValidAPIKey(_ key: String) -> Bool {
        !key.isEmpty && key.utf8.allSatisfy { (33...126).contains($0) }
    }

    /// Synthesizes Polish speech audio (MP3) for `text` using the given ElevenLabs voice and API key.
    public static func synthesize(
        text: String, voiceID: String, apiKey: String,
        transport: (any DataTransport)? = nil
    ) async throws -> Data {
        guard isValidAPIKey(apiKey) else { throw ElevenLabsError.invalidKey }
        let transport = transport ?? defaultSession
        guard isValidVoiceID(voiceID),
              let url = URL(string: "https://api.elevenlabs.io/v1/text-to-speech/\(voiceID)?output_format=mp3_44100_128") else {
            throw ElevenLabsError.invalidVoice
        }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "xi-api-key")
        request.httpBody = try JSONEncoder().encode(RequestBody(text: text))
        let (data, response) = try await transport.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ElevenLabsError.invalidAudio }
        guard http.statusCode == 200 else {
            throw responseError(http.statusCode, data: data, apiKey: apiKey)
        }
        guard !data.isEmpty, http.mimeType?.hasPrefix("audio/") == true else {
            throw ElevenLabsError.invalidAudio
        }
        return data
    }

    /// Maps a non-200 ElevenLabs HTTP response to a user-facing `ElevenLabsError`, redacting `apiKey`.
    public static func responseError(_ status: Int, data: Data, apiKey: String) -> ElevenLabsError {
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
