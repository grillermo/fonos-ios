// The words server list lives in one managed vocab book. The server always
// wins on its terms; the user's enabled/mount choices and every other book
// survive, including a scenario import.
//
// Run: xcodebuild test -scheme FonosApp -only-testing:FonosAppTests/WordsSyncTests
// The stub-using suite (WordsSyncPolicyTests) is nested in WordsServerTests, see WordsClientTests.swift.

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
        #expect(book?.name == "My apps")
        #expect(store.mountedIDs(forKey: VocabStore.globalMountKey) == [VocabStore.wordsBookID])
    }

    @Test("a book still carrying the old default name gets the new one")
    func renamesOldDefaultName() {
        let store = freshStore()
        store.upsert(VocabBook(id: VocabStore.wordsBookID, name: "My projects", terms: ["a"]))
        store.applyServerWords(["b"])
        #expect(store.book(id: VocabStore.wordsBookID)?.name == "My apps")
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
        #expect(s.url == "https://my-apps.chiq.me/apps")
        #expect(s.credentials == nil)
    }

    @Test("a saved copy of an old default URL reads as the new one", arguments: [
        "https://my-projects.chiq.me/words", "https://my-projects.chiq.me/projects",
    ])
    func oldDefaultURL(old: String) throws {
        let s = settings()
        try s.save(url: old, username: "words", password: "pw")
        #expect(s.url == "https://my-apps.chiq.me/apps")
        #expect(s.credentials?.url == "https://my-apps.chiq.me/apps")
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

/// Collects values from the stub handler's thread and reads them from the test.
private final class LockedList: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    @discardableResult func append(_ item: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        items.append(item); return items.count
    }
    var count: Int { lock.lock(); defer { lock.unlock() }; return items.count }
    var values: [String] { lock.lock(); defer { lock.unlock() }; return items }
}

extension WordsServerTests {
    @Suite("Words sync")
    @MainActor
    struct WordsSyncPolicyTests {
        private func make(signedIn: Bool = true) throws
            -> (sync: WordsSync, store: VocabStore, settings: WordsServerSettings) {
            let settings = WordsServerSettings(
                defaults: UserDefaults(suiteName: "WordsPolicy-\(UUID().uuidString)")!,
                keychain: KeychainStore(service: "test.words-\(UUID().uuidString)")
            )
            if signedIn { try settings.save(url: settings.url, username: "words", password: "pw") }
            let store = freshStore()
            let sync = WordsSync(client: WordsClient(session: stubbedSession()),
                                 settings: settings, store: store)
            return (sync, store, settings)
        }

        @Test("without credentials nothing is fetched")
        func needsCredentials() async throws {
            var calls = 0
            StubURLProtocol.handler = { _ in calls += 1; return (200, Data("a\n".utf8)) }
            let (sync, store, _) = try make(signedIn: false)
            await sync.refresh()
            #expect(calls == 0)
            #expect(sync.status == .needsCredentials)
            #expect(store.book(id: VocabStore.wordsBookID) == nil)
        }

        @Test("a good answer overwrites the list and records the sync")
        func success() async throws {
            StubURLProtocol.handler = { _ in (200, Data("yosubee\nvvterm\n".utf8)) }
            let (sync, store, settings) = try make()
            await sync.refresh()
            #expect(store.book(id: VocabStore.wordsBookID)?.terms == ["yosubee", "vvterm"])
            #expect(settings.lastSync?.count == 2)
            guard case .synced(let count, _) = sync.status else { Issue.record("not synced"); return }
            #expect(count == 2)
        }

        @Test("offline keeps the cached list")
        func offlineKeepsCache() async throws {
            let (sync, store, _) = try make()
            store.applyServerWords(["cached"])
            StubURLProtocol.handler = { _ in throw URLError(.notConnectedToInternet) }
            await sync.refresh()
            #expect(store.book(id: VocabStore.wordsBookID)?.terms == ["cached"])
            #expect(sync.status == .failed(.offline))
        }

        @Test("wrong credentials keep the cached list and say so")
        func unauthorizedKeepsCache() async throws {
            let (sync, store, _) = try make()
            store.applyServerWords(["cached"])
            StubURLProtocol.handler = { _ in (401, Data()) }
            await sync.refresh()
            #expect(store.book(id: VocabStore.wordsBookID)?.terms == ["cached"])
            #expect(sync.status == .failed(.unauthorized))
        }

        @Test("an empty list is no data: the cached list stays")
        func emptyKeepsCache() async throws {
            let (sync, store, _) = try make()
            store.applyServerWords(["cached"])
            StubURLProtocol.handler = { _ in (200, Data("\n".utf8)) }
            await sync.refresh()
            #expect(store.book(id: VocabStore.wordsBookID)?.terms == ["cached"])
            #expect(sync.status == .emptyList)
        }

        @Test("two refreshes at once make one request")
        func coalesces() async throws {
            var calls = 0
            StubURLProtocol.handler = { _ in calls += 1; return (200, Data("a\n".utf8)) }
            let (sync, _, _) = try make()
            async let first: Void = sync.refresh()
            async let second: Void = sync.refresh()
            _ = await (first, second)
            #expect(calls == 1)
        }

        @Test("test() reports without touching the stored list")
        func testDoesNotStore() async throws {
            StubURLProtocol.handler = { _ in (200, Data("x\ny\n".utf8)) }
            let (sync, store, _) = try make(signedIn: false)
            let result = await sync.test(url: "https://x.test/words", username: "u", password: "p")
            #expect(result == .success(count: 2))
            #expect(store.book(id: VocabStore.wordsBookID) == nil)
        }

        @Test("a forced refresh after an in-flight one runs again with the new credentials")
        func forcedRefreshUsesNewCredentials() async throws {
            let gate = DispatchSemaphore(value: 0)
            let seen = LockedList()
            StubURLProtocol.handler = { request in
                let n = seen.append(request.value(forHTTPHeaderField: "Authorization") ?? "")
                if n == 1 { _ = gate.wait(timeout: .now() + 10) }
                return (200, Data("a\n".utf8))
            }
            let (sync, _, settings) = try make()
            let first = Task { await sync.refresh() }
            while seen.count == 0 { try await Task.sleep(for: .milliseconds(10)) }

            try settings.save(url: settings.url, username: "new", password: "secret")
            let forced = Task { await sync.refresh(force: true) }
            try await Task.sleep(for: .milliseconds(50))
            gate.signal()
            await first.value
            await forced.value

            let basic = { (user: String, pass: String) in
                "Basic " + Data("\(user):\(pass)".utf8).base64EncodedString()
            }
            #expect(seen.values == [basic("words", "pw"), basic("new", "secret")])
        }
    }
}
