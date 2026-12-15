// One-way mirror of notes into a folder (iCloud Drive in the app): a
// folder per notebook, one numbered Markdown file per note, unchanged files
// untouched, and only files the mirror wrote itself are ever deleted.
//
// Run: xcodebuild test -scheme FonosApp -only-testing:FonosAppTests/NotesMirrorTests

import Testing
import Foundation
@testable import FonosApp

@Suite("Notes mirror")
final class NotesMirrorTests {
    private let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("NotesMirrorTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    /// Plain file system that can be told to fail removals or to report the
    /// manifest as unreadable.
    private struct FlakyFileSystem: MirrorFileSystem {
        var failRemoving: Set<String> = []
        var manifestUnreadable = false
        private let plain = PlainMirrorFileSystem()

        func exists(_ url: URL) -> Bool { plain.exists(url) }

        func contents(of url: URL) -> Data? {
            if manifestUnreadable, url.lastPathComponent == NotesMirror.manifestName { return nil }
            return plain.contents(of: url)
        }

        func write(_ data: Data, to url: URL) throws { try plain.write(data, to: url) }

        func remove(_ url: URL) throws {
            if failRemoving.contains(url.lastPathComponent) {
                throw CocoaError(.fileWriteNoPermission)
            }
            try plain.remove(url)
        }

        func removeDirectoryIfEmpty(_ url: URL) { plain.removeDirectoryIfEmpty(url) }
    }

    private var mirror: NotesMirror { NotesMirror(root: root) }

    private func note(_ text: String, id: UUID = UUID(), created: TimeInterval = 0) -> NotesMirror.Note {
        NotesMirror.Note(id: id, createdAt: Date(timeIntervalSince1970: created), markdown: text)
    }

    private func notebook(
        _ title: String,
        id: UUID = UUID(),
        created: TimeInterval = 0,
        notes: [NotesMirror.Note] = []
    ) -> NotesMirror.Notebook {
        NotesMirror.Notebook(
            id: id,
            baseName: title,
            createdAt: Date(timeIntervalSince1970: created),
            notes: notes
        )
    }

    /// Every file under the root, as sorted relative paths.
    private func files() throws -> [String] {
        let base = root.standardizedFileURL.path
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey])
        var paths: [String] = []
        while let url = enumerator?.nextObject() as? URL {
            let isDirectory = try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory ?? false
            let path = String(url.standardizedFileURL.path.dropFirst(base.count + 1))
            paths.append(isDirectory ? path + "/" : path)
        }
        return paths.sorted()
    }

    private func text(_ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    private func put(_ text: String, at path: String) throws {
        try PlainMirrorFileSystem().write(Data(text.utf8), to: root.appendingPathComponent(path))
    }

    @Test("writes one numbered file per note, oldest first, in a folder per notebook")
    func createsFiles() throws {
        let result = mirror.sync([
            notebook("Work", notes: [note("second", created: 2), note("first", created: 1)]),
            notebook("Ideas", created: 1, notes: [note("idea")]),
        ])
        #expect(result == NotesMirror.Result(written: 3))
        #expect(try files() == [
            ".fonos-mirror.json", "Ideas/", "Ideas/001.md", "Work/", "Work/001.md", "Work/002.md",
        ])
        #expect(try text("Work/001.md") == "first")
        #expect(try text("Work/002.md") == "second")
    }

    @Test("an identical second run writes nothing")
    func unchangedIsSkipped() throws {
        let books = [notebook("Work", notes: [note("a"), note("b", created: 1)])]
        mirror.sync(books)
        #expect(mirror.sync(books) == NotesMirror.Result(unchanged: 2))
    }

    @Test("an edited note is rewritten in place")
    func changedIsRewritten() throws {
        let id = UUID(), nb = UUID()
        mirror.sync([notebook("Work", id: nb, notes: [note("one", id: id)])])
        let result = mirror.sync([notebook("Work", id: nb, notes: [note("two", id: id)])])
        #expect(result == NotesMirror.Result(written: 1))
        #expect(try text("Work/001.md") == "two")
    }

    @Test("a new note takes the next number and older notes keep theirs")
    func newNoteGetsNextNumber() throws {
        let nb = UUID()
        let a = note("a", created: 1), b = note("b", created: 2)
        mirror.sync([notebook("Work", id: nb, notes: [a, b])])
        let result = mirror.sync([notebook("Work", id: nb, notes: [a, b, note("c", created: 3)])])
        #expect(result == NotesMirror.Result(written: 1, unchanged: 2))
        #expect(try text("Work/003.md") == "c")
    }

    @Test("deleting a note removes its file without renumbering the rest")
    func deletingNoteKeepsNumbers() throws {
        let nb = UUID()
        let a = note("a", created: 1), b = note("b", created: 2), c = note("c", created: 3)
        mirror.sync([notebook("Work", id: nb, notes: [a, b, c])])
        let result = mirror.sync([notebook("Work", id: nb, notes: [a, c])])
        #expect(result == NotesMirror.Result(deleted: 1, unchanged: 2))
        #expect(try files() == [".fonos-mirror.json", "Work/", "Work/001.md", "Work/003.md"])
        mirror.sync([notebook("Work", id: nb, notes: [a, c, note("d", created: 4)])])
        #expect(try text("Work/004.md") == "d")
    }

    @Test("renaming a notebook moves its notes, keeping their numbers")
    func renameMovesFolder() throws {
        let nb = UUID()
        let a = note("a", created: 1), b = note("b", created: 2)
        mirror.sync([notebook("Old", id: nb, notes: [a, b])])
        let result = mirror.sync([notebook("New", id: nb, notes: [a, b])])
        #expect(result == NotesMirror.Result(written: 2, deleted: 2))
        #expect(try files() == [".fonos-mirror.json", "New/", "New/001.md", "New/002.md"])
    }

    @Test("deleting a notebook removes its folder")
    func deleteNotebookRemovesFolder() throws {
        mirror.sync([notebook("Work", notes: [note("a")]), notebook("Ideas", created: 1, notes: [note("b")])])
        let result = mirror.sync([notebook("Ideas", created: 1, notes: [note("b")])])
        #expect(result.deleted == 1)
        #expect(try files() == [".fonos-mirror.json", "Ideas/", "Ideas/001.md"])
    }

    @Test("a notebook with no notes gets no folder")
    func emptyNotebookHasNoFolder() throws {
        #expect(mirror.sync([notebook("Empty")]) == NotesMirror.Result())
        #expect(try files() == [".fonos-mirror.json"])
    }

    @Test("same titles get numbered folders, stable across runs")
    func folderCollisionsAreNumbered() throws {
        let first = notebook("Work", created: 0, notes: [note("first")])
        let second = notebook("work", created: 1, notes: [note("second")])
        mirror.sync([second, first])
        #expect(try text("Work/001.md") == "first")
        #expect(try text("work (2)/001.md") == "second")
        #expect(mirror.sync([first, second]) == NotesMirror.Result(unchanged: 2))
    }

    @Test("a title starting with a dot does not make a hidden folder")
    func dotTitleIsVisible() throws {
        mirror.sync([notebook(".plan", notes: [note("a")])])
        #expect(try text("plan/001.md") == "a")
    }

    @Test("files the mirror did not write are never touched")
    func foreignFilesSurvive() throws {
        try put("mine", at: "Mine.md")
        try put("mine too", at: "Work/notes.md")
        mirror.sync([notebook("Work", notes: [note("a")])])
        mirror.sync([])
        #expect(try files() == [".fonos-mirror.json", "Mine.md", "Work/", "Work/notes.md"])
    }

    @Test("an existing file at a note's number is skipped, never overwritten")
    func foreignFileIsNotOverwritten() throws {
        try put("mine", at: "Work/001.md")
        let result = mirror.sync([notebook("Work", notes: [note("theirs")])])
        #expect(result == NotesMirror.Result(written: 1))
        #expect(try text("Work/001.md") == "mine")
        #expect(try text("Work/002.md") == "theirs")
        mirror.sync([])
        #expect(try files() == [".fonos-mirror.json", "Work/", "Work/001.md"])
    }

    @Test("a corrupt manifest is treated as empty")
    func corruptManifest() throws {
        try put("not json", at: NotesMirror.manifestName)
        let result = mirror.sync([notebook("Work", notes: [note("a")])])
        #expect(result == NotesMirror.Result(written: 1))
        #expect(try files() == [".fonos-mirror.json", "Work/", "Work/001.md"])
    }

    @Test("manifest entries pointing outside the folder are never deleted")
    func manifestCannotEscapeRoot() throws {
        let victimName = "victim-\(UUID().uuidString).md"
        let victim = root.deletingLastPathComponent().appendingPathComponent(victimName)
        try "keep".write(to: victim, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: victim) }
        try put("keep", at: "Work/.hidden.md")
        let manifest = #"{"a":"../\#(victimName)","b":"Work/../../\#(victimName)","c":"Work/.hidden.md","d":"/\#(victimName)"}"#
        try put(manifest, at: NotesMirror.manifestName)

        mirror.sync([])

        #expect(FileManager.default.fileExists(atPath: victim.path))
        #expect(try text("Work/.hidden.md") == "keep")
    }

    @Test("a delete that fails is retried on the next run")
    func failedDeleteIsRetried() throws {
        let nb = UUID(), a = note("a", created: 1), b = note("b", created: 2)
        mirror.sync([notebook("Work", id: nb, notes: [a, b])])
        let flaky = NotesMirror(root: root, fileSystem: FlakyFileSystem(failRemoving: ["002.md"]))
        let first = flaky.sync([notebook("Work", id: nb, notes: [a])])
        #expect(first == NotesMirror.Result(unchanged: 1, failed: 1))
        #expect(try files() == [".fonos-mirror.json", "Work/", "Work/001.md", "Work/002.md"])

        let second = mirror.sync([notebook("Work", id: nb, notes: [a])])
        #expect(second.deleted == 1)
        #expect(try files() == [".fonos-mirror.json", "Work/", "Work/001.md"])
    }

    @Test("an unreadable manifest aborts the sync without touching anything")
    func unreadableManifestAborts() throws {
        let nb = UUID(), id = UUID()
        mirror.sync([notebook("Work", id: nb, notes: [note("one", id: id)])])
        let manifestBefore = try text(NotesMirror.manifestName)

        let flaky = NotesMirror(root: root, fileSystem: FlakyFileSystem(manifestUnreadable: true))
        let result = flaky.sync([notebook("Work", id: nb, notes: [note("two", id: id), note("new")])])

        #expect(result == NotesMirror.Result(failed: 2))
        #expect(try files() == [".fonos-mirror.json", "Work/", "Work/001.md"])
        #expect(try text("Work/001.md") == "one")
        #expect(try text(NotesMirror.manifestName) == manifestBefore)
    }

    @Test("a lost manifest reclaims files whose content is identical")
    func lostManifestReclaimsIdenticalFiles() throws {
        let books = [notebook("Work", notes: [note("same", created: 1), note("same", created: 2)])]
        mirror.sync(books)
        try FileManager.default.removeItem(at: root.appendingPathComponent(NotesMirror.manifestName))

        let result = mirror.sync(books)

        #expect(result == NotesMirror.Result(unchanged: 2))
        #expect(try files() == [".fonos-mirror.json", "Work/", "Work/001.md", "Work/002.md"])
        #expect(try text(NotesMirror.manifestName).contains("Work/002.md"))
    }

    @Test("the old one-file-per-notebook layout is replaced")
    func migratesNotebookFiles() throws {
        let nb = UUID()
        try put("# Work\n\nold export", at: "Work.md")
        try put(#"{"\#(nb.uuidString)":"Work.md"}"#, at: NotesMirror.manifestName)

        let result = mirror.sync([notebook("Work", id: nb, notes: [note("a")])])

        #expect(result == NotesMirror.Result(written: 1, deleted: 1))
        #expect(try files() == [".fonos-mirror.json", "Work/", "Work/001.md"])
    }

    @Test("note filenames parse back to their numbers")
    func noteNumbers() {
        #expect(NotesMirror.noteFilename(7) == "007.md")
        #expect(NotesMirror.noteFilename(1234) == "1234.md")
        #expect(NotesMirror.noteNumber("007.md") == 7)
        #expect(NotesMirror.noteNumber("Work.md") == nil)
        #expect(NotesMirror.noteNumber(".md") == nil)
    }
}
