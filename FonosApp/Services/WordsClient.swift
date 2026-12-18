import Foundation

/// Fetches the user's vocabulary from their words server: HTTP Basic auth,
/// `text/plain`, one name per line, ranked most-likely-misheard first.
struct WordsClient: Sendable {

    enum Failure: Error, Equatable {
        case unauthorized            // 401
        case offline                 // no connection, timeout, DNS, TLS...
        case badURL                  // not an http(s) URL
        case badResponse(Int)        // any other status
    }

    var session: URLSession = .shared
    var timeout: TimeInterval = 10

    func fetch(url: String, username: String, password: String) async throws -> [String] {
        guard let endpoint = URL(string: url.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = endpoint.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              endpoint.host?.isEmpty == false else { throw Failure.badURL }

        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: timeout)
        let token = Data("\(username):\(password)".utf8).base64EncodedString()
        request.setValue("Basic \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("text/plain", forHTTPHeaderField: "Accept")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is URLError {
            throw Failure.offline
        }
        guard let http = response as? HTTPURLResponse else { throw Failure.badResponse(0) }
        switch http.statusCode {
        case 200..<300: return Self.parse(String(decoding: data, as: UTF8.self))
        case 401: throw Failure.unauthorized
        default: throw Failure.badResponse(http.statusCode)
        }
    }

    /// One name per line: trimmed, blanks and repeats dropped, order kept
    /// (the server ranks them and the STT prompt keeps terms from the front).
    static func parse(_ text: String) -> [String] {
        var seen: Set<String> = []
        return text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}
