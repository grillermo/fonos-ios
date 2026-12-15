// One note per article: URLs that point at the same page must produce the
// same key, so the note is found again.
//
// Run: xcodebuild test -scheme FonosApp -only-testing:FonosAppTests/ArticleURLNormalizerTests

import Testing
@testable import FonosApp

struct ArticleURLNormalizerTests {
    @Test("a trailing slash on the path is dropped")
    func trailingSlash() {
        #expect(ArticleURLNormalizer.normalize("https://example.com/post/") == "https://example.com/post")
    }

    @Test("the root path keeps its slash")
    func rootSlash() {
        #expect(ArticleURLNormalizer.normalize("https://example.com/") == "https://example.com/")
    }

    @Test("scheme and host are lowercased, the path is not")
    func lowercasesSchemeAndHost() {
        #expect(ArticleURLNormalizer.normalize("HTTPS://Example.COM/Post") == "https://example.com/Post")
    }

    @Test("the fragment is dropped")
    func dropsFragment() {
        #expect(ArticleURLNormalizer.normalize("https://example.com/post#comments") == "https://example.com/post")
    }

    @Test("the query is kept")
    func keepsQuery() {
        #expect(ArticleURLNormalizer.normalize("https://example.com/post/?id=4&p=2") == "https://example.com/post?id=4&p=2")
    }

    @Test("surrounding whitespace is trimmed")
    func trims() {
        #expect(ArticleURLNormalizer.normalize("  https://example.com/post \n") == "https://example.com/post")
    }

    @Test("empty and whitespace-only input give nil")
    func emptyIsNil() {
        #expect(ArticleURLNormalizer.normalize("") == nil)
        #expect(ArticleURLNormalizer.normalize("   \n") == nil)
    }

    @Test("a string URLComponents cannot parse comes back trimmed")
    func unparseable() {
        #expect(ArticleURLNormalizer.normalize(" http://[bad ") == "http://[bad")
    }

    @Test("percent-encoding survives dropping the trailing slash")
    func keepsPercentEncoding() {
        #expect(ArticleURLNormalizer.normalize("https://example.com/a%2Cb/") == "https://example.com/a%2Cb")
        #expect(ArticleURLNormalizer.normalize("https://example.com/a%2Cb/") == ArticleURLNormalizer.normalize("https://example.com/a%2Cb"))
        #expect(ArticleURLNormalizer.normalize("https://example.com/a%2Fb/") == "https://example.com/a%2Fb")
        #expect(ArticleURLNormalizer.normalize("https://example.com/caf%c3%a9/") == "https://example.com/caf%c3%a9")
    }

    @Test("a host with no path gets the root path")
    func emptyPathIsRoot() {
        #expect(ArticleURLNormalizer.normalize("https://example.com") == "https://example.com/")
        #expect(ArticleURLNormalizer.normalize("https://example.com?id=4") == "https://example.com/?id=4")
    }
}
