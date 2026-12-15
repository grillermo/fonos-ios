// One-way mirror of notes into a folder (iCloud Drive in the app): one
// numbered Markdown file per note at the root, unchanged files untouched,
// only files the mirror wrote itself are ever deleted, and the old
// folder-per-notebook layout is migrated to the root.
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

    private func note(
        _ text: String,
        id: UUID = UUID(),
        created: TimeInterval = 0,
        slug: String? = nil
    ) -> NotesMirror.Note {
        NotesMirror.Note(id: id, createdAt: Date(timeIntervalSince1970: created), markdown: text, slug: slug)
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

    @Test("writes one numbered file per note, oldest first, at the root")
    func createsFiles() throws {
        let result = mirror.sync([
            note("second", created: 2), note("first", created: 1), note("third", created: 3),
        ])
        #expect(result == NotesMirror.Result(written: 3))
        #expect(try files() == [".fonos-mirror.json", "001.md", "002.md", "003.md"])
        #expect(try text("001.md") == "first")
        #expect(try text("002.md") == "second")
        #expect(try text("003.md") == "third")
    }

    @Test("an identical second run writes nothing")
    func unchangedIsSkipped() throws {
        let notes = [note("a"), note("b", created: 1)]
        mirror.sync(notes)
        #expect(mirror.sync(notes) == NotesMirror.Result(unchanged: 2))
    }

    @Test("an edited note is rewritten in place")
    func changedIsRewritten() throws {
        let id = UUID()
        mirror.sync([note("one", id: id)])
        let result = mirror.sync([note("two", id: id)])
        #expect(result == NotesMirror.Result(written: 1))
        #expect(try text("001.md") == "two")
    }

    @Test("a new note takes the next number and older notes keep theirs")
    func newNoteGetsNextNumber() throws {
        let a = note("a", created: 1), b = note("b", created: 2)
        mirror.sync([a, b])
        let result = mirror.sync([a, b, note("c", created: 3)])
        #expect(result == NotesMirror.Result(written: 1, unchanged: 2))
        #expect(try text("003.md") == "c")
    }

    @Test("deleting a note removes its file without renumbering the rest")
    func deletingNoteKeepsNumbers() throws {
        let a = note("a", created: 1), b = note("b", created: 2), c = note("c", created: 3)
        mirror.sync([a, b, c])
        let result = mirror.sync([a, c])
        #expect(result == NotesMirror.Result(deleted: 1, unchanged: 2))
        #expect(try files() == [".fonos-mirror.json", "001.md", "003.md"])
        mirror.sync([a, c, note("d", created: 4)])
        #expect(try text("004.md") == "d")
    }

    @Test("no notes writes no note files")
    func noNotesWritesNothing() throws {
        #expect(mirror.sync([]) == NotesMirror.Result())
        #expect(try files() == [".fonos-mirror.json"])
    }

    @Test("files the mirror did not write are never touched")
    func foreignFilesSurvive() throws {
        try put("mine", at: "Mine.md")
        try put("mine too", at: "Work/notes.md")
        mirror.sync([note("a")])
        mirror.sync([])
        #expect(try files() == [".fonos-mirror.json", "Mine.md", "Work/", "Work/notes.md"])
    }

    @Test("an existing file at a note's number is skipped, never overwritten")
    func foreignFileIsNotOverwritten() throws {
        try put("mine", at: "001.md")
        let result = mirror.sync([note("theirs")])
        #expect(result == NotesMirror.Result(written: 1))
        #expect(try text("001.md") == "mine")
        #expect(try text("002.md") == "theirs")
        mirror.sync([])
        #expect(try files() == [".fonos-mirror.json", "001.md"])
    }

    @Test("a corrupt manifest is treated as empty")
    func corruptManifest() throws {
        try put("not json", at: NotesMirror.manifestName)
        let result = mirror.sync([note("a")])
        #expect(result == NotesMirror.Result(written: 1))
        #expect(try files() == [".fonos-mirror.json", "001.md"])
    }

    @Test("manifest entries pointing outside the folder are never deleted")
    func manifestCannotEscapeRoot() throws {
        let victimName = "victim-\(UUID().uuidString).md"
        let victim = root.deletingLastPathComponent().appendingPathComponent(victimName)
        try "keep".write(to: victim, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: victim) }
        try put("keep", at: "Work/.hidden.md")
        try put("keep", at: ".hidden.md")
        let manifest = #"{"a":"../\#(victimName)","b":"Work/../../\#(victimName)","c":"Work/.hidden.md","d":"/\#(victimName)","e":".hidden.md","f":"A/B/001.md"}"#
        try put(manifest, at: NotesMirror.manifestName)
        try put("keep", at: "A/B/001.md")

        mirror.sync([])

        #expect(FileManager.default.fileExists(atPath: victim.path))
        #expect(try text("Work/.hidden.md") == "keep")
        #expect(try text(".hidden.md") == "keep")
        #expect(try text("A/B/001.md") == "keep")
    }

    @Test("a delete that fails is retried on the next run")
    func failedDeleteIsRetried() throws {
        let a = note("a", created: 1), b = note("b", created: 2)
        mirror.sync([a, b])
        let flaky = NotesMirror(root: root, fileSystem: FlakyFileSystem(failRemoving: ["002.md"]))
        let first = flaky.sync([a])
        #expect(first == NotesMirror.Result(unchanged: 1, failed: 1))
        #expect(try files() == [".fonos-mirror.json", "001.md", "002.md"])

        let second = mirror.sync([a])
        #expect(second.deleted == 1)
        #expect(try files() == [".fonos-mirror.json", "001.md"])
    }

    @Test("an unreadable manifest aborts the sync without touching anything")
    func unreadableManifestAborts() throws {
        let id = UUID()
        mirror.sync([note("one", id: id)])
        let manifestBefore = try text(NotesMirror.manifestName)

        let flaky = NotesMirror(root: root, fileSystem: FlakyFileSystem(manifestUnreadable: true))
        let result = flaky.sync([note("two", id: id), note("new")])

        #expect(result == NotesMirror.Result(failed: 2))
        #expect(try files() == [".fonos-mirror.json", "001.md"])
        #expect(try text("001.md") == "one")
        #expect(try text(NotesMirror.manifestName) == manifestBefore)
    }

    @Test("a lost manifest reclaims files whose content is identical")
    func lostManifestReclaimsIdenticalFiles() throws {
        let notes = [note("same", created: 1), note("same", created: 2)]
        mirror.sync(notes)
        try FileManager.default.removeItem(at: root.appendingPathComponent(NotesMirror.manifestName))

        let result = mirror.sync(notes)

        #expect(result == NotesMirror.Result(unchanged: 2))
        #expect(try files() == [".fonos-mirror.json", "001.md", "002.md"])
        #expect(try text(NotesMirror.manifestName).contains("002.md"))
    }

    @Test("notes from the old folder-per-notebook layout move to the root, keeping their numbers")
    func migratesNotebookFolders() throws {
        let a = note("a", created: 1), b = note("b", created: 2), c = note("c", created: 3)
        try put("a", at: "Work/001.md")
        try put("b", at: "Work/002.md")
        try put("c", at: "Ideas/001.md")
        try put("mine", at: "Ideas/mine.md")
        let manifest = #"{"\#(a.id.uuidString)":"Work/001.md","\#(b.id.uuidString)":"Work/002.md","\#(c.id.uuidString)":"Ideas/001.md"}"#
        try put(manifest, at: NotesMirror.manifestName)

        let result = mirror.sync([a, b, c])

        // a and b keep 001 and 002; c's old 001 is taken by the older a, so it
        // gets the next free number. Work/ is emptied and removed; Ideas/ still
        // holds a file the mirror did not write, so it stays.
        #expect(result == NotesMirror.Result(written: 3, deleted: 3))
        #expect(try files() == [
            ".fonos-mirror.json", "001.md", "002.md", "003.md", "Ideas/", "Ideas/mine.md",
        ])
        #expect(try text("001.md") == "a")
        #expect(try text("002.md") == "b")
        #expect(try text("003.md") == "c")
        #expect(mirror.sync([a, b, c]) == NotesMirror.Result(unchanged: 3))
    }

    @Test("a note from an old subfolder keeps a number with gaps below it")
    func migratedNumberKeepsGap() throws {
        let old = note("old", created: 2)
        try put("old", at: "Work/005.md")
        try put(#"{"\#(old.id.uuidString)":"Work/005.md"}"#, at: NotesMirror.manifestName)

        let result = mirror.sync([note("newer", created: 3), old])

        #expect(result == NotesMirror.Result(written: 2, deleted: 1))
        #expect(try files() == [".fonos-mirror.json", "005.md", "006.md"])
        #expect(try text("005.md") == "old")
        #expect(try text("006.md") == "newer")
    }

    @Test("the old one-file-per-notebook layout is replaced")
    func migratesNotebookFiles() throws {
        try put("# Work\n\nold export", at: "Work.md")
        try put(#"{"\#(UUID().uuidString)":"Work.md"}"#, at: NotesMirror.manifestName)

        let result = mirror.sync([note("a")])

        #expect(result == NotesMirror.Result(written: 1, deleted: 1))
        #expect(try files() == [".fonos-mirror.json", "001.md"])
    }

    @Test("note filenames parse back to their numbers")
    func noteNumbers() {
        #expect(NotesMirror.noteFilename(7) == "007.md")
        #expect(NotesMirror.noteFilename(1234) == "1234.md")
        #expect(NotesMirror.noteNumber("007.md") == 7)
        #expect(NotesMirror.noteNumber("Work.md") == nil)
        #expect(NotesMirror.noteNumber(".md") == nil)
    }

    // MARK: - Slug filenames (article notes)

    @Test("slugify folds accents, lowercases and joins words with single dashes")
    func slugifyBasics() {
        #expect(NotesMirror.slugify("Café Crème: ¿Qué pasó?") == "cafe-creme-que-paso")
        #expect(NotesMirror.slugify("  Hello,   World!!! ") == "hello-world")
        #expect(NotesMirror.slugify("Ñandú 2026") == "nandu-2026")
        #expect(NotesMirror.slugify("--Already-Slugged--") == "already-slugged")
    }

    @Test("slugify gives nil when nothing usable is left")
    func slugifyEmpty() {
        #expect(NotesMirror.slugify("") == nil)
        #expect(NotesMirror.slugify("   ") == nil)
        #expect(NotesMirror.slugify("!!! ??? ***") == nil)
        #expect(NotesMirror.slugify("日本語") == nil)
    }

    @Test("slugify cuts long titles without leaving a trailing dash")
    func slugifyTruncates() {
        let long = String(repeating: "a", count: 79) + " bcd"
        #expect(NotesMirror.slugify(long) == String(repeating: "a", count: 79))
        #expect((NotesMirror.slugify(String(repeating: "word ", count: 40))?.count ?? 0) <= 80)
        #expect(NotesMirror.slugify("abcdef", maxLength: 3) == "abc")
    }

    @Test("a note with a slug is written as <slug>.md, beside numbered notes")
    func slugNoteFilename() throws {
        let result = mirror.sync([
            note("plain", created: 1),
            note("# Article", created: 2, slug: "my-article"),
            note("plain 2", created: 3),
        ])
        #expect(result == NotesMirror.Result(written: 3))
        #expect(try files() == [".fonos-mirror.json", "001.md", "002.md", "my-article.md"])
        #expect(try text("my-article.md") == "# Article")
        #expect(try text("002.md") == "plain 2")
    }

    @Test("two notes with the same slug get -2, the oldest keeps the plain name")
    func slugCollision() throws {
        mirror.sync([
            note("newer", created: 2, slug: "same"),
            note("older", created: 1, slug: "same"),
        ])
        #expect(try text("same.md") == "older")
        #expect(try text("same-2.md") == "newer")
    }

    @Test("a slug note keeps its filename across runs and edits")
    func slugIsStable() throws {
        let id = UUID()
        mirror.sync([note("one", id: id, slug: "post")])
        let result = mirror.sync([note("two", id: id, slug: "post")])
        #expect(result == NotesMirror.Result(written: 1))
        #expect(try files() == [".fonos-mirror.json", "post.md"])
        #expect(try text("post.md") == "two")
    }

    @Test("an unowned file at the slug's name is never overwritten")
    func slugSkipsForeignFile() throws {
        try put("mine", at: "post.md")
        mirror.sync([note("note", slug: "post")])
        #expect(try text("post.md") == "mine")
        #expect(try text("post-2.md") == "note")
    }

    @Test("two slugged notes never share a name that differs only in case")
    func slugCaseInsensitive() throws {
        let first = UUID(), second = UUID()
        // An older manifest gave the first note "Post.md".
        mirror.sync([note("first", id: first, created: 1, slug: "Post")])
        mirror.sync([
            note("first", id: first, created: 1, slug: "Post"),
            note("second", id: second, created: 2, slug: "post"),
        ])
        #expect(try text("Post.md") == "first")
        #expect(try text("post-2.md") == "second")
    }

    @Test("a slug that looks like a number does not collide with numbered notes")
    func numericSlug() throws {
        mirror.sync([note("article", created: 1, slug: "001"), note("plain", created: 2)])
        #expect(try text("001.md") == "article")
        #expect(try text("002.md") == "plain")
    }

    @Test("a note whose title arrives later moves from its number to its slug")
    func backfilledSlugMovesNote() throws {
        let id = UUID()
        let plain = note("plain", created: 1)
        mirror.sync([plain, note("article", id: id, created: 2)])

        let result = mirror.sync([plain, note("article", id: id, created: 2, slug: "my-article")])

        #expect(result == NotesMirror.Result(written: 1, deleted: 1, unchanged: 1))
        #expect(try files() == [".fonos-mirror.json", "001.md", "my-article.md"])
        #expect(try text("my-article.md") == "article")
    }

    @Test("a numeric title does not advance the numbering of plain notes")
    func numericSlugDoesNotAdvanceNumbering() throws {
        let article = note("article", created: 1, slug: "1984")
        mirror.sync([article])

        mirror.sync([article, note("plain", created: 2)])

        #expect(try files() == [".fonos-mirror.json", "001.md", "1984.md"])
    }

    @Test("a note with a numeric slug keeps its file across runs")
    func numericSlugIsStable() throws {
        let notes = [note("article", created: 1, slug: "001"), note("plain", created: 2)]
        mirror.sync(notes)
        #expect(mirror.sync(notes) == NotesMirror.Result(unchanged: 2))
        #expect(try files() == [".fonos-mirror.json", "001.md", "002.md"])
    }

    @Test(
        "a corrupt manifest cannot direct a slug note into another file",
        arguments: ["photo.jpg", NotesMirror.manifestName, ".hidden.md"]
    )
    func slugNoteIgnoresUnsafeManifestPath(path: String) throws {
        let id = UUID()
        let manifest = #"{"\#(id.uuidString)":"\#(path)"}"#
        if path != NotesMirror.manifestName { try put("keep", at: path) }
        try put(manifest, at: NotesMirror.manifestName)

        mirror.sync([note("article", id: id, slug: "post")])

        #expect(try text("post.md") == "article")
        if path != NotesMirror.manifestName { #expect(try text(path) == "keep") }
    }

    // MARK: - iCloud snapshot

    @Test("an article note is mirrored under the slug of its title")
    func iCloudSnapshotUsesTitleSlug() {
        let entry = NoteEntry(
            rawText: "# Café Crème\nhttps://example.com/a\n\n",
            sourceURL: "https://example.com/a",
            sourceTitle: "Café Crème"
        )
        let mirrored = ICloudNotesSync.mirrorNote(for: entry)
        #expect(mirrored.id == entry.id)
        #expect(mirrored.slug == "cafe-creme")
        #expect(mirrored.markdown == "# Café Crème\nhttps://example.com/a\n\n")
    }

    @Test("an ordinary note is mirrored without a slug")
    func iCloudSnapshotPlainNote() {
        let mirrored = ICloudNotesSync.mirrorNote(for: NoteEntry(rawText: "hello"))
        #expect(mirrored.slug == nil)
        #expect(mirrored.markdown == "hello\n")
    }
}
