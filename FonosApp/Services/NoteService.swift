import Foundation
import SwiftData

/// Errors thrown by NoteService.
enum NoteServiceError: LocalizedError, Equatable {
    case entryNotFound
    case invalidSourceURL
    case persistenceReadFailed(String)
    case persistenceFailed(String)

    var errorDescription: String? {
        switch self {
        case .entryNotFound:
            "Entry not found."
        case .invalidSourceURL:
            "The note's link is empty."
        case .persistenceReadFailed(let message):
            "The notes could not be loaded: \(message)"
        case .persistenceFailed(let message):
            "The note change could not be saved: \(message)"
        }
    }
}

/// Export formats supported by the Notes share sheet.
enum NoteExportFormat: String, CaseIterable, Sendable {
    case markdown = "md"
    case json = "json"
}

/// Service for creating and managing NoteEntry objects. Notes are one flat
/// list; there are no containers.
@MainActor
final class NoteService {

    private let modelContainer: ModelContainer
    private let saveContext: (ModelContext) throws -> Void

    init(
        modelContainer: ModelContainer,
        saveContext: @escaping (ModelContext) throws -> Void = { try $0.save() }
    ) {
        self.modelContainer = modelContainer
        self.saveContext = saveContext
    }

    /// Convenience initializer with an in-memory container (for tests and export-only usage).
    convenience init() {
        let schema = Schema([NoteEntry.self])
        let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        do {
            let container = try ModelContainer(for: schema, configurations: [config])
            self.init(modelContainer: container)
        } catch {
            fatalError("Failed to create the in-memory note container: \(error)")
        }
    }

    // MARK: - Entry CRUD

    /// Adds a new note and persists it.
    @discardableResult
    func addEntry(
        rawText: String,
        processedText: String? = nil,
        mode: String = "raw",
        durationMs: Double? = nil,
        language: String? = nil
    ) throws -> NoteEntry {
        let entry = NoteEntry(
            id: UUID(),
            createdAt: Date(),
            sourceType: "note",
            rawText: rawText,
            processedText: processedText,
            mode: mode,
            durationMs: durationMs,
            language: language
        )
        let context = modelContainer.mainContext
        context.insert(entry)
        try persist(context)
        return entry
    }

    /// Replaces the text an entry shows: `processedText` when it has one, so
    /// the original transcript in `rawText` survives the edit.
    func updateEntry(_ id: UUID, text: String) throws {
        let context = modelContainer.mainContext
        let entry = try requireEntry(id, in: context)
        if entry.processedText != nil {
            entry.processedText = text
        } else {
            entry.rawText = text
        }
        try persist(context)
    }

    /// The text an entry shows, or nil when it is gone or cannot be read.
    func shownText(of id: UUID) -> String? {
        let context = modelContainer.mainContext
        guard let entry = try? requireEntry(id, in: context) else { return nil }
        return entry.processedText ?? entry.rawText
    }

    /// Adds text to the end of what an entry shows. Returns false, changing
    /// nothing, when the entry no longer exists.
    func appendToEntry(_ id: UUID, text: String) throws -> Bool {
        let context = modelContainer.mainContext
        let descriptor = FetchDescriptor<NoteEntry>(predicate: #Predicate { $0.id == id })
        guard let entry = try fetch(descriptor, in: context).first else { return false }
        try updateEntry(id, text: NoteViewModel.appending(text, to: entry.processedText ?? entry.rawText))
        return true
    }

    /// The note for an article, found by its normalized URL, or a new one
    /// headed by the title and URL. A blank line ends the header so the first
    /// transcript appended to it starts a paragraph instead of joining the URL.
    /// A found note that has no title yet takes this one; its text is never
    /// changed here.
    func findOrCreateEntry(sourceURL rawURL: String, title: String?) throws -> NoteEntry {
        let trimmedURL = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let key = ArticleURLNormalizer.normalize(trimmedURL) else {
            throw NoteServiceError.invalidSourceURL
        }
        // One line: a newline inside the title would break the "# Title" header.
        let singleLineTitle = title?.split(whereSeparator: \.isWhitespace).joined(separator: " ") ?? ""
        let articleTitle: String? = singleLineTitle.isEmpty ? nil : singleLineTitle

        let context = modelContainer.mainContext
        let optionalKey: String? = key
        var descriptor = FetchDescriptor<NoteEntry>(
            predicate: #Predicate { $0.sourceURL == optionalKey },
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
        descriptor.fetchLimit = 1
        if let existing = try fetch(descriptor, in: context).first {
            if existing.sourceTitle == nil, let articleTitle {
                existing.sourceTitle = articleTitle
                try persist(context)
            }
            return existing
        }

        let header = articleTitle.map { "# \($0)\n\(trimmedURL)" } ?? trimmedURL
        let entry = NoteEntry(
            rawText: header + "\n\n",
            sourceURL: key,
            sourceTitle: articleTitle
        )
        context.insert(entry)
        try persist(context)
        return entry
    }

    /// Deletes an entry.
    func deleteEntry(_ id: UUID) throws {
        try deleteEntries([id])
    }

    /// Deletes a swipe-selection in one save so a failure cannot leave a
    /// partially deleted list.
    func deleteEntries(_ ids: [UUID]) throws {
        guard !ids.isEmpty else { return }
        let context = modelContainer.mainContext
        var seen = Set<UUID>()
        let entries = try ids.compactMap { id -> NoteEntry? in
            guard seen.insert(id).inserted else { return nil }
            return try requireEntry(id, in: context)
        }
        entries.forEach { context.delete($0) }
        try persist(context)
    }

    /// Returns every entry newest first.
    func allEntries() -> [NoteEntry] {
        let context = modelContainer.mainContext
        let descriptor = FetchDescriptor<NoteEntry>(
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
        return (try? context.fetch(descriptor)) ?? []
    }

}

// MARK: - Export and persistence helpers

extension NoteService {

    // MARK: - Export

    static let exportTitle = "Notes"

    /// ISO-8601 date formatter for export timestamps.
    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    /// Exports notes as Markdown, in the order given.
    func exportMarkdown(entries: [NoteEntry]) -> String {
        var lines: [String] = []
        lines.append("# \(Self.exportTitle)")
        lines.append("")

        if entries.isEmpty {
            lines.append("*No entries.*")
        } else {
            for (index, entry) in entries.enumerated() {
                let timestamp = Self.isoFormatter.string(from: entry.createdAt)
                lines.append("**\(timestamp)**")
                lines.append("")
                let text = entry.processedText ?? entry.rawText
                lines.append(text)
                if index < entries.count - 1 {
                    lines.append("")
                    lines.append("---")
                    lines.append("")
                }
            }
        }

        return lines.joined(separator: "\n")
    }

    /// Exports notes as JSON: `{"notes": [...]}`, in the order given.
    func exportJSON(entries: [NoteEntry]) -> String {
        let noteDicts: [[String: Any]] = entries.map { entry in
            var dict: [String: Any] = [
                "id": entry.id.uuidString,
                "created_at": Self.isoFormatter.string(from: entry.createdAt),
                "source_type": entry.sourceType,
                "raw_text": entry.rawText,
                "mode": entry.mode
            ]
            if let processed = entry.processedText {
                dict["processed_text"] = processed
            }
            if let duration = entry.durationMs {
                dict["duration_ms"] = duration
            }
            if let lang = entry.language {
                dict["language"] = lang
            }
            return dict
        }
        let root: [String: Any] = ["notes": noteDicts]

        guard let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]),
              let jsonString = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return jsonString
    }

    /// Writes an export to a temp file (`Notes.md` / `Notes.json`) suitable
    /// for handing to a share sheet.
    func exportFileURL(entries: [NoteEntry], format: NoteExportFormat) throws -> URL {
        let content: String
        switch format {
        case .markdown: content = exportMarkdown(entries: entries)
        case .json:     content = exportJSON(entries: entries)
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(Self.exportTitle)
            .appendingPathExtension(format.rawValue)
        try content.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    // MARK: - Mutation support

    /// All user-triggered mutations pass through the injected saver. Rolling
    /// the live context back is essential: SwiftData otherwise keeps failed
    /// inserts, edits, and deletes visible to queries in the current process.
    private func persist(_ context: ModelContext) throws {
        do {
            try saveContext(context)
        } catch {
            context.rollback()
            throw NoteServiceError.persistenceFailed(error.localizedDescription)
        }
    }

    private func fetch<T: PersistentModel>(
        _ descriptor: FetchDescriptor<T>,
        in context: ModelContext
    ) throws -> [T] {
        do {
            return try context.fetch(descriptor)
        } catch {
            throw NoteServiceError.persistenceReadFailed(error.localizedDescription)
        }
    }

    private func requireEntry(_ id: UUID, in context: ModelContext) throws -> NoteEntry {
        let descriptor = FetchDescriptor<NoteEntry>(
            predicate: #Predicate { $0.id == id }
        )
        guard let entry = try fetch(descriptor, in: context).first else {
            throw NoteServiceError.entryNotFound
        }
        return entry
    }
}
