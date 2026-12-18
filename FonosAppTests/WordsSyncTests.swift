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
