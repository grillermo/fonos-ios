import Foundation

/// The file operations `NotesMirror` needs. The iCloud adapter swaps in
/// coordinated versions; tests use the plain one against a temp directory.
protocol MirrorFileSystem: Sendable {
    /// Whether something exists at the URL, even if it can't be read.
    func exists(_ url: URL) -> Bool
    /// The file's bytes, or nil when it does not exist or can't be read.
    func contents(of url: URL) -> Data?
    /// Writes atomically, creating the parent directory when needed.
    func write(_ data: Data, to url: URL) throws
    /// Removes the file; a file that is already gone is not an error.
    func remove(_ url: URL) throws
    /// Removes the directory only when it holds nothing at all (hidden files
    /// and iCloud placeholders count as something).
    func removeDirectoryIfEmpty(_ url: URL)
}

struct PlainMirrorFileSystem: MirrorFileSystem {
    func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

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

    func removeDirectoryIfEmpty(_ url: URL) {
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: url.path),
              items.isEmpty
        else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

/// One-way mirror of notes into a folder: a subfolder per notebook holding one
/// Markdown file per note, numbered in the order the notes were created
/// (`Work/001.md`, `Work/002.md`, …).
///
/// The phone is the source of truth. A note keeps its number for as long as it
/// exists; new notes take the next number. Files whose bytes already match are
/// left alone. Files for deleted notes, and for notebooks that were renamed or
/// deleted, are removed, but only files this mirror wrote, as recorded in a
/// hidden manifest (note id → relative path). Anything else in the folder is
/// never touched.
struct NotesMirror: Sendable {
    struct Note: Sendable, Equatable {
        let id: UUID
        let createdAt: Date
        let markdown: String
    }

    struct Notebook: Sendable, Equatable {
        let id: UUID
        /// Filesystem-safe title (`NoteService.sanitizedFilename`), used as the folder name.
        let baseName: String
        let createdAt: Date
        let notes: [Note]
    }

    /// Counts of note files.
    struct Result: Sendable, Equatable {
        var written = 0
        var deleted = 0
        var unchanged = 0
        var failed = 0
    }

    static let manifestName = ".fonos-mirror.json"
    static let pendingDeletePrefix = "pending-delete:"

    let root: URL
    let fileSystem: any MirrorFileSystem

    init(root: URL, fileSystem: any MirrorFileSystem = PlainMirrorFileSystem()) {
        self.root = root
        self.fileSystem = fileSystem
    }

    /// Assigns each notebook a folder name, oldest first, so a later notebook
    /// with the same (case-insensitive) title gets `<name> (2)` and keeps it.
    static func assignFolderNames(_ notebooks: [Notebook]) -> [UUID: String] {
        let ordered = notebooks.sorted {
            ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString)
        }
        var taken = Set<String>()
        var names: [UUID: String] = [:]
        for notebook in ordered {
            // A leading dot would hide the folder in Files.
            var base = String(notebook.baseName.drop { $0 == "." })
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if base.isEmpty { base = "Notebook" }
            var name = base
            var suffix = 2
            while taken.contains(name.lowercased()) {
                name = "\(base) (\(suffix))"
                suffix += 1
            }
            taken.insert(name.lowercased())
            names[notebook.id] = name
        }
        return names
    }

    /// `001.md`, `002.md`, … (more digits past 999).
    static func noteFilename(_ number: Int) -> String {
        String(format: "%03d.md", number)
    }

    /// The number in a `noteFilename`, or nil for any other name.
    static func noteNumber(_ filename: String) -> Int? {
        guard filename.lowercased().hasSuffix(".md") else { return nil }
        let digits = filename.dropLast(3)
        guard !digits.isEmpty, digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber)
        else { return nil }
        return Int(digits)
    }

    @discardableResult
    func sync(_ notebooks: [Notebook]) -> Result {
        var result = Result()
        // A manifest that exists but can't be read is a transient failure; going
        // on with an empty one would orphan every file this mirror owns.
        if fileSystem.exists(manifestURL), fileSystem.contents(of: manifestURL) == nil {
            result.failed = notebooks.reduce(0) { $0 + $1.notes.count }
            return result
        }
        let previous = readManifest()
        let owned = Set(previous.values.map { $0.lowercased() })

        /// Whether `note` may live at `path`: the mirror owns it, nothing is
        /// there, or (with the manifest lost) it already holds exactly this note.
        func isAvailable(_ path: String, for note: Note) -> Bool {
            if owned.contains(path.lowercased()) { return true }
            let fileURL = self.url(for: path)
            guard fileSystem.exists(fileURL) else { return true }
            return fileSystem.contents(of: fileURL) == Data(note.markdown.utf8)
        }

        let folders = Self.assignFolderNames(notebooks)
        var paths: [UUID: String] = [:]
        for notebook in notebooks {
            guard let folder = folders[notebook.id] else { continue }
            let ordered = notebook.notes.sorted {
                ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString)
            }
            var used = Set<Int>()
            // Notes keep the number they had, even when the folder was renamed.
            for note in ordered {
                guard let old = previous[note.id.uuidString],
                      let number = Self.noteNumber((old as NSString).lastPathComponent),
                      !used.contains(number)
                else { continue }
                let path = "\(folder)/\(Self.noteFilename(number))"
                guard isAvailable(path, for: note) else { continue }
                used.insert(number)
                paths[note.id] = path
            }
            var next = (used.max() ?? 0) + 1
            for note in ordered where paths[note.id] == nil {
                var path = "\(folder)/\(Self.noteFilename(next))"
                while !isAvailable(path, for: note) {
                    next += 1
                    path = "\(folder)/\(Self.noteFilename(next))"
                }
                paths[note.id] = path
                next += 1
            }
        }

        var manifest: [String: String] = [:]
        for notebook in notebooks {
            for note in notebook.notes {
                guard let path = paths[note.id] else { continue }
                let key = note.id.uuidString
                let fileURL = self.url(for: path)
                let data = Data(note.markdown.utf8)
                if fileSystem.contents(of: fileURL) == data {
                    result.unchanged += 1
                    manifest[key] = path
                    continue
                }
                do {
                    try fileSystem.write(data, to: fileURL)
                    result.written += 1
                    manifest[key] = path
                } catch {
                    result.failed += 1
                    // Keep owning the old file so it is neither orphaned nor deleted.
                    if let old = previous[key] { manifest[key] = old }
                }
            }
        }

        let kept = Set(manifest.values.map { $0.lowercased() })
        var emptiedFolders = Set<String>()
        for (_, path) in previous where !kept.contains(path.lowercased()) {
            guard Self.isSafePath(path) else { continue }
            do {
                try fileSystem.remove(url(for: path))
                result.deleted += 1
                let components = path.split(separator: "/")
                if components.count == 2 { emptiedFolders.insert(String(components[0])) }
            } catch {
                result.failed += 1
                // Keep ownership under a synthetic key so the next run retries.
                manifest["\(Self.pendingDeletePrefix)\(path)"] = path
            }
        }
        for folder in emptiedFolders {
            fileSystem.removeDirectoryIfEmpty(root.appendingPathComponent(folder, isDirectory: true))
        }

        writeManifest(manifest)
        return result
    }

    /// A manifest may be corrupt or edited by hand; only plain `.md` files
    /// directly inside the root or one folder below it are ever deleted.
    static func isSafePath(_ path: String) -> Bool {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard (1...2).contains(components.count),
              components.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") })
        else { return false }
        return path.lowercased().hasSuffix(".md")
    }

    private func url(for path: String) -> URL {
        path.split(separator: "/").reduce(root) { $0.appendingPathComponent(String($1)) }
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
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(manifest),
              fileSystem.contents(of: manifestURL) != data
        else { return }
        try? fileSystem.write(data, to: manifestURL)
    }
}
