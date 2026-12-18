# Words Server Vocabulary Sync Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use subagent-driven-development (recommended) or executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Fonos pulls the ranked list of project names from the user's words server on launch and every foreground, stores it as a managed global vocab book, and keeps using the cached list offline.

**Architecture:** `WordsClient` does one authenticated GET and parses lines. `WordsSync` (main actor) decides what to do with the result (apply, keep cache, report). The list lands in the existing `VocabStore` as the book `my-projects-words`, so dictation, notes, the keyboard and Siri all pick it up through the vocab pipeline they already use. Credentials live in the Keychain. A section at the top of Settings › Vocab edits them and has a Test button.

**Tech Stack:** Swift 6, SwiftUI, Foundation `URLSession`, Swift Testing, `KeychainStore`. No third-party dependencies.

**Spec:** `docs/superpowers/specs/2026-12-18-words-server-vocab-sync-design.md`

**Repo facts the engineer needs:**
- The Xcode project does NOT use synchronized folders: every new `.swift` file must be registered in `FonosApp.xcodeproj/project.pbxproj` (PBXBuildFile, PBXFileReference, group child, Sources phase). Task 1 has a reusable Ruby helper; later tasks call it.
- Test command pattern (simulator `iPhone 16e`):
  `xcodebuild test -project FonosApp.xcodeproj -scheme FonosApp -destination 'platform=iOS Simulator,name=iPhone 16e' -only-testing:FonosAppTests/<Suite>` with the env vars from `CLAUDE.md` (`DEVELOPER_DIR`, the `GIT_CONFIG_*` trio).
- `KeychainStore` falls back to an in-memory store on the simulator, so credential tests need no signing.
- `VocabApplier.buildSTTPrompt` keeps terms from the front within 600 characters. The server already caps its list at 450 characters, ranked. **Do not sort, dedupe out of order, or change the 600 budget.**
- The server contract: `GET <url>`, header `Authorization: Basic base64(user:pass)`, `200 text/plain` one name per line, `401` on bad credentials. Live URL: `https://my-projects.chiq.me/words`.
- Only `git add` files this plan names. `docs/superpowers/` has other untracked plans that belong to other work.

---

## File Structure

| File | Responsibility |
|---|---|
| Create `FonosApp/Services/WordsClient.swift` | The authenticated GET, typed failures, line parsing. |
| Create `FonosApp/Services/WordsServerSettings.swift` | URL, username, password (Keychain) and last-sync info (UserDefaults). |
| Create `FonosApp/Services/WordsSync.swift` | `refresh()` policy and published status. |
| Create `FonosApp/Views/SettingsView/WordsServerSection.swift` | The settings section with the Test button. |
| Modify `FonosApp/Services/VocabStore.swift` | Managed book id, `applyServerWords`, `replace` keeps it. |
| Modify `FonosApp/Views/SettingsView/VocabTab.swift` | Show the section; reload when a sync lands. |
| Modify `FonosApp/FonosApp.swift` | Own `WordsSync`; refresh on launch and on active. |
| Create `FonosAppTests/WordsClientTests.swift` | Client behavior against a stub `URLProtocol`. |
| Create `FonosAppTests/WordsSyncTests.swift` | Store policy and `WordsSync` behavior. |
| Modify `FonosApp.xcodeproj/project.pbxproj` | Register the new files. |

---

### Task 1: `WordsClient` with tests

**Files:**
- Create: `FonosAppTests/WordsClientTests.swift`
- Create: `FonosApp/Services/WordsClient.swift`
- Modify: `FonosApp.xcodeproj/project.pbxproj`

- [ ] **Step 1: Write the failing tests**

Create `FonosAppTests/WordsClientTests.swift`:

~~~swift
// The words server client: sends HTTP Basic credentials, maps 401 and
// network errors to typed failures, and parses one name per line in order.
//
// Run: xcodebuild test -scheme FonosApp -only-testing:FonosAppTests/WordsClientTests

import Testing
import Foundation
@testable import FonosApp

/// Answers every request from `handler`. Serialized because the handler is global.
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

@Suite("Words client", .serialized)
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
~~~

- [ ] **Step 2: Register the helper and both files**

Save the helper once as `/tmp/pbx-add.rb` (outside the repo); later tasks reuse it. It adds a source file to the project the way existing files are registered (IDs must be unique 24-hex strings; use the prefix `FE00F0` plus a counter).

~~~bash
cat > /tmp/pbx-add.rb <<'RUBY'
# usage: ruby /tmp/pbx-add.rb <group-anchor-file> <new-file> <id-prefix> [tests]
# group-anchor-file: an existing file in the same group, e.g. VocabStore.swift
path = "FonosApp.xcodeproj/project.pbxproj"
anchor, name, id, tests = ARGV
ref, build = "#{id}01", "#{id}02"
s = File.read(path)
abort "already registered" if s.include?("/* #{name} */")
def after(s, needle, line)
  hits = s.lines.select { |l| l.include?(needle) }
  abort "anchor not unique: #{needle} (#{hits.size})" unless hits.size == 1
  s.sub(/^.*#{Regexp.escape(needle)}.*\n/) { |m| m + line + "\n" }
end
s = after(s, "/* #{anchor} in Sources */ = {isa",
  "\t\t#{build} /* #{name} in Sources */ = {isa = PBXBuildFile; fileRef = #{ref} /* #{name} */; };")
s = after(s, "/* #{anchor} */ = {isa = PBXFileReference",
  "\t\t#{ref} /* #{name} */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = #{name}; sourceTree = \"<group>\"; };")
s = after(s, "\t\t\t\t" + s[/\S+ \/\* #{Regexp.escape(anchor)} \*\/(?=,\n)/], "\t\t\t\t#{ref} /* #{name} */,")
s = after(s, "\t\t\t\t" + s[/\S+ \/\* #{Regexp.escape(anchor)} in Sources \*\/(?=,\n)/], "\t\t\t\t#{build} /* #{name} in Sources */,")
File.write(path, s)
RUBY
ruby /tmp/pbx-add.rb VocabTests.swift WordsClientTests.swift FE00F0AA00F0AA00F0AA
ruby /tmp/pbx-add.rb VocabStore.swift WordsClient.swift FE00F0BB00F0BB00F0BB
git diff --stat FonosApp.xcodeproj/project.pbxproj
~~~

Expected: the project file gains 8 lines (2 per file for the build and reference entries, plus 2 per file for group and Sources). If the helper aborts on an anchor, fix the anchor, do not hand-edit around it. Build once (Step 4) to prove the registration is valid.

- [ ] **Step 3: Run the tests to verify they fail**

~~~bash
xcodebuild test -project FonosApp.xcodeproj -scheme FonosApp -destination 'platform=iOS Simulator,name=iPhone 16e' -only-testing:FonosAppTests/WordsClientTests 2>&1 | tail -20
~~~

Expected: FAIL to compile, "cannot find 'WordsClient' in scope" (the implementation file is registered but still empty or missing; create an empty file first if Xcode complains about a missing path).

- [ ] **Step 4: Implement `WordsClient`**

Create `FonosApp/Services/WordsClient.swift`:

~~~swift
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
~~~

- [ ] **Step 5: Run the tests to verify they pass**

Same command as Step 3. Expected: 5 tests pass.

- [ ] **Step 6: Commit**

~~~bash
git add FonosApp/Services/WordsClient.swift FonosAppTests/WordsClientTests.swift FonosApp.xcodeproj/project.pbxproj
git commit -m "Add the words server client

One authenticated GET returning the ranked names, with typed failures, so the app can tell wrong credentials from being offline."
~~~

---

### Task 2: Managed book in `VocabStore`

**Files:**
- Create: `FonosAppTests/WordsSyncTests.swift` (first suite only; Task 4 adds the second)
- Modify: `FonosApp/Services/VocabStore.swift`
- Modify: `FonosApp.xcodeproj/project.pbxproj`

- [ ] **Step 1: Write the failing tests**

Create `FonosAppTests/WordsSyncTests.swift`:

~~~swift
// The words server list lives in one managed vocab book. The server always
// wins on its terms; the user's enabled/mount choices and every other book
// survive, including a scenario import.
//
// Run: xcodebuild test -scheme FonosApp -only-testing:FonosAppTests/WordsSyncTests

import Testing
import Foundation
@testable import FonosApp

private func freshStore() -> VocabStore {
    let defaults = UserDefaults(suiteName: "WordsSyncTests-\(UUID().uuidString)")!
    return VocabStore(defaults: defaults)
}

@Suite("Words book in the vocab store")
struct WordsBookTests {

    @Test("the first apply creates the book and mounts it globally")
    func firstApply() {
        let store = freshStore()
        store.applyServerWords(["yosubee", "vvterm"])
        let book = store.book(id: VocabStore.wordsBookID)
        #expect(book?.terms == ["yosubee", "vvterm"])
        #expect(book?.name == "My projects")
        #expect(store.mountedIDs(forKey: VocabStore.globalMountKey) == [VocabStore.wordsBookID])
    }

    @Test("later applies replace the terms in served order and respect the user's choices")
    func laterApply() {
        let store = freshStore()
        store.applyServerWords(["a", "b"])
        var book = store.book(id: VocabStore.wordsBookID)!
        book.enabled = false
        store.upsert(book)
        store.setMounted(false, bookID: VocabStore.wordsBookID, forKey: VocabStore.globalMountKey)

        store.applyServerWords(["z", "b", "a"])
        let after = store.book(id: VocabStore.wordsBookID)!
        #expect(after.terms == ["z", "b", "a"])
        #expect(after.enabled == false)
        #expect(store.mountedIDs(forKey: VocabStore.globalMountKey).isEmpty)
    }

    @Test("a scenario import keeps the words book and its global mount")
    func replaceKeepsWordsBook() {
        let store = freshStore()
        store.applyServerWords(["yosubee"])
        store.replace(books: [VocabBook(id: "desk", name: "Desk", terms: ["x"])],
                      globalMountIDs: ["desk"])
        #expect(store.book(id: VocabStore.wordsBookID)?.terms == ["yosubee"])
        #expect(store.book(id: "desk") != nil)
        #expect(store.mountedIDs(forKey: VocabStore.globalMountKey)
                == ["desk", VocabStore.wordsBookID])
    }

    @Test("a words book that was never mounted stays unmounted after an import")
    func replaceDoesNotRemount() {
        let store = freshStore()
        store.applyServerWords(["yosubee"])
        store.setMounted(false, bookID: VocabStore.wordsBookID, forKey: VocabStore.globalMountKey)
        store.replace(books: [], globalMountIDs: [])
        #expect(store.mountedIDs(forKey: VocabStore.globalMountKey).isEmpty)
        #expect(store.book(id: VocabStore.wordsBookID) != nil)
    }
}
~~~

- [ ] **Step 2: Register the file, run, see it fail**

~~~bash
ruby /tmp/pbx-add.rb VocabTests.swift WordsSyncTests.swift FE00F0CC00F0CC00F0CC
xcodebuild test -project FonosApp.xcodeproj -scheme FonosApp -destination 'platform=iOS Simulator,name=iPhone 16e' -only-testing:FonosAppTests/WordsSyncTests 2>&1 | tail -20
~~~

Expected: compile error, no member `applyServerWords`.

- [ ] **Step 3: Implement**

In `FonosApp/Services/VocabStore.swift` add next to `correctionsBookID`:

~~~swift
    /// Book owned by the words server sync (see WordsSync). Its terms are
    /// overwritten on every successful fetch.
    static let wordsBookID = "my-projects-words"
~~~

Add this method in the "Mounts" area:

~~~swift
    /// Replaces the words book's terms with the server's list, in served order
    /// (the server ranks them; the STT prompt keeps terms from the front).
    /// The first call creates the book and mounts it globally; later calls
    /// leave enabled/mount state to the user.
    func applyServerWords(_ terms: [String]) {
        let existing = book(id: Self.wordsBookID)
        var words = existing ?? VocabBook(id: Self.wordsBookID, name: "My projects")
        words.terms = terms
        upsert(words)
        if existing == nil {
            setMounted(true, bookID: Self.wordsBookID, forKey: Self.globalMountKey)
        }
    }
~~~

In `replace(books:globalMountIDs:)`, make it carry the managed book across. Replace the first lines of the body:

~~~swift
        var replacement = state
        replacement.books = books
~~~

with:

~~~swift
        var replacement = state
        var books = books
        var globalMountIDs = globalMountIDs
        // The words book belongs to the server sync, not to the scenario.
        if !books.contains(where: { $0.id == Self.wordsBookID }),
           let words = replacement.books.first(where: { $0.id == Self.wordsBookID }) {
            books.append(words)
            let wasGlobal = replacement.mounts[Self.globalMountKey, default: []]
                .contains(Self.wordsBookID)
            if wasGlobal && !globalMountIDs.contains(Self.wordsBookID) {
                globalMountIDs.append(Self.wordsBookID)
            }
        }
        replacement.books = books
~~~

Also extend the doc comment above `replace` with: "The server-managed words book is kept."

- [ ] **Step 4: Run the tests**

Same command. Expected: 4 tests pass. Also run `-only-testing:FonosAppTests/VocabTests` and the scenario importer suite (`grep -l ScenarioImporter FonosAppTests/*.swift`) to confirm nothing else regressed.

- [ ] **Step 5: Commit**

~~~bash
git add FonosApp/Services/VocabStore.swift FonosAppTests/WordsSyncTests.swift FonosApp.xcodeproj/project.pbxproj
git commit -m "Keep the server's word list in one managed vocab book

Overwrites its terms in served order, mounts it globally on first use, and survives a scenario import."
~~~

---

### Task 3: Credentials and settings storage

**Files:**
- Create: `FonosApp/Services/WordsServerSettings.swift`
- Modify: `FonosAppTests/WordsSyncTests.swift`
- Modify: `FonosApp.xcodeproj/project.pbxproj`

- [ ] **Step 1: Write the failing tests**

Append to `FonosAppTests/WordsSyncTests.swift`:

~~~swift
@Suite("Words server settings")
struct WordsServerSettingsTests {
    private func settings() -> WordsServerSettings {
        WordsServerSettings(
            defaults: UserDefaults(suiteName: "WordsSettings-\(UUID().uuidString)")!,
            keychain: KeychainStore(service: "test.words-\(UUID().uuidString)")
        )
    }

    @Test("starts with the default URL and no credentials")
    func defaults() {
        let s = settings()
        #expect(s.url == "https://my-projects.chiq.me/words")
        #expect(s.credentials == nil)
    }

    @Test("credentials need both a username and a password")
    func credentialsNeedBoth() throws {
        let s = settings()
        try s.save(url: s.url, username: "words", password: "")
        #expect(s.credentials == nil)
        try s.save(url: " https://x.test/words ", username: "words", password: "pw")
        #expect(s.credentials?.url == "https://x.test/words")
        #expect(s.credentials?.username == "words")
        #expect(s.credentials?.password == "pw")
    }

    @Test("remembers the last successful sync")
    func lastSync() {
        let s = settings()
        #expect(s.lastSync == nil)
        let date = Date(timeIntervalSince1970: 1_000)
        s.recordSync(count: 33, at: date)
        #expect(s.lastSync?.count == 33)
        #expect(s.lastSync?.date == date)
    }
}
~~~

- [ ] **Step 2: Register, run, see it fail**

~~~bash
ruby /tmp/pbx-add.rb VocabStore.swift WordsServerSettings.swift FE00F0DD00F0DD00F0DD
xcodebuild test -project FonosApp.xcodeproj -scheme FonosApp -destination 'platform=iOS Simulator,name=iPhone 16e' -only-testing:FonosAppTests/WordsSyncTests 2>&1 | tail -20
~~~

Expected: compile error, no `WordsServerSettings`.

- [ ] **Step 3: Implement**

Create `FonosApp/Services/WordsServerSettings.swift`:

~~~swift
import Foundation

/// Where to fetch the words list and how to sign in. URL, username and
/// password are all in the Keychain (the password is a secret, and the other
/// two identify the user's server); only the last-sync info is in UserDefaults.
struct WordsServerSettings: Sendable {
    static let defaultURL = "https://my-projects.chiq.me/words"

    struct Credentials: Equatable, Sendable {
        let url: String
        let username: String
        let password: String
    }

    private let defaults: UserDefaultsBox
    private let keychain: KeychainStore

    init(defaults: UserDefaults = .standard,
         keychain: KeychainStore = KeychainStore(service: "com.fonos.words-server")) {
        self.defaults = UserDefaultsBox(defaults)
        self.keychain = keychain
    }

    var url: String { read("url").flatMap { $0.isEmpty ? nil : $0 } ?? Self.defaultURL }
    var username: String { read("username") ?? "" }
    var password: String { read("password") ?? "" }

    /// nil until both a username and a password are saved: nothing is
    /// fetched without them.
    var credentials: Credentials? {
        guard !username.isEmpty, !password.isEmpty else { return nil }
        return Credentials(url: url, username: username, password: password)
    }

    func save(url: String, username: String, password: String) throws {
        try keychain.set(url.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "url")
        try keychain.set(username.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "username")
        try keychain.set(password, forKey: "password")
    }

    // MARK: Last sync

    struct LastSync: Equatable, Sendable {
        let count: Int
        let date: Date
    }

    var lastSync: LastSync? {
        guard let date = defaults.value.object(forKey: "words_last_sync_date") as? Date else { return nil }
        return LastSync(count: defaults.value.integer(forKey: "words_last_sync_count"), date: date)
    }

    func recordSync(count: Int, at date: Date = Date()) {
        defaults.value.set(date, forKey: "words_last_sync_date")
        defaults.value.set(count, forKey: "words_last_sync_count")
    }

    private func read(_ key: String) -> String? { try? keychain.get(key) }
}

/// UserDefaults is thread-safe but not declared Sendable on every SDK.
private struct UserDefaultsBox: @unchecked Sendable {
    let value: UserDefaults
    init(_ value: UserDefaults) { self.value = value }
}
~~~

(Spec said all three in the Keychain; the last-sync date and count are not secrets and stay in UserDefaults.)

- [ ] **Step 4: Run the tests.** Expected: the new 3 pass, the 4 from Task 2 still pass.

- [ ] **Step 5: Commit**

~~~bash
git add FonosApp/Services/WordsServerSettings.swift FonosAppTests/WordsSyncTests.swift FonosApp.xcodeproj/project.pbxproj
git commit -m "Store the words server URL and credentials in the Keychain

Nothing is fetched until both a username and a password are saved."
~~~

---

### Task 4: `WordsSync` policy

**Files:**
- Create: `FonosApp/Services/WordsSync.swift`
- Modify: `FonosAppTests/WordsSyncTests.swift`
- Modify: `FonosApp.xcodeproj/project.pbxproj`

- [ ] **Step 1: Write the failing tests**

Append to `FonosAppTests/WordsSyncTests.swift` (the stub from `WordsClientTests` is reused; keep both suites `.serialized` because the stub handler is global):

~~~swift
@Suite("Words sync", .serialized)
@MainActor
struct WordsSyncPolicyTests {
    private func make(signedIn: Bool = true)
        -> (sync: WordsSync, store: VocabStore, settings: WordsServerSettings) {
        let settings = WordsServerSettings(
            defaults: UserDefaults(suiteName: "WordsPolicy-\(UUID().uuidString)")!,
            keychain: KeychainStore(service: "test.words-\(UUID().uuidString)")
        )
        if signedIn { try? settings.save(url: settings.url, username: "words", password: "pw") }
        let store = freshStore()
        let sync = WordsSync(client: WordsClient(session: stubbedSession()),
                             settings: settings, store: store)
        return (sync, store, settings)
    }

    @Test("without credentials nothing is fetched")
    func needsCredentials() async {
        var calls = 0
        StubURLProtocol.handler = { _ in calls += 1; return (200, Data("a\n".utf8)) }
        let (sync, store, _) = make(signedIn: false)
        await sync.refresh()
        #expect(calls == 0)
        #expect(sync.status == .needsCredentials)
        #expect(store.book(id: VocabStore.wordsBookID) == nil)
    }

    @Test("a good answer overwrites the list and records the sync")
    func success() async {
        StubURLProtocol.handler = { _ in (200, Data("yosubee\nvvterm\n".utf8)) }
        let (sync, store, settings) = make()
        await sync.refresh()
        #expect(store.book(id: VocabStore.wordsBookID)?.terms == ["yosubee", "vvterm"])
        #expect(settings.lastSync?.count == 2)
        guard case .synced(let count, _) = sync.status else { Issue.record("not synced"); return }
        #expect(count == 2)
    }

    @Test("offline keeps the cached list")
    func offlineKeepsCache() async {
        let (sync, store, _) = make()
        store.applyServerWords(["cached"])
        StubURLProtocol.handler = { _ in throw URLError(.notConnectedToInternet) }
        await sync.refresh()
        #expect(store.book(id: VocabStore.wordsBookID)?.terms == ["cached"])
        #expect(sync.status == .failed(.offline))
    }

    @Test("wrong credentials keep the cached list and say so")
    func unauthorizedKeepsCache() async {
        let (sync, store, _) = make()
        store.applyServerWords(["cached"])
        StubURLProtocol.handler = { _ in (401, Data()) }
        await sync.refresh()
        #expect(store.book(id: VocabStore.wordsBookID)?.terms == ["cached"])
        #expect(sync.status == .failed(.unauthorized))
    }

    @Test("an empty list is no data: the cached list stays")
    func emptyKeepsCache() async {
        let (sync, store, _) = make()
        store.applyServerWords(["cached"])
        StubURLProtocol.handler = { _ in (200, Data("\n".utf8)) }
        await sync.refresh()
        #expect(store.book(id: VocabStore.wordsBookID)?.terms == ["cached"])
        #expect(sync.status == .emptyList)
    }

    @Test("two refreshes at once make one request")
    func coalesces() async {
        var calls = 0
        StubURLProtocol.handler = { _ in calls += 1; return (200, Data("a\n".utf8)) }
        let (sync, _, _) = make()
        async let first: Void = sync.refresh()
        async let second: Void = sync.refresh()
        _ = await (first, second)
        #expect(calls == 1)
    }

    @Test("test() reports without touching the stored list")
    func testDoesNotStore() async {
        StubURLProtocol.handler = { _ in (200, Data("x\ny\n".utf8)) }
        let (sync, store, _) = make(signedIn: false)
        let result = await sync.test(url: "https://x.test/words", username: "u", password: "p")
        #expect(result == .success(count: 2))
        #expect(store.book(id: VocabStore.wordsBookID) == nil)
    }
}
~~~

- [ ] **Step 2: Register, run, see it fail**

~~~bash
ruby /tmp/pbx-add.rb VocabStore.swift WordsSync.swift FE00F0EE00F0EE00F0EE
xcodebuild test -project FonosApp.xcodeproj -scheme FonosApp -destination 'platform=iOS Simulator,name=iPhone 16e' -only-testing:FonosAppTests/WordsSyncTests 2>&1 | tail -20
~~~

Expected: compile error, no `WordsSync`.

- [ ] **Step 3: Implement**

Create `FonosApp/Services/WordsSync.swift`:

~~~swift
import Foundation

/// Keeps the "My projects" vocab book in step with the words server.
///
/// The server always wins: a good answer overwrites the book's terms. Anything
/// else (offline, wrong credentials, an empty answer) leaves the cached book
/// alone; the book in VocabStore *is* the cache.
@MainActor
final class WordsSync: ObservableObject {

    enum Status: Equatable {
        case needsCredentials
        case idle
        case syncing
        case synced(count: Int, at: Date)
        case failed(WordsClient.Failure)
        case emptyList
    }

    enum TestResult: Equatable {
        case success(count: Int)
        case failure(WordsClient.Failure)
    }

    @Published private(set) var status: Status

    private let client: WordsClient
    private let settings: WordsServerSettings
    private let store: VocabStore
    private var inFlight: Task<Void, Never>?

    init(client: WordsClient = WordsClient(),
         settings: WordsServerSettings = WordsServerSettings(),
         store: VocabStore = VocabStore()) {
        self.client = client
        self.settings = settings
        self.store = store
        if settings.credentials == nil {
            status = .needsCredentials
        } else if let last = settings.lastSync {
            status = .synced(count: last.count, at: last.date)
        } else {
            status = .idle
        }
    }

    /// Fetch and apply. Safe to call from every trigger: calls made while a
    /// request is running wait for that one instead of starting another.
    func refresh() async {
        if let inFlight { return await inFlight.value }
        let task = Task { await self.run() }
        inFlight = task
        await task.value
        inFlight = nil
    }

    /// Try credentials exactly as typed, without saving them or touching the list.
    func test(url: String, username: String, password: String) async -> TestResult {
        do {
            let words = try await client.fetch(url: url, username: username, password: password)
            return .success(count: words.count)
        } catch let failure as WordsClient.Failure {
            return .failure(failure)
        } catch {
            return .failure(.offline)
        }
    }

    private func run() async {
        guard let credentials = settings.credentials else {
            status = .needsCredentials
            return
        }
        status = .syncing
        do {
            let words = try await client.fetch(url: credentials.url,
                                               username: credentials.username,
                                               password: credentials.password)
            guard !words.isEmpty else {
                status = .emptyList
                return
            }
            store.applyServerWords(words)
            let now = Date()
            settings.recordSync(count: words.count, at: now)
            status = .synced(count: words.count, at: now)
        } catch let failure as WordsClient.Failure {
            status = .failed(failure)
        } catch {
            status = .failed(.offline)
        }
    }
}
~~~

Note for the implementer: after `refresh()` fails, the status line should still tell the user how many cached words are in use; the view reads `settings.lastSync` for that.

- [ ] **Step 4: Run the tests.** Expected: the 7 new tests pass, earlier suites still pass.

- [ ] **Step 5: Commit**

~~~bash
git add FonosApp/Services/WordsSync.swift FonosAppTests/WordsSyncTests.swift FonosApp.xcodeproj/project.pbxproj
git commit -m "Sync the words list, keeping the cached one on any failure

Offline, wrong credentials and an empty answer all leave the cached book alone; concurrent triggers share one request."
~~~

---

### Task 5: Trigger on launch and on every foreground

**Files:**
- Modify: `FonosApp/FonosApp.swift`

No new test: the policy is covered in Task 4 and the trigger is two lines of SwiftUI wiring. Verified manually in Task 7.

- [ ] **Step 1: Own one `WordsSync`**

In `FonosApp`, add next to `notesSync`:

~~~swift
    @StateObject private var wordsSync = WordsSync()
~~~

- [ ] **Step 2: Refresh at launch and when active**

On the `ContentView(...)` chain, add `.environmentObject(wordsSync)` and a `.task`, and extend the existing `onChange`:

~~~swift
            ContentView(modelContainer: modelContainer)
                .modelContainer(modelContainer)
                .environmentObject(wordsSync)
                .task { await wordsSync.refresh() }   // launch: onChange below does not fire for the first .active
                .unexpectedExitAlert()
                .onOpenURL { url in
                    handleDeepLink(url)
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        notesSync?.schedule()
                        Task { await wordsSync.refresh() }
                    }
                }
~~~

- [ ] **Step 3: Build**

~~~bash
xcodebuild build -project FonosApp.xcodeproj -scheme FonosApp -destination 'generic/platform=iOS Simulator' ARCHS=arm64 CODE_SIGNING_ALLOWED=NO 2>&1 | tail -5
~~~

Expected: BUILD SUCCEEDED.

- [ ] **Step 4: Commit**

~~~bash
git add FonosApp/FonosApp.swift
git commit -m "Pull the words list when the app launches and whenever it becomes active"
~~~

---

### Task 6: Settings section with the Test button

**Files:**
- Create: `FonosApp/Views/SettingsView/WordsServerSection.swift`
- Modify: `FonosApp/Views/SettingsView/VocabTab.swift`
- Modify: `FonosApp.xcodeproj/project.pbxproj`

UI is not unit-tested in this repo; verify by running it (Task 7).

- [ ] **Step 1: The section**

Create `FonosApp/Views/SettingsView/WordsServerSection.swift`:

~~~swift
import SwiftUI

/// Settings › Vocab › Words server: where the "My projects" word list comes
/// from. Nothing syncs until a username and password are saved.
struct WordsServerSection: View {
    @EnvironmentObject private var sync: WordsSync
    private let settings = WordsServerSettings()

    @State private var url = ""
    @State private var username = ""
    @State private var password = ""
    @State private var testing = false
    @State private var testMessage: String?
    @State private var saveError: String?

    var body: some View {
        Section {
            TextField("URL", text: $url)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            TextField("Username", text: $username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("Password", text: $password)

            Button {
                Task { await test() }
            } label: {
                HStack {
                    Label("Test", systemImage: "checkmark.seal")
                    if testing { Spacer(); ProgressView() }
                }
            }
            .disabled(testing || username.isEmpty || password.isEmpty)

            if let testMessage {
                Text(testMessage).font(.system(size: 13)).foregroundColor(.secondary)
            }

            Button {
                saveAndSync()
            } label: {
                Label("Save & Sync", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(username.isEmpty || password.isEmpty)

            Text(statusLine)
                .font(.system(size: 13))
                .foregroundColor(statusIsProblem ? .orange : .secondary)
            if let saveError {
                Text(saveError).font(.system(size: 13)).foregroundColor(.red)
            }
        } header: {
            Text("Words Server")
        } footer: {
            Text(
                """
                Your own server's list of project names that speech recognition \
                tends to misspell. It replaces the "My projects" book every time \
                the app opens; offline, the last list keeps working.
                """
            )
        }
        .onAppear {
            url = settings.url
            username = settings.username
            password = settings.password
        }
    }

    private func test() async {
        testing = true
        defer { testing = false }
        switch await sync.test(url: url, username: username, password: password) {
        case .success(let count): testMessage = "Works: \(count) words"
        case .failure(let failure): testMessage = Self.describe(failure)
        }
    }

    private func saveAndSync() {
        do {
            try settings.save(url: url, username: username, password: password)
            saveError = nil
        } catch {
            saveError = "Couldn't save: \(error.localizedDescription)"
            return
        }
        Task { await sync.refresh() }
    }

    private var statusLine: String {
        let cached = settings.lastSync.map { "\($0.count) words cached" }
        switch sync.status {
        case .needsCredentials: return "Sign in to sync."
        case .idle: return "Not synced yet."
        case .syncing: return "Syncing…"
        case .synced(let count, let date):
            return "\(count) words · synced \(date.formatted(.relative(presentation: .named)))"
        case .failed(let failure):
            return Self.describe(failure) + (cached.map { " Using \($0)." } ?? "")
        case .emptyList:
            return "The server sent an empty list." + (cached.map { " Using \($0)." } ?? "")
        }
    }

    /// Offline is expected and quiet; the other failures need the user.
    private var statusIsProblem: Bool {
        switch sync.status {
        case .failed(.offline), .needsCredentials, .idle, .syncing, .synced: false
        case .failed, .emptyList: true
        }
    }

    static func describe(_ failure: WordsClient.Failure) -> String {
        switch failure {
        case .unauthorized: "Wrong username or password."
        case .offline: "Can't reach the server."
        case .badURL: "That isn't a valid http(s) URL."
        case .badResponse(let status): "The server answered \(status)."
        }
    }
}
~~~

- [ ] **Step 2: Show it in `VocabTab` and refresh the list when a sync lands**

In `VocabTab.body`, put `WordsServerSection()` as the first child of the `List` (before the "Vocab Books" `Section`). Add `@EnvironmentObject private var sync: WordsSync` and, after `.onAppear(perform: reload)`:

~~~swift
        .onChange(of: sync.status) { _, _ in reload() }
~~~

In `bookRow`, add a small "synced" tag beside "global" for `book.id == VocabStore.wordsBookID` (same style as the existing "global" tag), so it is clear the terms are managed by the server.

- [ ] **Step 3: Register and build**

~~~bash
ruby /tmp/pbx-add.rb VocabTab.swift WordsServerSection.swift FE00F0FF00F0FF00F0FF
xcodebuild build -project FonosApp.xcodeproj -scheme FonosApp -destination 'generic/platform=iOS Simulator' ARCHS=arm64 CODE_SIGNING_ALLOWED=NO 2>&1 | tail -5
~~~

Expected: BUILD SUCCEEDED. If the `#Preview` of `VocabTab` or any view that embeds it now needs the environment object, add `.environmentObject(WordsSync())` there.

- [ ] **Step 4: Commit**

~~~bash
git add FonosApp/Views/SettingsView/WordsServerSection.swift FonosApp/Views/SettingsView/VocabTab.swift FonosApp.xcodeproj/project.pbxproj
git commit -m "Add the Words Server section to Settings > Vocab

URL, username, password, a Test button that checks what is typed without saving, and a status line."
~~~

---

### Task 7: Verify end to end

- [ ] **Step 1: Full test run**

~~~bash
xcodebuild test -project FonosApp.xcodeproj -scheme FonosApp -destination 'platform=iOS Simulator,name=iPhone 16e' 2>&1 | tail -30
~~~

Expected: all suites pass, including `VocabTests`, the scenario importer suites and the three new ones. Report any failure verbatim; do not mark the task done on a partial run.

- [ ] **Step 2: Against the real server (simulator)**

1. Run the app. Settings › Vocab › Words Server shows "Sign in to sync." and the URL prefilled.
2. Type the real username and password (from the user's password manager), tap **Test**: expect "Works: ~33 words". Type a wrong password: expect "Wrong username or password."
3. Tap **Save & Sync**: status becomes "33 words · synced now"; the "My projects" book appears in the book list tagged "global" and "synced", with `yosubee` first.
4. Turn on airplane mode, background and reopen the app: no alert; the status line says "Can't reach the server. Using 33 words cached." and the book is unchanged.
5. Dictate a sentence containing "yosubee" with the Whisper model and confirm the prompt carries the list (the run log from `OnDeviceRunLog` shows the STT prompt).

- [ ] **Step 3: Done**

Nothing is shipped by this plan. A device build goes through the existing `./deploy` on the macmini, when the user asks.

---

## Self-review notes

- Spec coverage: managed book + overwrite (Task 2), order preserved (Task 2 test), credentials required (Tasks 3-4), launch + every foreground (Task 5), offline silent / 401 in Settings only / empty kept (Task 4 + 6), Test button (Tasks 4 + 6), scenario import safe (Task 2).
- The spec says all three credential fields are in the Keychain; implemented that way (`url`, `username`, `password`), with only last-sync info in UserDefaults.
- Type names used across tasks: `WordsClient.Failure`, `WordsServerSettings.Credentials`, `WordsSync.Status`, `WordsSync.TestResult`, `VocabStore.wordsBookID`, `VocabStore.applyServerWords`.
