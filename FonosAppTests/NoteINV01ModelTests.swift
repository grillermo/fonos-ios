// NoteINV01: NoteEntry SwiftData model exists with correct schema.
//
// Verifier: auto
// Levels: static (build — model compiles), unit (field round-trip via in-memory container)
// Run: xcodebuild test -scheme FonosApp -only-testing:FonosAppTests/NoteINV01ModelTests

import Testing
import SwiftData
import Foundation
@testable import FonosApp

// MARK: - In-memory container helper

@MainActor
private func makeNoteModelContainer() throws -> ModelContainer {
    let schema = Schema([NoteEntry.self])
    let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
    return try ModelContainer(for: schema, configurations: [config])
}

// MARK: - Tests

@MainActor
struct NoteINV01ModelTests {

    // MARK: - NoteEntry schema

    @Test("NoteEntry can be inserted and fetched from SwiftData")
    func noteEntryInsertAndFetch() throws {
        let container = try makeNoteModelContainer()
        let context = container.mainContext

        let entry = NoteEntry(
            id: UUID(),
            createdAt: Date(),
            sourceType: "note",
            rawText: "Hello world",
            processedText: nil,
            mode: "raw",
            durationMs: nil,
            language: nil
        )
        context.insert(entry)
        try context.save()

        let all = try context.fetch(FetchDescriptor<NoteEntry>())
        #expect(all.count == 1)
        #expect(all.first?.rawText == "Hello world")
    }

    @Test("NoteEntry stores all required fields correctly")
    func noteEntryAllFields() throws {
        let container = try makeNoteModelContainer()
        let context = container.mainContext

        let entryId = UUID()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let entry = NoteEntry(
            id: entryId,
            createdAt: now,
            sourceType: "note",
            rawText: "um so yeah basically we need to ship this feature",
            processedText: "We need to ship this feature.",
            mode: "light_polish",
            durationMs: 4500.0,
            language: "en"
        )
        context.insert(entry)
        try context.save()

        let fetched = try context.fetch(FetchDescriptor<NoteEntry>()).first
        #expect(fetched?.id == entryId)
        #expect(fetched?.createdAt == now)
        #expect(fetched?.sourceType == "note")
        #expect(fetched?.rawText == "um so yeah basically we need to ship this feature")
        #expect(fetched?.processedText == "We need to ship this feature.")
        #expect(fetched?.mode == "light_polish")
        #expect(fetched?.durationMs == 4500.0)
        #expect(fetched?.language == "en")
    }

    @Test("NoteEntry optional fields can be nil")
    func noteEntryOptionalFieldsNil() throws {
        let container = try makeNoteModelContainer()
        let context = container.mainContext

        let entry = NoteEntry(
            id: UUID(),
            createdAt: Date(),
            sourceType: "note",
            rawText: "quick thought",
            processedText: nil,
            mode: "raw",
            durationMs: nil,
            language: nil
        )
        context.insert(entry)
        try context.save()

        let fetched = try context.fetch(FetchDescriptor<NoteEntry>()).first
        #expect(fetched?.processedText == nil)
        #expect(fetched?.durationMs == nil)
        #expect(fetched?.language == nil)
    }

    @Test("NoteEntry defaults describe a raw voice note")
    func noteEntryDefaults() {
        let entry = NoteEntry()
        #expect(entry.sourceType == "note")
        #expect(entry.rawText.isEmpty)
        #expect(entry.processedText == nil)
        #expect(entry.mode == "raw")
        #expect(entry.durationMs == nil)
        #expect(entry.language == nil)
    }

    // MARK: - Article source fields

    @Test("NoteEntry stores an article's source URL and title, and defaults them to nil")
    func noteEntrySourceFields() throws {
        let container = try makeNoteModelContainer()
        let context = container.mainContext

        let plain = NoteEntry(rawText: "plain")
        let article = NoteEntry(
            rawText: "# Title\nhttps://example.com/a\n\n",
            sourceURL: "https://example.com/a",
            sourceTitle: "Title"
        )
        context.insert(plain)
        context.insert(article)
        try context.save()

        let fetched = try context.fetch(FetchDescriptor<NoteEntry>())
        let fetchedPlain = try #require(fetched.first { $0.id == plain.id })
        let fetchedArticle = try #require(fetched.first { $0.id == article.id })
        #expect(fetchedPlain.sourceURL == nil)
        #expect(fetchedPlain.sourceTitle == nil)
        #expect(fetchedArticle.sourceURL == "https://example.com/a")
        #expect(fetchedArticle.sourceTitle == "Title")
    }

    // MARK: - Flat list

    @Test("Every inserted NoteEntry is fetched in one flat list, newest first")
    func entriesFormOneFlatList() throws {
        let container = try makeNoteModelContainer()
        let context = container.mainContext
        let base = Date(timeIntervalSince1970: 1_700_000_000)

        let entries = [
            NoteEntry(id: UUID(), createdAt: base, sourceType: "note",
                      rawText: "entry 1", processedText: nil, mode: "raw",
                      durationMs: nil, language: nil),
            NoteEntry(id: UUID(), createdAt: base.addingTimeInterval(60), sourceType: "note",
                      rawText: "entry 2", processedText: nil, mode: "raw",
                      durationMs: nil, language: nil),
            NoteEntry(id: UUID(), createdAt: base.addingTimeInterval(120), sourceType: "note",
                      rawText: "entry 3", processedText: nil, mode: "raw",
                      durationMs: nil, language: nil),
        ]
        entries.forEach { context.insert($0) }
        try context.save()

        let descriptor = FetchDescriptor<NoteEntry>(
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
        let results = try context.fetch(descriptor)
        #expect(results.map(\.rawText) == ["entry 3", "entry 2", "entry 1"])
    }
}
