// NoteINV09: RecordNoteIntent AppIntent compiles and is discoverable.
//
// Verifier: auto
// Level: unit (metadata, registration, and deep-link contracts)
// Run: xcodebuild test -scheme FonosApp -only-testing:FonosAppTests/NoteINV09IntentTests

import Testing
import AppIntents
@testable import FonosApp

// MARK: - Tests

struct NoteINV09IntentTests {

    // MARK: - Level 2: Unit — title is non-empty

    @Test("RecordNoteIntent.title is non-empty")
    func titleNonEmpty() throws {
        let intent = RecordNoteIntent()
        let titleString = String(localized: intent.title)
        #expect(!titleString.isEmpty, "RecordNoteIntent.title must not be empty")
    }

    // MARK: - Level 2: Unit — description is non-empty

    @Test("RecordNoteIntent has a non-empty description string")
    func descriptionNonEmpty() throws {
        let intent = RecordNoteIntent()
        let description = try #require(intent.intentDescription)
        #expect(!description.isEmpty, "RecordNoteIntent description must not be empty")
    }

    // MARK: - Level 2: Unit — openAppWhenRun is true

    @Test("RecordNoteIntent.openAppWhenRun is true")
    func openAppWhenRunIsTrue() throws {
        // Back Tap / Shortcuts must bring the app to foreground so the user sees the
        // recording UI immediately. openAppWhenRun must be true.
        let intent = RecordNoteIntent()
        #expect(intent.openAppWhenRun == true)
    }

    // MARK: - v2: AppShortcuts registration & deep link

    @Test("FonosShortcuts.appShortcuts registers at least two intents (Dictate + RecordNote)")
    func appShortcutsRegistration() {
        // The collection's count is the only public surface — phrases is internal.
        // Both DictateIntent and RecordNoteIntent should be wired up.
        let count = FonosShortcuts.appShortcuts.reduce(into: 0) { acc, _ in acc += 1 }
        #expect(count >= 2)
    }

    @Test("RecordNoteIntent opens fonos://note with no query items")
    func recordNoteIntentBuildsNoteURL() throws {
        let url = try RecordNoteIntent().deepLinkURL()
        let components = try #require(URLComponents(
            url: url,
            resolvingAgainstBaseURL: false
        ))
        #expect(url.scheme == "fonos")
        #expect(url.host == "note")
        // Every note goes to the one list, so there is nothing to target.
        #expect(components.queryItems == nil)
    }

    @Test("RecordNoteIntent puts the article URL and title in its deep link")
    func recordNoteIntentCarriesArticle() throws {
        let intent = RecordNoteIntent()
        intent.articleURL = URL(string: "https://example.com/a?x=1&y=2")
        intent.articleTitle = "  Café & Crème  "

        let url = try intent.deepLinkURL()
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(url.host == "note")
        #expect(items.first(where: { $0.name == "url" })?.value == "https://example.com/a?x=1&y=2")
        #expect(items.first(where: { $0.name == "title" })?.value == "Café & Crème")
    }

    @Test("RecordNoteIntent with a URL only sends no title")
    func recordNoteIntentURLOnly() throws {
        let intent = RecordNoteIntent()
        intent.articleURL = URL(string: "https://example.com/a")

        let url = try intent.deepLinkURL()
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(items.map(\.name) == ["url"])
    }

    @Test("RecordNoteIntent with a title but no URL opens a plain note")
    func recordNoteIntentTitleOnly() throws {
        let intent = RecordNoteIntent()
        intent.articleTitle = "Orphan title"

        let url = try intent.deepLinkURL()
        #expect(url.absoluteString == "fonos://note")
    }

    @Test("a deep link built by RecordNoteIntent routes back to the same article")
    func recordNoteIntentRoundTrip() throws {
        let intent = RecordNoteIntent()
        intent.articleURL = URL(string: "https://example.com/a?q=a+b&r=%2F")
        intent.articleTitle = "T & U"

        guard case .noteRecording(let request) = try #require(DeepLinkRouter.handle(try intent.deepLinkURL())) else {
            Issue.record("Expected note-recording route")
            return
        }
        #expect(request.url == "https://example.com/a?q=a+b&r=%2F")
        #expect(request.title == "T & U")
    }

    @Test("RecordNoteIntentLaunchError cases describe themselves")
    func launchErrorsHaveDescriptions() {
        for error in [RecordNoteIntentLaunchError.invalidDeepLink, .couldNotOpenApp] {
            #expect(error.errorDescription?.isEmpty == false)
        }
    }

    @Test("DictateIntent includes mode and one-shot destination in its deep link")
    func dictateIntentBuildsCompleteURL() throws {
        let intent = DictateIntent()
        intent.mode = "formal"
        intent.destination = "email"

        let url = try intent.deepLinkURL()
        let components = try #require(URLComponents(
            url: url,
            resolvingAgainstBaseURL: false
        ))
        #expect(url.host == "record")
        #expect(components.queryItems?.first(where: { $0.name == "mode" })?.value == "formal")
        #expect(components.queryItems?.first(where: { $0.name == "destination" })?.value == "email")
    }
}
