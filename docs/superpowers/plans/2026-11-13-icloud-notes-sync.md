# iCloud Notes Sync Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use subagent-driven-development (recommended) or executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Mirror every notebook as one Markdown file into the iCloud Drive "Fonos" folder, automatically, so it can be opened on the Mac.

**Architecture:** A pure `NotesMirror` writes `<title>.md` files into a directory, skipping unchanged files and deleting only files it wrote (tracked in `.fonos-mirror.json`). `ICloudNotesSync` (main actor) resolves the iCloud ubiquity container, snapshots notebooks via `NoteService.exportMarkdown`, and runs the mirror off-main with `NSFileCoordinator`. It is debounced 2 s after any SwiftData save, and also runs on launch and on foreground. One-way: the phone is the source of truth.

**Tech Stack:** Swift 6, SwiftUI, SwiftData, Foundation (`NSFileCoordinator`, ubiquity containers), Swift Testing. No third-party dependencies.

**Spec:** `docs/superpowers/specs/2026-11-13-icloud-notes-sync-design.md`

**Repo facts the engineer needs:**
- The Xcode project does NOT use synchronized folders: every new `.swift` file must be registered in `FonosApp.xcodeproj/project.pbxproj` (PBXBuildFile, PBXFileReference, group child, Sources phase). Each task gives the exact Ruby snippet.
- Simulator available here: `iPhone 16e`. Test command pattern:
  `xcodebuild test -project FonosApp.xcodeproj -scheme FonosApp -destination 'platform=iOS Simulator,name=iPhone 16e' -only-testing:FonosAppTests/<Suite>`
- `NoteService` is `@MainActor`, so its statics (`sanitizedFilename`) can't be called from nonisolated code. Snapshots are therefore built on the main actor and carry the already-sanitized `baseName`.
- `docs/` is gitignored; never `git add` it.

---

## File Structure

| File | Responsibility |
|---|---|
| Create `FonosApp/Services/NotesMirror.swift` | `MirrorFileSystem` protocol, `PlainMirrorFileSystem`, `NotesMirror` (filename assignment, write-if-changed, manifest, owned-file deletion). No iCloud, no SwiftData. |
| Create `FonosApp/Services/ICloudNotesSync.swift` | `CoordinatedMirrorFileSystem` (NSFileCoordinator) and `ICloudNotesSync` (container lookup, snapshots, debounce, triggers). |
| Create `FonosAppTests/NotesMirrorTests.swift` | Swift Testing suite for `NotesMirror` against a temp dir. |
| Modify `FonosApp/FonosApp.swift` | Create/start `ICloudNotesSync`, trigger on `scenePhase == .active`. |
| Modify `FonosApp/Resources/FonosApp.entitlements` | iCloud Documents container entitlements. |
| Modify `FonosApp/Resources/Info.plist` | `NSUbiquitousContainers` so the folder is public as "Fonos". |
| Modify `scripts/deploy/ipa_builder.rb:3-10` | Document the new portal prerequisite. |
| Modify `FonosApp.xcodeproj/project.pbxproj` | Register the three new files. |

---

### Task 1: `NotesMirror` with tests

**Files:**
- Create: `FonosAppTests/NotesMirrorTests.swift`
- Create: `FonosApp/Services/NotesMirror.swift`
- Modify: `FonosApp.xcodeproj/project.pbxproj`

- [ ] **Step 1: Write the failing tests**

Create `FonosAppTests/NotesMirrorTests.swift`:

```swift
// One-way mirror of notebooks into a folder (iCloud Drive in the app):
// one Markdown file per notebook, unchanged files untouched, and only
// files the mirror wrote itself are ever deleted.
//
// Run: xcodebuild test -scheme FonosApp -only-testing:FonosAppTests/NotesMirrorTests

import Testing
import Foundation
@testable import FonosApp

@Suite("Notes mirror")
struct NotesMirrorTests {
    private let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("NotesMirrorTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private var mirror: NotesMirror { NotesMirror(root: root) }

    private func notebook(
        _ title: String,
        id: UUID = UUID(),
        created: TimeInterval = 0,
        markdown: String? = nil
    ) -> NotesMirror.Notebook {
        NotesMirror.Notebook(
            id: id,
            baseName: title,
            createdAt: Date(timeIntervalSince1970: created),
            markdown: markdown ?? "# \(title)\n"
        )
    }

    private func files() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
    }

    private func text(_ name: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)
    }

    @Test("writes one markdown file per notebook plus a manifest")
    func createsFiles() throws {
        let result = mirror.sync([
            notebook("Work", markdown: "# Work\nhello"),
            notebook("Ideas", created: 1),
        ])
        #expect(result == NotesMirror.Result(written: 2))
        #expect(try files() == [".fonos-mirror.json", "Ideas.md", "Work.md"])
        #expect(try text("Work.md") == "# Work\nhello")
    }

    @Test("an identical second run writes nothing")
    func unchangedIsSkipped() throws {
        let books = [notebook("Work")]
        mirror.sync(books)
        let result = mirror.sync(books)
        #expect(result == NotesMirror.Result(unchanged: 1))
    }

    @Test("changed content is rewritten")
    func changedIsRewritten() throws {
        let id = UUID()
        mirror.sync([notebook("Work", id: id, markdown: "one")])
        let result = mirror.sync([notebook("Work", id: id, markdown: "two")])
        #expect(result == NotesMirror.Result(written: 1))
        #expect(try text("Work.md") == "two")
    }

    @Test("renaming a notebook replaces its file")
    func renameReplacesFile() throws {
        let id = UUID()
        mirror.sync([notebook("Old", id: id)])
        let result = mirror.sync([notebook("New", id: id)])
        #expect(result == NotesMirror.Result(written: 1, deleted: 1))
        #expect(try files() == [".fonos-mirror.json", "New.md"])
    }

    @Test("deleting a notebook removes its file")
    func deleteRemovesFile() throws {
        mirror.sync([notebook("Work"), notebook("Ideas", created: 1)])
        let result = mirror.sync([notebook("Ideas", created: 1)])
        #expect(result.deleted == 1)
        #expect(try files() == [".fonos-mirror.json", "Ideas.md"])
    }

    @Test("same titles get numbered suffixes, stable across runs")
    func collisionsAreNumbered() throws {
        let first = notebook("Work", created: 0, markdown: "first")
        let second = notebook("work", created: 1, markdown: "second")
        mirror.sync([second, first])
        #expect(try files() == [".fonos-mirror.json", "Work.md", "work (2).md"])
        #expect(try text("Work.md") == "first")
        #expect(try text("work (2).md") == "second")
        #expect(mirror.sync([first, second]) == NotesMirror.Result(unchanged: 2))
    }

    @Test("files the mirror did not write are never touched")
    func foreignFilesSurvive() throws {
        try "mine".write(to: root.appendingPathComponent("Mine.md"), atomically: true, encoding: .utf8)
        mirror.sync([notebook("Work")])
        mirror.sync([])
        #expect(try files() == [".fonos-mirror.json", "Mine.md"])
        #expect(try text("Mine.md") == "mine")
    }

    @Test("a corrupt manifest is treated as empty")
    func corruptManifest() throws {
        try "not json".write(to: root.appendingPathComponent(".fonos-mirror.json"), atomically: true, encoding: .utf8)
        try "mine".write(to: root.appendingPathComponent("Mine.md"), atomically: true, encoding: .utf8)
        let result = mirror.sync([notebook("Work")])
        #expect(result == NotesMirror.Result(written: 1))
        #expect(try files() == [".fonos-mirror.json", "Mine.md", "Work.md"])
    }

    @Test("manifest entries pointing outside the folder are never deleted")
    func manifestCannotEscapeRoot() throws {
        let victimName = "victim-\(UUID().uuidString).md"
        let victim = root.deletingLastPathComponent().appendingPathComponent(victimName)
        try "keep".write(to: victim, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: victim) }
        let manifest = #"{"\#(UUID().uuidString)":"../\#(victimName)"}"#
        try manifest.write(to: root.appendingPathComponent(".fonos-mirror.json"), atomically: true, encoding: .utf8)

        mirror.sync([])

        #expect(FileManager.default.fileExists(atPath: victim.path))
    }
}
```

- [ ] **Step 2: Register the test file in the project**

```bash
ruby - <<'RUBY'
path = "FonosApp.xcodeproj/project.pbxproj"
s = File.read(path)
def add_after(s, anchor, line)
  raise "anchor not unique: #{anchor}" unless s.scan(anchor).size == 1
  s.sub!(/^.*#{Regexp.escape(anchor)}.*\n/) { |m| m + line + "\n" }
end
add_after(s, "A1F0A5E0C3D94B7E8A10B002 /* NoteAutosaverTests.swift in Sources */ = {isa",
  "\t\t1C10D5000000000000000006 /* NotesMirrorTests.swift in Sources */ = {isa = PBXBuildFile; fileRef = 1C10D5000000000000000005 /* NotesMirrorTests.swift */; };")
add_after(s, "A1F0A5E0C3D94B7E8A10B001 /* NoteAutosaverTests.swift */ = {isa",
  "\t\t1C10D5000000000000000005 /* NotesMirrorTests.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = NotesMirrorTests.swift; sourceTree = \"<group>\"; };")
add_after(s, "\t\t\t\tA1F0A5E0C3D94B7E8A10B001 /* NoteAutosaverTests.swift */,",
  "\t\t\t\t1C10D5000000000000000005 /* NotesMirrorTests.swift */,")
add_after(s, "\t\t\t\tA1F0A5E0C3D94B7E8A10B002 /* NoteAutosaverTests.swift in Sources */,",
  "\t\t\t\t1C10D5000000000000000006 /* NotesMirrorTests.swift in Sources */,")
File.write(path, s)
RUBY
```

- [ ] **Step 3: Run the tests to verify they fail**

```bash
xcodebuild test -project FonosApp.xcodeproj -scheme FonosApp -destination 'platform=iOS Simulator,name=iPhone 16e' -only-testing:FonosAppTests/NotesMirrorTests 2>&1 | tail -20
```

Expected: build FAILS with `cannot find 'NotesMirror' in scope`.

- [ ] **Step 4: Write the implementation**

Create `FonosApp/Services/NotesMirror.swift`:

```swift
import Foundation

/// The file operations `NotesMirror` needs. The iCloud adapter swaps in
/// coordinated versions; tests use the plain one against a temp directory.
protocol MirrorFileSystem: Sendable {
    /// The file's bytes, or nil when it does not exist or can't be read.
    func contents(of url: URL) -> Data?
    /// Writes atomically, creating the parent directory when needed.
    func write(_ data: Data, to url: URL) throws
    /// Removes the file; a file that is already gone is not an error.
    func remove(_ url: URL) throws
}

struct PlainMirrorFileSystem: MirrorFileSystem {
    func contents(of url: URL) -> Data? {
        try? Data(contentsOf: url)
    }

    func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url, options: .atomic)
    }

    func remove(_ url: URL) throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            return
        }
    }
}

/// One-way mirror of notebooks into a folder: one `<title>.md` per notebook.
///
/// The phone is the source of truth. Files whose bytes already match are left
/// alone. Files for renamed or deleted notebooks are removed, but only files
/// this mirror wrote, as recorded in a hidden manifest. Anything else in the
/// folder is never touched.
struct NotesMirror: Sendable {
    struct Notebook: Sendable, Equatable {
        let id: UUID
        /// Filesystem-safe title without extension (`NoteService.sanitizedFilename`).
        let baseName: String
        let createdAt: Date
        let markdown: String
    }

    struct Result: Sendable, Equatable {
        var written = 0
        var deleted = 0
        var unchanged = 0
        var failed = 0
    }

    static let manifestName = ".fonos-mirror.json"

    let root: URL
    let fileSystem: any MirrorFileSystem

    init(root: URL, fileSystem: any MirrorFileSystem = PlainMirrorFileSystem()) {
        self.root = root
        self.fileSystem = fileSystem
    }

    /// Assigns each notebook a filename, oldest first, so a later notebook with
    /// the same (case-insensitive) title gets `<name> (2).md` and keeps it.
    static func assignFilenames(_ notebooks: [Notebook]) -> [UUID: String] {
        let ordered = notebooks.sorted {
            ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString)
        }
        var taken = Set<String>()
        var names: [UUID: String] = [:]
        for notebook in ordered {
            var name = "\(notebook.baseName).md"
            var suffix = 2
            while taken.contains(name.lowercased()) {
                name = "\(notebook.baseName) (\(suffix)).md"
                suffix += 1
            }
            taken.insert(name.lowercased())
            names[notebook.id] = name
        }
        return names
    }

    @discardableResult
    func sync(_ notebooks: [Notebook]) -> Result {
        var result = Result()
        let previous = readManifest()
        let assigned = Self.assignFilenames(notebooks)
        var manifest: [String: String] = [:]

        for notebook in notebooks {
            guard let name = assigned[notebook.id] else { continue }
            let key = notebook.id.uuidString
            let url = root.appendingPathComponent(name)
            let data = Data(notebook.markdown.utf8)
            if fileSystem.contents(of: url) == data {
                result.unchanged += 1
                manifest[key] = name
                continue
            }
            do {
                try fileSystem.write(data, to: url)
                result.written += 1
                manifest[key] = name
            } catch {
                result.failed += 1
                // Keep owning the old file so it is neither orphaned nor deleted.
                if let old = previous[key] { manifest[key] = old }
            }
        }

        let kept = Set(manifest.values.map { $0.lowercased() })
        for (key, name) in previous where !kept.contains(name.lowercased()) {
            guard Self.isSafeFilename(name) else { continue }
            do {
                try fileSystem.remove(root.appendingPathComponent(name))
                result.deleted += 1
            } catch {
                result.failed += 1
                // Retry the delete on the next run.
                if manifest[key] == nil { manifest[key] = name }
            }
        }

        writeManifest(manifest)
        return result
    }

    /// A manifest may be corrupt or edited by hand; only plain `.md` names
    /// directly inside the root are ever deleted.
    static func isSafeFilename(_ name: String) -> Bool {
        !name.contains("/") && !name.hasPrefix(".") && name.lowercased().hasSuffix(".md")
    }

    private var manifestURL: URL { root.appendingPathComponent(Self.manifestName) }

    private func readManifest() -> [String: String] {
        guard let data = fileSystem.contents(of: manifestURL),
              let manifest = try? JSONDecoder().decode([String: String].self, from: data)
        else { return [:] }
        return manifest
    }

    private func writeManifest(_ manifest: [String: String]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(manifest),
              fileSystem.contents(of: manifestURL) != data
        else { return }
        try? fileSystem.write(data, to: manifestURL)
    }
}
```

- [ ] **Step 5: Register the source file in the project**

```bash
ruby - <<'RUBY'
path = "FonosApp.xcodeproj/project.pbxproj"
s = File.read(path)
def add_after(s, anchor, line)
  raise "anchor not unique: #{anchor}" unless s.scan(anchor).size == 1
  s.sub!(/^.*#{Regexp.escape(anchor)}.*\n/) { |m| m + line + "\n" }
end
add_after(s, "A1F0A5E0C3D94B7E8A10B004 /* NoteAutosaver.swift in Sources */ = {isa",
  "\t\t1C10D5000000000000000002 /* NotesMirror.swift in Sources */ = {isa = PBXBuildFile; fileRef = 1C10D5000000000000000001 /* NotesMirror.swift */; };")
add_after(s, "A1F0A5E0C3D94B7E8A10B003 /* NoteAutosaver.swift */ = {isa",
  "\t\t1C10D5000000000000000001 /* NotesMirror.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = NotesMirror.swift; sourceTree = \"<group>\"; };")
add_after(s, "\t\t\t\tA1F0A5E0C3D94B7E8A10B003 /* NoteAutosaver.swift */,",
  "\t\t\t\t1C10D5000000000000000001 /* NotesMirror.swift */,")
add_after(s, "\t\t\t\tA1F0A5E0C3D94B7E8A10B004 /* NoteAutosaver.swift in Sources */,",
  "\t\t\t\t1C10D5000000000000000002 /* NotesMirror.swift in Sources */,")
File.write(path, s)
RUBY
```

- [ ] **Step 6: Run the tests to verify they pass**

```bash
xcodebuild test -project FonosApp.xcodeproj -scheme FonosApp -destination 'platform=iOS Simulator,name=iPhone 16e' -only-testing:FonosAppTests/NotesMirrorTests 2>&1 | tail -20
```

Expected: `** TEST SUCCEEDED **`, 9 tests in "Notes mirror" passed.

- [ ] **Step 7: Commit**

```bash
git add FonosApp/Services/NotesMirror.swift FonosAppTests/NotesMirrorTests.swift FonosApp.xcodeproj/project.pbxproj
git commit -m "feat(notes): add NotesMirror, a one-way Markdown folder mirror

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 2: `ICloudNotesSync` adapter

**Files:**
- Create: `FonosApp/Services/ICloudNotesSync.swift`
- Modify: `FonosApp.xcodeproj/project.pbxproj`

- [ ] **Step 1: Write the adapter**

Create `FonosApp/Services/ICloudNotesSync.swift`:

```swift
import Foundation
import SwiftData
import os

private let syncLog = Logger(subsystem: "com.fonos.ios", category: "ICloudNotesSync")

/// `MirrorFileSystem` that goes through `NSFileCoordinator`, as Apple requires
/// for files inside an iCloud ubiquity container.
struct CoordinatedMirrorFileSystem: MirrorFileSystem {
    private let plain = PlainMirrorFileSystem()

    func contents(of url: URL) -> Data? {
        var data: Data?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { url in
            data = plain.contents(of: url)
        }
        return data
    }

    func write(_ data: Data, to url: URL) throws {
        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { url in
            do { try plain.write(data, to: url) } catch { writeError = error }
        }
        if let coordinationError { throw coordinationError }
        if let writeError { throw writeError }
    }

    func remove(_ url: URL) throws {
        var coordinationError: NSError?
        var removeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &coordinationError) { url in
            do { try plain.remove(url) } catch { removeError = error }
        }
        if let coordinationError { throw coordinationError }
        if let removeError { throw removeError }
    }
}

/// Keeps iCloud Drive → Fonos in step with the notebooks, one `.md` per
/// notebook. One-way and always on: when iCloud Drive is unavailable it logs
/// once and does nothing. Failures never reach the UI or note saving.
@MainActor
final class ICloudNotesSync {
    nonisolated static let containerID = "iCloud.me.chiq.fonos"

    private let modelContainer: ModelContainer
    private let debounce: Duration
    private lazy var noteService = NoteService(modelContainer: modelContainer)

    private var pending: Task<Void, Never>?
    private var saveObserver: NSObjectProtocol?
    private var isRunning = false
    private var rerunRequested = false
    private var documentsURL: URL?
    private var loggedUnavailable = false

    init(modelContainer: ModelContainer, debounce: Duration = .seconds(2)) {
        self.modelContainer = modelContainer
        self.debounce = debounce
    }

    /// Observes SwiftData saves and runs a first sync.
    func start() {
        guard saveObserver == nil else { return }
        saveObserver = NotificationCenter.default.addObserver(
            forName: ModelContext.didSave, object: nil, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in self?.schedule() }
        }
        schedule()
    }

    /// Runs a sync `debounce` from now, replacing any pending one.
    func schedule() {
        pending?.cancel()
        pending = Task { [weak self, debounce] in
            try? await Task.sleep(for: debounce)
            guard !Task.isCancelled else { return }
            await self?.run()
        }
    }

    private func run() async {
        guard !isRunning else {
            rerunRequested = true
            return
        }
        isRunning = true
        repeat {
            rerunRequested = false
            await mirrorOnce()
        } while rerunRequested
        isRunning = false
    }

    private func mirrorOnce() async {
        guard let root = await resolveDocumentsURL() else {
            if !loggedUnavailable {
                syncLog.info("iCloud Drive unavailable; notes are not mirrored")
                loggedUnavailable = true
            }
            return
        }
        let notebooks = snapshot()
        let result = await Task.detached(priority: .utility) {
            NotesMirror(root: root, fileSystem: CoordinatedMirrorFileSystem()).sync(notebooks)
        }.value
        syncLog.info("""
            Notes mirrored: \(result.written) written, \(result.deleted) deleted, \
            \(result.unchanged) unchanged, \(result.failed) failed
            """)
    }

    /// `url(forUbiquityContainerIdentifier:)` can block, so it runs off-main.
    private func resolveDocumentsURL() async -> URL? {
        if let documentsURL { return documentsURL }
        let url = await Task.detached(priority: .utility) {
            FileManager.default
                .url(forUbiquityContainerIdentifier: ICloudNotesSync.containerID)?
                .appendingPathComponent("Documents", isDirectory: true)
        }.value
        documentsURL = url
        return url
    }

    private func snapshot() -> [NotesMirror.Notebook] {
        noteService.allNotebooks().map { notebook in
            NotesMirror.Notebook(
                id: notebook.id,
                baseName: NoteService.sanitizedFilename(notebook.title),
                createdAt: notebook.createdAt,
                markdown: noteService.exportMarkdown(
                    notebook: notebook,
                    entries: noteService.entriesForNotebook(notebook.id)
                )
            )
        }
    }
}
```

- [ ] **Step 2: Register it in the project**

```bash
ruby - <<'RUBY'
path = "FonosApp.xcodeproj/project.pbxproj"
s = File.read(path)
def add_after(s, anchor, line)
  raise "anchor not unique: #{anchor}" unless s.scan(anchor).size == 1
  s.sub!(/^.*#{Regexp.escape(anchor)}.*\n/) { |m| m + line + "\n" }
end
add_after(s, "1C10D5000000000000000002 /* NotesMirror.swift in Sources */ = {isa",
  "\t\t1C10D5000000000000000004 /* ICloudNotesSync.swift in Sources */ = {isa = PBXBuildFile; fileRef = 1C10D5000000000000000003 /* ICloudNotesSync.swift */; };")
add_after(s, "1C10D5000000000000000001 /* NotesMirror.swift */ = {isa",
  "\t\t1C10D5000000000000000003 /* ICloudNotesSync.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = ICloudNotesSync.swift; sourceTree = \"<group>\"; };")
add_after(s, "\t\t\t\t1C10D5000000000000000001 /* NotesMirror.swift */,",
  "\t\t\t\t1C10D5000000000000000003 /* ICloudNotesSync.swift */,")
add_after(s, "\t\t\t\t1C10D5000000000000000002 /* NotesMirror.swift in Sources */,",
  "\t\t\t\t1C10D5000000000000000004 /* ICloudNotesSync.swift in Sources */,")
File.write(path, s)
RUBY
```

- [ ] **Step 3: Build**

```bash
xcodebuild build -project FonosApp.xcodeproj -scheme FonosApp -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO 2>&1 | grep -E "error|warning: .*ICloudNotesSync|BUILD" | tail -20
```

Expected: `** BUILD SUCCEEDED **`, with no errors or concurrency warnings in `ICloudNotesSync.swift`. If `ModelContext.didSave` is not found, confirm the name in the SwiftData docs (ctx7) and use the documented one.

- [ ] **Step 4: Commit**

```bash
git add FonosApp/Services/ICloudNotesSync.swift FonosApp.xcodeproj/project.pbxproj
git commit -m "feat(notes): add ICloudNotesSync, the iCloud Drive adapter for NotesMirror

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 3: iCloud entitlements and public folder

**Files:**
- Modify: `FonosApp/Resources/FonosApp.entitlements`
- Modify: `FonosApp/Resources/Info.plist`
- Modify: `scripts/deploy/ipa_builder.rb:3-10`

- [ ] **Step 1: Add the iCloud Documents entitlements (main app only)**

```bash
E=FonosApp/Resources/FonosApp.entitlements
/usr/libexec/PlistBuddy \
  -c "Add :com.apple.developer.icloud-container-identifiers array" \
  -c "Add :com.apple.developer.icloud-container-identifiers:0 string iCloud.me.chiq.fonos" \
  -c "Add :com.apple.developer.ubiquity-container-identifiers array" \
  -c "Add :com.apple.developer.ubiquity-container-identifiers:0 string iCloud.me.chiq.fonos" \
  -c "Add :com.apple.developer.icloud-services array" \
  -c "Add :com.apple.developer.icloud-services:0 string CloudDocuments" \
  "$E"
plutil -lint "$E" && cat "$E"
```

Expected: `OK` and the three new keys next to the existing App Group and keychain keys.

- [ ] **Step 2: Make the container's Documents folder public as "Fonos"**

```bash
P=FonosApp/Resources/Info.plist
/usr/libexec/PlistBuddy \
  -c "Add :NSUbiquitousContainers dict" \
  -c "Add :NSUbiquitousContainers:iCloud.me.chiq.fonos dict" \
  -c "Add :NSUbiquitousContainers:iCloud.me.chiq.fonos:NSUbiquitousContainerIsDocumentScopePublic bool true" \
  -c "Add :NSUbiquitousContainers:iCloud.me.chiq.fonos:NSUbiquitousContainerName string Fonos" \
  -c "Add :NSUbiquitousContainers:iCloud.me.chiq.fonos:NSUbiquitousContainerSupportedFolderLevels string None" \
  "$P"
plutil -lint "$P" && /usr/libexec/PlistBuddy -c "Print :NSUbiquitousContainers" "$P"
```

Expected: `OK`, then the dict printed with the three keys.

- [ ] **Step 3: Document the portal prerequisite in `scripts/deploy/ipa_builder.rb`**

Replace the line

```ruby
#   me.chiq.fonos            (App Groups: group.me.chiq.fonos)
```

with

```ruby
#   me.chiq.fonos            (App Groups: group.me.chiq.fonos;
#                             iCloud Documents: iCloud.me.chiq.fonos)
```

- [ ] **Step 4: Build**

```bash
xcodebuild build -project FonosApp.xcodeproj -scheme FonosApp -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO 2>&1 | grep -E "error|BUILD" | tail -10
```

Expected: `** BUILD SUCCEEDED **`.

- [ ] **Step 5: Commit**

```bash
git add FonosApp/Resources/FonosApp.entitlements FonosApp/Resources/Info.plist scripts/deploy/ipa_builder.rb
git commit -m "feat(notes): add the iCloud Documents container shown as iCloud Drive/Fonos

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 4: Wire the sync into the app

**Files:**
- Modify: `FonosApp/FonosApp.swift`

- [ ] **Step 1: Hold and start the sync in `FonosApp`**

In `FonosApp/FonosApp.swift`, replace

```swift
    let modelContainer: ModelContainer
```

with

```swift
    let modelContainer: ModelContainer
    private let notesSync: ICloudNotesSync?

    @Environment(\.scenePhase) private var scenePhase
```

Replace

```swift
            BackgroundRecordingService.shared.configure(
                modelContext: modelContainer.mainContext
            )
```

with

```swift
            BackgroundRecordingService.shared.configure(
                modelContext: modelContainer.mainContext
            )
#if DEBUG
            let mirrorNotes = !ScreenshotDemoData.isEnabled
#else
            let mirrorNotes = true
#endif
            notesSync = mirrorNotes ? ICloudNotesSync(modelContainer: modelContainer) : nil
            notesSync?.start()
```

Replace

```swift
                .onOpenURL { url in
                    handleDeepLink(url)
                }
```

with

```swift
                .onOpenURL { url in
                    handleDeepLink(url)
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { notesSync?.schedule() }
                }
```

- [ ] **Step 2: Build**

```bash
xcodebuild build -project FonosApp.xcodeproj -scheme FonosApp -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO 2>&1 | grep -E "error|BUILD" | tail -10
```

Expected: `** BUILD SUCCEEDED **`. If `ScreenshotDemoData` is not visible from `FonosApp.swift` in DEBUG, check how the existing `ScreenshotDemoData.isEnabled` use a few lines above compiles, and match it.

- [ ] **Step 3: Run the full test suite**

```bash
xcodebuild test -project FonosApp.xcodeproj -scheme FonosApp -destination 'platform=iOS Simulator,name=iPhone 16e' 2>&1 | grep -E "Test.*(failed|passed)|TEST (SUCCEEDED|FAILED)" | tail -30
```

Expected: `** TEST SUCCEEDED **`. In the simulator, unsigned, the ubiquity container is nil, so the sync just logs "iCloud Drive unavailable" and must not affect other tests.

- [ ] **Step 4: Commit**

```bash
git add FonosApp/FonosApp.swift
git commit -m "feat(notes): mirror notebooks to iCloud Drive on save, launch and foreground

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 5: Portal setup, deploy and verify on the Mac

- [ ] **Step 1: The user enables iCloud on the App ID (manual, developer.apple.com)**

Ask the user to do this before deploying. The signed archive fails without it:
1. Certificates, IDs & Profiles → Identifiers → `+` → **iCloud Containers** → identifier `iCloud.me.chiq.fonos`, description "Fonos".
2. Identifiers → App IDs → `me.chiq.fonos` → check **iCloud** (CloudKit support / "Include CloudKit support" not required) → **Configure** → select `iCloud.me.chiq.fonos` → Save.

Wait for the user to confirm.

- [ ] **Step 2: Deploy**

Run the `deploy-ios` skill (standing go-ahead in `CLAUDE.local.md`). If the archive fails with a provisioning error mentioning iCloud, the portal step is incomplete: report it and stop.

- [ ] **Step 3: Manual verification with the user**

On the phone: open Fonos, add an entry to a notebook, wait a few seconds. On the Mac: Finder → iCloud Drive → **Fonos** shows `<notebook>.md` with the entry. Then rename a notebook (old file gone, new file present), and delete a notebook (file gone). The folder can take a minute to appear the first time.
