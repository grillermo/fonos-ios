// NoteINV12: Export produces Markdown and JSON matching the desktop (fonos-core) format.
//
// Verifier: auto
// Level: unit (pure string/data assertions, no I/O)
// Run: xcodebuild test -scheme FonosApp -only-testing:FonosAppTests/NoteINV12ExportTests

import Testing
import Foundation
@testable import FonosApp

// MARK: - Test fixture builders

private func makeTestEntry(
    id: UUID = UUID(),
    createdAt: Date = Date(timeIntervalSince1970: 1_700_100_000),
    rawText: String = "raw transcript text",
    processedText: String? = nil,
    mode: String = "raw",
    durationMs: Double? = 3000.0,
    language: String? = "en"
) -> NoteEntry {
    NoteEntry(
        id: id,
        createdAt: createdAt,
        sourceType: "note",
        rawText: rawText,
        processedText: processedText,
        mode: mode,
        durationMs: durationMs,
        language: language
    )
}

private func parseExportJSON(_ jsonString: String) throws -> [String: Any]? {
    let data = jsonString.data(using: .utf8)!
    return try JSONSerialization.jsonObject(with: data) as? [String: Any]
}

// MARK: - Tests

@MainActor
struct NoteINV12ExportTests {

    // MARK: - Markdown format

    @Test("exportMarkdown starts with the Notes H1 heading")
    func markdownIncludesTitle() throws {
        let service = NoteService()
        let markdown = service.exportMarkdown(entries: [])
        #expect(markdown.hasPrefix("# Notes"))
        #expect(NoteService.exportTitle == "Notes")
    }

    @Test("exportMarkdown includes each entry's display text")
    func markdownIncludesEntryText() throws {
        let entry = makeTestEntry(
            rawText: "we need to ship the feature",
            processedText: "We need to ship the feature.",
            mode: "light_polish"
        )
        let service = NoteService()
        let markdown = service.exportMarkdown(entries: [entry])
        // For processed entries, markdown should prefer processedText
        #expect(markdown.contains("We need to ship the feature."))
    }

    @Test("exportMarkdown falls back to rawText when processedText is nil")
    func markdownFallsBackToRawText() throws {
        let entry = makeTestEntry(rawText: "raw only text", processedText: nil, mode: "raw")
        let service = NoteService()
        let markdown = service.exportMarkdown(entries: [entry])
        #expect(markdown.contains("raw only text"))
    }

    @Test("exportMarkdown with no entries returns non-empty string with at least the title")
    func markdownNoEntries() throws {
        let service = NoteService()
        let markdown = service.exportMarkdown(entries: [])
        #expect(!markdown.isEmpty)
        #expect(markdown.contains("Notes"))
    }

    @Test("exportMarkdown includes entry timestamp in ISO-8601 or readable date format")
    func markdownIncludesTimestamp() throws {
        let fixedDate = Date(timeIntervalSince1970: 1_700_100_000)
        let entry = makeTestEntry(createdAt: fixedDate)
        let service = NoteService()
        let markdown = service.exportMarkdown(entries: [entry])
        // Timestamp must appear in some recognisable date format
        // 2023-11-15 is the approximate date for unix 1_700_100_000
        #expect(markdown.contains("2023") || markdown.contains("2023-11") || markdown.contains("Nov"))
    }

    @Test("exportMarkdown with multiple entries separates them clearly")
    func markdownSeparatesEntries() throws {
        let entry1 = makeTestEntry(rawText: "first entry", processedText: nil)
        let entry2 = makeTestEntry(rawText: "second entry", processedText: nil)
        let service = NoteService()
        let markdown = service.exportMarkdown(entries: [entry1, entry2])
        #expect(markdown.contains("first entry"))
        #expect(markdown.contains("second entry"))
        // Entries should be separated by a horizontal rule or double newline
        let hasSeparator = markdown.contains("---") || markdown.contains("\n\n")
        #expect(hasSeparator)
    }

    // MARK: - JSON format

    @Test("exportJSON returns valid JSON data")
    func jsonIsValidJSON() throws {
        let service = NoteService()
        let jsonString = service.exportJSON(entries: [])
        let data = jsonString.data(using: .utf8)!
        #expect(throws: Never.self) {
            _ = try JSONSerialization.jsonObject(with: data)
        }
    }

    @Test("exportJSON top-level object holds only the notes array")
    func jsonTopLevelIsNotesOnly() throws {
        let service = NoteService()
        let obj = try parseExportJSON(service.exportJSON(entries: [makeTestEntry()]))
        let keys = Set(obj?.keys.map { $0 } ?? [])
        #expect(keys == ["notes"])
    }

    @Test("exportJSON includes notes array")
    func jsonIncludesNotesArray() throws {
        let entry = makeTestEntry(rawText: "json entry text")
        let service = NoteService()
        let obj = try parseExportJSON(service.exportJSON(entries: [entry]))
        let notes = obj?["notes"] as? [[String: Any]]
        #expect(notes?.count == 1)
    }

    @Test("exportJSON note contains raw_text field")
    func jsonEntryContainsRawText() throws {
        let entry = makeTestEntry(rawText: "the raw text value")
        let service = NoteService()
        let obj = try parseExportJSON(service.exportJSON(entries: [entry]))
        let notes = obj?["notes"] as? [[String: Any]]
        #expect(notes?.first?["raw_text"] as? String == "the raw text value")
    }

    @Test("exportJSON note contains id field as UUID string")
    func jsonEntryContainsId() throws {
        let entryId = UUID()
        let entry = makeTestEntry(id: entryId)
        let service = NoteService()
        let obj = try parseExportJSON(service.exportJSON(entries: [entry]))
        let notes = obj?["notes"] as? [[String: Any]]
        let idString = notes?.first?["id"] as? String
        #expect(idString == entryId.uuidString)
    }

    @Test("exportJSON note carries exactly the note fields, with no container_id")
    func jsonEntryFields() throws {
        let entry = makeTestEntry(
            rawText: "um ship it",
            processedText: "Ship it.",
            mode: "light_polish",
            durationMs: 1500.0,
            language: "es"
        )
        let service = NoteService()
        let obj = try parseExportJSON(service.exportJSON(entries: [entry]))
        let note = (obj?["notes"] as? [[String: Any]])?.first
        let keys = Set(note?.keys.map { $0 } ?? [])
        #expect(keys == [
            "id", "created_at", "source_type", "raw_text", "mode",
            "processed_text", "duration_ms", "language"
        ])
        #expect(note?["source_type"] as? String == "note")
        #expect(note?["mode"] as? String == "light_polish")
        #expect(note?["processed_text"] as? String == "Ship it.")
        #expect(note?["duration_ms"] as? Double == 1500.0)
        #expect(note?["language"] as? String == "es")
    }

    @Test("exportJSON omits optional fields that are nil")
    func jsonOmitsNilOptionals() throws {
        let entry = makeTestEntry(processedText: nil, durationMs: nil, language: nil)
        let service = NoteService()
        let obj = try parseExportJSON(service.exportJSON(entries: [entry]))
        let note = (obj?["notes"] as? [[String: Any]])?.first
        #expect(note?["processed_text"] == nil)
        #expect(note?["duration_ms"] == nil)
        #expect(note?["language"] == nil)
    }

    @Test("exportJSON empty entries list produces notes array with count 0")
    func jsonEmptyEntries() throws {
        let service = NoteService()
        let obj = try parseExportJSON(service.exportJSON(entries: []))
        let notes = obj?["notes"] as? [[String: Any]]
        #expect(notes?.count == 0)
    }
}

// MARK: - P0-4 (docs/ROADMAP.md): share-sheet export needs a temp file;
// NotesView shares this URL.

@MainActor
struct NoteExportFileTests {

    @Test("exportFileURL writes Markdown to a temp file named Notes.md")
    func markdownTempFile() throws {
        let service = NoteService()
        let url = try service.exportFileURL(entries: [], format: .markdown)
        #expect(url.lastPathComponent == "Notes.md")
        let content = try String(contentsOf: url, encoding: .utf8)
        #expect(content.contains("# Notes"))
    }

    @Test("exportFileURL writes JSON to a temp file named Notes.json")
    func jsonTempFile() throws {
        let entry = makeTestEntry(rawText: "idea")
        let service = NoteService()
        let url = try service.exportFileURL(entries: [entry], format: .json)
        #expect(url.lastPathComponent == "Notes.json")
        let data = try Data(contentsOf: url)
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let notes = obj?["notes"] as? [[String: Any]]
        #expect(notes?.first?["raw_text"] as? String == "idea")
    }
}
