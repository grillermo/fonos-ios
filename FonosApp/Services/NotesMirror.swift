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

/// One-way mirror of notes into a folder: one Markdown file per note,
/// numbered in the order the notes were created (`001.md`, `002.md`, …);
/// article notes are named after their title instead (`my-article.md`,
/// `my-article-2.md` on a clash).
///
/// The phone is the source of truth. A note keeps its number for as long as it
/// exists, unless it gains a title and moves to its slug; new notes take the
/// next number. Files whose bytes already match are
/// left alone. Files for deleted notes are removed, but only files this mirror
/// wrote, as recorded in a hidden manifest (note id → relative path). Anything
/// else in the folder is never touched.
///
/// Builds before notes became one list wrote a subfolder per notebook
/// (`Work/001.md`). Those manifest paths still let a note keep its number when
/// it moves to the root; the old files are then removed, and so is each old
/// subfolder once it is empty.
struct NotesMirror: Sendable {
    struct Note: Sendable, Equatable {
        let id: UUID
        let createdAt: Date
        let markdown: String
        /// Article notes are named `<slug>.md` instead of a number.
        var slug: String? = nil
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

    /// `Café Crème: ¿Qué?` → `cafe-creme-que`: diacritics folded, lowercased,
    /// every run of anything but ASCII letters and digits turned into one
    /// dash, no dash at either end, at most `maxLength` characters. Nil when
    /// nothing is left.
    static func slugify(_ title: String, maxLength: Int = 80) -> String? {
        let folded = title
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
        var slug = ""
        var pendingDash = false
        for scalar in folded.unicodeScalars {
            if scalar.isASCII, CharacterSet.alphanumerics.contains(scalar) {
                if pendingDash, !slug.isEmpty { slug.append("-") }
                pendingDash = false
                slug.unicodeScalars.append(scalar)
            } else {
                pendingDash = true
            }
        }
        if slug.count > maxLength { slug = String(slug.prefix(maxLength)) }
        while slug.hasSuffix("-") { slug.removeLast() }
        return slug.isEmpty ? nil : slug
    }

    @discardableResult
    func sync(_ notes: [Note]) -> Result {
        var result = Result()
        // A manifest that exists but can't be read is a transient failure; going
        // on with an empty one would orphan every file this mirror owns.
        if fileSystem.exists(manifestURL), fileSystem.contents(of: manifestURL) == nil {
            result.failed = notes.count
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

        let ordered = notes.sorted {
            ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString)
        }
        var paths: [UUID: String] = [:]
        var used = Set<Int>()
        // Lowercased, because iCloud Drive and APFS ignore case.
        var usedPaths = Set<String>()

        func claim(_ path: String, for note: Note) {
            paths[note.id] = path
            usedPaths.insert(path.lowercased())
            // A numeric title ("1984") is not a note number; the path check
            // alone keeps a plain note off its file.
            if note.slug?.isEmpty != false, let number = Self.noteNumber(path) { used.insert(number) }
        }

        func isFree(_ path: String, for note: Note) -> Bool {
            !usedPaths.contains(path.lowercased()) && isAvailable(path, for: note)
        }

        // Notes keep the file they had, as long as no older note already took
        // it: a numbered note its number (also from an old subfolder), an
        // article note its root file. An article note still under a number
        // (its title came later) moves to its slug instead.
        for note in ordered {
            guard let old = previous[note.id.uuidString] else { continue }
            let path: String
            if note.slug?.isEmpty == false {
                // The manifest may be corrupt: never put note text in a file
                // that is not a note's.
                guard Self.isSafePath(old), !old.contains("/") else { continue }
                if Self.noteNumber(old) != nil, Self.noteNumber("\(note.slug ?? "").md") == nil { continue }
                path = old
            } else {
                guard let number = Self.noteNumber((old as NSString).lastPathComponent) else { continue }
                path = Self.noteFilename(number)
            }
            guard isFree(path, for: note) else { continue }
            claim(path, for: note)
        }

        var next = (used.max() ?? 0) + 1
        for note in ordered where paths[note.id] == nil {
            if let slug = note.slug, !slug.isEmpty {
                var suffix = 1
                var path = "\(slug).md"
                while !isFree(path, for: note) {
                    suffix += 1
                    path = "\(slug)-\(suffix).md"
                }
                claim(path, for: note)
            } else {
                var path = Self.noteFilename(next)
                while !isFree(path, for: note) {
                    next += 1
                    path = Self.noteFilename(next)
                }
                claim(path, for: note)
                next += 1
            }
        }

        var manifest: [String: String] = [:]
        for note in notes {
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
    /// directly inside the root, or one folder below it (where earlier builds
    /// wrote them), are ever deleted.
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
