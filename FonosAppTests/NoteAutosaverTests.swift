// An open note is written to disk while it is being appended to, so closing
// the app early loses at most the last second of text.
//
// Run: xcodebuild test -scheme FonosApp -only-testing:FonosAppTests/NoteAutosaverTests

import Testing
import Foundation
@testable import FonosApp

private struct SaveFailed: Error {}

@MainActor
private final class SaveLog {
    var saved: [String] = []
    var failing = false

    func save(_ text: String) throws {
        if failing { throw SaveFailed() }
        saved.append(text)
    }
}

@Suite("Note autosave")
@MainActor
struct NoteAutosaverTests {
    private func makeAutosaver(_ log: SaveLog, original: String = "one") -> NoteAutosaver {
        NoteAutosaver(originalText: original, save: { try log.save($0) })
    }

    /// A note as the autosaver sees it: what is stored can also be appended
    /// to behind the editor's back, as a background retry does.
    private func makeStoredAutosaver(_ original: String) throws -> (NoteAutosaver, NoteService, UUID) {
        let service = NoteService()
        let id = try service.addEntry(rawText: original).id
        let autosaver = NoteAutosaver(
            originalText: original,
            load: { service.shownText(of: id) },
            save: { try service.updateEntry(id, text: $0) }
        )
        return (autosaver, service, id)
    }

    private func stored(_ service: NoteService) -> String? { service.allEntries().first?.rawText }

    @Test("text appended behind an untouched editor is picked up, not overwritten")
    func picksUpAppendedText() throws {
        let (autosaver, service, id) = try makeStoredAutosaver("one")
        _ = try service.appendToEntry(id, text: "two")

        #expect(autosaver.autosave("one") == "one two")
        #expect(stored(service) == "one two")
    }

    @Test("appended text and the user's own edit are both kept")
    func mergesAppendedTextWithEdit() throws {
        let (autosaver, service, id) = try makeStoredAutosaver("one")
        _ = try service.appendToEntry(id, text: "two")

        #expect(autosaver.autosave("zero one") == "zero one two")
        #expect(stored(service) == "zero one two")
        // Merged once only.
        #expect(autosaver.autosave("zero one two") == "zero one two")
        #expect(stored(service) == "zero one two")
    }

    @Test("appending under an article header keeps its blank line")
    func appendsUnderHeader() throws {
        let (autosaver, service, id) = try makeStoredAutosaver("# Title\n\n")
        _ = try service.appendToEntry(id, text: "two")

        #expect(autosaver.autosave("# Title\n\n") == "# Title\n\ntwo")
    }

    @Test("a note cleared in the editor still receives appended text")
    func appendsToClearedText() throws {
        let (autosaver, service, id) = try makeStoredAutosaver("one")
        _ = try service.appendToEntry(id, text: "two")

        #expect(autosaver.autosave("") == "two")
        #expect(stored(service) == "two")
    }

    @Test("a failed save after an append does not append it twice")
    func failedSaveDoesNotDuplicateAppendedText() {
        let log = SaveLog()
        let autosaver = NoteAutosaver(originalText: "one", load: { "one two" }, save: { try log.save($0) })

        log.failing = true
        let shown = autosaver.autosave("zero one")
        log.failing = false

        #expect(autosaver.autosave(shown) == "zero one two")
        #expect(log.saved == ["zero one two"])
    }

    @Test("changed text is saved")
    func savesChangedText() {
        let log = SaveLog()
        let autosaver = makeAutosaver(log)

        autosaver.autosave("one two")

        #expect(log.saved == ["one two"])
    }

    @Test("text that has not changed since the last save is not written again")
    func skipsUnchangedText() {
        let log = SaveLog()
        let autosaver = makeAutosaver(log)

        autosaver.autosave("one")
        autosaver.autosave("one two")
        autosaver.autosave("one two")

        #expect(log.saved == ["one two"])
    }

    @Test("blank text does not replace the note")
    func skipsBlankText() {
        let log = SaveLog()
        let autosaver = makeAutosaver(log)

        autosaver.autosave("  \n")

        #expect(log.saved.isEmpty)
    }

    @Test("a failed autosave is tried again on the next tick")
    func retriesAfterFailure() {
        let log = SaveLog()
        let autosaver = makeAutosaver(log)

        log.failing = true
        autosaver.autosave("one two")
        log.failing = false
        autosaver.autosave("one two")

        #expect(log.saved == ["one two"])
    }

    @Test("cancel puts back the text the note opened with")
    func revertRestoresOriginal() throws {
        let log = SaveLog()
        let autosaver = makeAutosaver(log)

        autosaver.autosave("one two")
        try autosaver.revert()

        #expect(log.saved == ["one two", "one"])
    }

    @Test("cancel writes nothing when nothing was autosaved")
    func revertWithoutAutosaveWritesNothing() throws {
        let log = SaveLog()
        let autosaver = makeAutosaver(log)

        try autosaver.revert()

        #expect(log.saved.isEmpty)
    }

    @Test("done saves the latest text")
    func commitSavesLatestText() throws {
        let log = SaveLog()
        let autosaver = makeAutosaver(log)

        autosaver.autosave("one two")
        try autosaver.commit("one two three")

        #expect(log.saved == ["one two", "one two three"])
    }

    @Test("done after undoing back to the opening text restores it")
    func commitAfterUndoingAutosavedEdit() throws {
        let log = SaveLog()
        let autosaver = makeAutosaver(log)

        autosaver.autosave("one two")
        try autosaver.commit("one")

        #expect(log.saved == ["one two", "one"])
    }

    @Test("a failed done reports the error and leaves the note open to edit")
    func commitFailureThrowsAndKeepsAutosaving() throws {
        let log = SaveLog()
        let autosaver = makeAutosaver(log)

        log.failing = true
        #expect(throws: SaveFailed.self) { try autosaver.commit("one two") }
        log.failing = false
        autosaver.autosave("one two")

        #expect(log.saved == ["one two"])
    }

    @Test("a tick during the closing animation cannot undo a cancel")
    func noAutosaveAfterRevert() throws {
        let log = SaveLog()
        let autosaver = makeAutosaver(log)

        autosaver.autosave("one two")
        try autosaver.revert()
        autosaver.autosave("one two")

        #expect(log.saved == ["one two", "one"])
    }

    @Test("deleting the note stops autosave, so closing the editor does not write it back")
    func noAutosaveAfterDelete() throws {
        let log = SaveLog()
        let autosaver = makeAutosaver(log)
        var deleted = false

        autosaver.autosave("one two")
        try autosaver.delete { deleted = true }
        autosaver.autosave("one two three")

        #expect(deleted)
        #expect(log.saved == ["one two"])
    }

    @Test("a failed delete reports the error and leaves the note open to edit")
    func deleteFailureThrowsAndKeepsAutosaving() throws {
        let log = SaveLog()
        let autosaver = makeAutosaver(log)

        #expect(throws: SaveFailed.self) { try autosaver.delete { throw SaveFailed() } }
        autosaver.autosave("one two")

        #expect(log.saved == ["one two"])
    }

    @Test("deleting a stored note removes it and a later tick does not fail on it")
    func deleteStoredNote() throws {
        let (autosaver, service, id) = try makeStoredAutosaver("one")

        try autosaver.delete { try service.deleteEntries([id]) }
        autosaver.autosave("one two")

        #expect(service.allEntries().isEmpty)
    }
}
