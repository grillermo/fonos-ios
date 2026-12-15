import Foundation

/// Turns an article URL into the key that finds its note: URLs that differ
/// only in the case of scheme or host, a trailing slash (or a missing root
/// path) or a fragment point
/// at the same article.
enum ArticleURLNormalizer {
    static func normalize(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard var components = URLComponents(string: trimmed) else { return trimmed }
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        components.fragment = nil
        // Edit the encoded path: writing the decoded one back would re-encode it.
        if components.percentEncodedPath.count > 1, components.percentEncodedPath.hasSuffix("/") {
            components.percentEncodedPath.removeLast()
        } else if components.host?.isEmpty == false, components.percentEncodedPath.isEmpty {
            components.percentEncodedPath = "/"
        }
        return components.string ?? trimmed
    }
}
