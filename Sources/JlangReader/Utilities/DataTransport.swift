import Foundation

/// Abstraction over `URLSession` so network clients can be unit tested without live requests.
public protocol DataTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
    func download(from url: URL) async throws -> (URL, URLResponse)
}

extension URLSession: DataTransport {
    public func download(from url: URL) async throws -> (URL, URLResponse) {
        try await download(from: url, delegate: nil)
    }
}
