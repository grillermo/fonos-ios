// The words server client: sends HTTP Basic credentials, maps 401 and
// network errors to typed failures, and parses one name per line in order.
//
// Run: xcodebuild test -scheme FonosApp -only-testing:FonosAppTests/WordsClientTests

import Testing
import Foundation
@testable import FonosApp

/// Answers every request from `handler`. The handler is global, so every suite that
/// sets it lives under `WordsServerTests`, which runs its nested suites one at a time.
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (Int, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (status, body) = try Self.handler!(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status,
                                           httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
    override func stopLoading() {}
}

func stubbedSession() -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [StubURLProtocol.self]
    return URLSession(configuration: config)
}

/// Parent of every suite that uses `StubURLProtocol`. `.serialized` applies to nested
/// suites too, so they never overwrite each other's handler. Filter with
/// `-only-testing:FonosAppTests/WordsServerTests`.
@Suite("Words server", .serialized)
struct WordsServerTests {}

extension WordsServerTests {
    @Suite("Words client")
    struct WordsClientTests {
        private let url = "https://example.test/words"

        @Test("parse trims, drops blanks and repeats, keeps the served order")
        func parse() {
            #expect(WordsClient.parse(" yosubee\n\nvvterm \r\nyosubee\ngrillermo\n")
                    == ["yosubee", "vvterm", "grillermo"])
            #expect(WordsClient.parse("").isEmpty)
        }

        @Test("sends Basic credentials and returns the names in order")
        func fetchesWithBasicAuth() async throws {
            var seenAuth: String?
            StubURLProtocol.handler = { request in
                seenAuth = request.value(forHTTPHeaderField: "Authorization")
                return (200, Data("yosubee\nvvterm\n".utf8))
            }
            let words = try await WordsClient(session: stubbedSession())
                .fetch(url: url, username: "words", password: "s3cret")
            #expect(words == ["yosubee", "vvterm"])
            #expect(seenAuth == "Basic " + Data("words:s3cret".utf8).base64EncodedString())
        }

        @Test("401 is unauthorized")
        func unauthorized() async {
            StubURLProtocol.handler = { _ in (401, Data()) }
            await #expect(throws: WordsClient.Failure.unauthorized) {
                try await WordsClient(session: stubbedSession())
                    .fetch(url: url, username: "u", password: "p")
            }
        }

        @Test("a network error is offline")
        func offline() async {
            StubURLProtocol.handler = { _ in throw URLError(.notConnectedToInternet) }
            await #expect(throws: WordsClient.Failure.offline) {
                try await WordsClient(session: stubbedSession())
                    .fetch(url: url, username: "u", password: "p")
            }
        }

        @Test("other statuses and non-http URLs are rejected")
        func badResponses() async {
            StubURLProtocol.handler = { _ in (502, Data()) }
            await #expect(throws: WordsClient.Failure.badResponse(502)) {
                try await WordsClient(session: stubbedSession())
                    .fetch(url: url, username: "u", password: "p")
            }
            await #expect(throws: WordsClient.Failure.badURL) {
                try await WordsClient(session: stubbedSession())
                    .fetch(url: "file:///etc/passwd", username: "u", password: "p")
            }
        }
    }
}
