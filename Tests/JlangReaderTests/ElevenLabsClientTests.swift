import Foundation
@testable import JlangReader
import XCTest

final class ElevenLabsClientTests: XCTestCase {
    func testVoiceIDAndAPIKeyValidation() {
        XCTAssertTrue(ElevenLabsClient.isValidVoiceID("voice_123-ABC"))
        XCTAssertFalse(ElevenLabsClient.isValidVoiceID(""))
        XCTAssertFalse(ElevenLabsClient.isValidVoiceID("../admin"))
        XCTAssertFalse(ElevenLabsClient.isValidVoiceID("voice id"))

        XCTAssertTrue(ElevenLabsClient.isValidAPIKey("sk_test_12345"))
        XCTAssertFalse(ElevenLabsClient.isValidAPIKey(""))
        XCTAssertFalse(ElevenLabsClient.isValidAPIKey("sk_key\nsecondline"))
        XCTAssertFalse(ElevenLabsClient.isValidAPIKey("sk key with spaces"))
    }

    func testSynthesizeSendsExpectedHeadersAndReturnsAudio() async throws {
        let audio = Data([0xFF, 0xFB, 0x90, 0x00])
        let transport = MockDataTransport(data: { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "xi-api-key"), "secret-key")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            let url = try XCTUnwrap(request.url)
            XCTAssertTrue(url.absoluteString.contains("/v1/text-to-speech/voice_1?"))
            let body = try XCTUnwrap(request.httpBody)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: String])
            XCTAssertEqual(json["text"], "Cześć")
            XCTAssertEqual(json["language_code"], "pl")
            return (audio, MockDataTransport.httpResponse(url: url, statusCode: 200, mimeType: "audio/mpeg"))
        })

        let data = try await ElevenLabsClient.synthesize(
            text: "Cześć", voiceID: "voice_1", apiKey: "secret-key", transport: transport
        )
        XCTAssertEqual(data, audio)
    }

    func testSynthesizeRejectsNonAudioEmptyBodyAndInvalidKey() async {
        let htmlTransport = MockDataTransport(data: { request in
            let url = try XCTUnwrap(request.url)
            return (Data("not audio".utf8), MockDataTransport.httpResponse(url: url, statusCode: 200, mimeType: "text/html"))
        })
        do {
            _ = try await ElevenLabsClient.synthesize(
                text: "Cześć", voiceID: "voice_1", apiKey: "key", transport: htmlTransport
            )
            XCTFail("Expected invalidAudio for HTML")
        } catch let error as ElevenLabsError {
            XCTAssertEqual(error, .invalidAudio)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let emptyAudioTransport = MockDataTransport(data: { request in
            let url = try XCTUnwrap(request.url)
            return (Data(), MockDataTransport.httpResponse(url: url, statusCode: 200, mimeType: "audio/mpeg"))
        })
        do {
            _ = try await ElevenLabsClient.synthesize(
                text: "Cześć", voiceID: "voice_1", apiKey: "key", transport: emptyAudioTransport
            )
            XCTFail("Expected invalidAudio for empty body")
        } catch let error as ElevenLabsError {
            XCTAssertEqual(error, .invalidAudio)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        do {
            _ = try await ElevenLabsClient.synthesize(
                text: "Cześć", voiceID: "voice_1", apiKey: "bad\nkey", transport: emptyAudioTransport
            )
            XCTFail("Expected invalidKey")
        } catch let error as ElevenLabsError {
            XCTAssertEqual(error, .invalidKey)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testResponseErrorMappingAndAPIKeyRedaction() {
        let secret = "sk_super_secret_123"
        XCTAssertEqual(
            ElevenLabsClient.responseError(401, data: Data(#"{"detail":{"status":"quota_exceeded"}}"#.utf8), apiKey: secret),
            .quota
        )
        XCTAssertEqual(
            ElevenLabsClient.responseError(404, data: Data(#"{"detail":{"code":"voice_not_found"}}"#.utf8), apiKey: secret),
            .voiceUnavailable
        )
        XCTAssertEqual(
            ElevenLabsClient.responseError(403, data: Data(#"{"detail":{"code":"subscription_required"}}"#.utf8), apiKey: secret),
            .planUnavailable
        )
        XCTAssertEqual(
            ElevenLabsClient.responseError(429, data: Data(), apiKey: secret),
            .service(429)
        )
        let payment = ElevenLabsClient.responseError(
            402,
            data: Data(#"{"detail":{"message":"Key sk_super_secret_123 has no credits"}}"#.utf8),
            apiKey: secret
        )
        XCTAssertEqual(payment, .paymentRequired("Key [redacted] has no credits"))
    }
}
