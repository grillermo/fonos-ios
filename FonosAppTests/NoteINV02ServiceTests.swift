// NoteINV02: NoteService provides full CRUD for NoteEntry (one flat list of notes).
//
// Verifier: auto
// Level: unit (in-memory SwiftData ModelContainer)
// Run: xcodebuild test -scheme FonosApp -only-testing:FonosAppTests/NoteINV02ServiceTests

import Testing
import SwiftData
import Foundation
@testable import FonosApp

// MARK: - In-memory container helper

@MainActor
private func makeNoteServiceContainer() throws -> ModelContainer {
    let schema = Schema([NoteEntry.self])
    let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
    return try ModelContainer(for: schema, configurations: [config])
}

private enum NoteServiceInjectedSaveFailure: Error {
    case diskUnavailable
}

// MARK: - Tests

@MainActor
struct NoteINV02ServiceTests {

    // MARK: - All entries

    @Test("NoteService.allEntries returns every entry, newest first")
    func allEntriesNewestFirst() throws {
        let modelContainer = try makeNoteServiceContainer()
        let service = NoteService(modelContainer: modelContainer)

        let older = try service.addEntry(rawText: "older")
        older.createdAt = Date(timeIntervalSinceNow: -60)
        let newer = try service.addEntry(rawText: "newer")

        #expect(service.allEntries().map(\.id) == [newer.id, older.id])
    }

    @Test("NoteService.allEntries returns entries sorted by createdAt descending")
    func allEntriesSortedDescending() throws {
        let modelContainer = try makeNoteServiceContainer()
        let service = NoteService(modelContainer: modelContainer)

        // Add entries with explicit timestamps via the model directly to control ordering
        let context = modelContainer.mainContext
        let base = Date(timeIntervalSince1970: 1_700_000_000)

        let entryOld = NoteEntry(
            id: UUID(), createdAt: base, sourceType: "note",
            rawText: "oldest", processedText: nil,
            mode: "raw", durationMs: nil, language: nil
        )
        let entryNew = NoteEntry(
            id: UUID(), createdAt: base.addingTimeInterval(3600), sourceType: "note",
            rawText: "newest", processedText: nil,
            mode: "raw", durationMs: nil, language: nil
        )
        context.insert(entryOld)
        context.insert(entryNew)
        try context.save()

        let entries = service.allEntries()
        #expect(entries.count == 2)
        // First entry must be the most recent
        #expect(entries[0].rawText == "newest")
        #expect(entries[1].rawText == "oldest")
    }

    @Test("NoteService.allEntries is empty for a new store")
    func allEntriesEmpty() throws {
        let modelContainer = try makeNoteServiceContainer()
        let service = NoteService(modelContainer: modelContainer)
        #expect(service.allEntries().isEmpty)
    }

    // MARK: - Entry create

    @Test("NoteService.addEntry returns a NoteEntry with correct fields")
    func addEntry() throws {
        let modelContainer = try makeNoteServiceContainer()
        let service = NoteService(modelContainer: modelContainer)

        let entry = try service.addEntry(
            rawText: "um yeah so we need to ship this",
            processedText: "We need to ship this.",
            mode: "light_polish",
            durationMs: 3200.0,
            language: "en"
        )

        #expect(entry.rawText == "um yeah so we need to ship this")
        #expect(entry.processedText == "We need to ship this.")
        #expect(entry.mode == "light_polish")
        #expect(entry.durationMs == 3200.0)
        #expect(entry.language == "en")
        #expect(entry.sourceType == "note")
    }

    @Test("NoteService.addEntry defaults to a raw note with no processed text")
    func addEntryDefaults() throws {
        let modelContainer = try makeNoteServiceContainer()
        let service = NoteService(modelContainer: modelContainer)

        let entry = try service.addEntry(rawText: "just the transcript")

        #expect(entry.rawText == "just the transcript")
        #expect(entry.processedText == nil)
        #expect(entry.mode == "raw")
        #expect(entry.durationMs == nil)
        #expect(entry.language == nil)
    }

    @Test("NoteService.addEntry persists the entry in SwiftData")
    func addEntryPersists() throws {
        let modelContainer = try makeNoteServiceContainer()
        let service = NoteService(modelContainer: modelContainer)

        _ = try service.addEntry(
            rawText: "persisted entry",
            processedText: nil,
            mode: "raw",
            durationMs: nil,
            language: nil
        )

        let context = modelContainer.mainContext
        let all = try context.fetch(FetchDescriptor<NoteEntry>())
        #expect(all.count == 1)
        #expect(all.first?.rawText == "persisted entry")
    }

    // MARK: - Entry edit

    @Test("NoteService.updateEntry changes the rawText of an entry")
    func updateEntryText() throws {
        let modelContainer = try makeNoteServiceContainer()
        let service = NoteService(modelContainer: modelContainer)

        let entry = try service.addEntry(
            rawText: "original text",
            processedText: nil,
            mode: "raw",
            durationMs: nil,
            language: nil
        )

        try service.updateEntry(entry.id, text: "edited text")

        let context = modelContainer.mainContext
        let fetched = try context.fetch(FetchDescriptor<NoteEntry>()).first
        #expect(fetched?.rawText == "edited text")
    }

    @Test("NoteService.updateEntry edits the shown text and keeps the raw transcript")
    func updateEntryProcessedText() throws {
        let modelContainer = try makeNoteServiceContainer()
        let service = NoteService(modelContainer: modelContainer)

        let entry = try service.addEntry(
            rawText: "um original text",
            processedText: "Original text."
        )

        try service.updateEntry(entry.id, text: "Original text. Appended.")

        let fetched = service.allEntries().first
        #expect(fetched?.processedText == "Original text. Appended.")
        #expect(fetched?.rawText == "um original text")
    }

    @Test("NoteService.updateEntry throws entryNotFound for an unknown id")
    func updateEntryUnknownId() throws {
        let modelContainer = try makeNoteServiceContainer()
        let service = NoteService(modelContainer: modelContainer)

        #expect(throws: NoteServiceError.entryNotFound) {
            try service.updateEntry(UUID(), text: "nowhere")
        }
    }

    // MARK: - Entry append

    @Test("NoteService.appendToEntry adds text to the end of the note")
    func appendToEntry() throws {
        let modelContainer = try makeNoteServiceContainer()
        let service = NoteService(modelContainer: modelContainer)
        let entry = try service.addEntry(rawText: "first thought")

        let appended = try service.appendToEntry(entry.id, text: "second thought")

        #expect(appended)
        #expect(service.allEntries().first?.rawText == "first thought second thought")
    }

    @Test("NoteService.appendToEntry returns false and changes nothing for a deleted note")
    func appendToMissingEntry() throws {
        let modelContainer = try makeNoteServiceContainer()
        let service = NoteService(modelContainer: modelContainer)
        let kept = try service.addEntry(rawText: "kept")

        let appended = try service.appendToEntry(UUID(), text: "lost")

        #expect(!appended)
        #expect(service.allEntries().map(\.rawText) == ["kept"])
        #expect(service.allEntries().first?.id == kept.id)
    }

    // MARK: - Entry delete

    @Test("NoteService.deleteEntry removes the entry from storage")
    func deleteEntry() throws {
        let modelContainer = try makeNoteServiceContainer()
        let service = NoteService(modelContainer: modelContainer)

        let entry = try service.addEntry(
            rawText: "to be deleted",
            processedText: nil,
            mode: "raw",
            durationMs: nil,
            language: nil
        )

        try service.deleteEntry(entry.id)

        let context = modelContainer.mainContext
        let all = try context.fetch(FetchDescriptor<NoteEntry>())
        #expect(all.isEmpty)
    }

    @Test("NoteService.deleteEntry leaves other entries intact")
    func deleteEntryLeavesOthers() throws {
        let modelContainer = try makeNoteServiceContainer()
        let service = NoteService(modelContainer: modelContainer)

        let entry1 = try service.addEntry(rawText: "entry 1",
                                       processedText: nil, mode: "raw",
                                       durationMs: nil, language: nil)
        let entry2 = try service.addEntry(rawText: "entry 2",
                                       processedText: nil, mode: "raw",
                                       durationMs: nil, language: nil)

        try service.deleteEntry(entry1.id)

        let context = modelContainer.mainContext
        let all = try context.fetch(FetchDescriptor<NoteEntry>())
        #expect(all.count == 1)
        #expect(all.first?.id == entry2.id)
    }

    @Test("NoteService.deleteEntries removes every selected entry and keeps the rest")
    func deleteEntriesBulk() throws {
        let modelContainer = try makeNoteServiceContainer()
        let service = NoteService(modelContainer: modelContainer)
        let first = try service.addEntry(rawText: "one")
        let second = try service.addEntry(rawText: "two")
        let third = try service.addEntry(rawText: "three")

        try service.deleteEntries([first.id, second.id])

        #expect(service.allEntries().map(\.id) == [third.id])
    }

    // MARK: - Save failure rollback

    @Test("add failure removes the unsaved entry from the live context")
    func addFailureRollsBack() throws {
        let modelContainer = try makeNoteServiceContainer()
        let service = NoteService(
            modelContainer: modelContainer,
            saveContext: { _ in throw NoteServiceInjectedSaveFailure.diskUnavailable }
        )

        #expect(throws: NoteServiceError.self) {
            _ = try service.addEntry(rawText: "Ghost")
        }
        #expect(service.allEntries().isEmpty)
    }

    @Test("delete failure restores the entry in the live context")
    func deleteFailureRollsBack() throws {
        let modelContainer = try makeNoteServiceContainer()
        let service = NoteService(modelContainer: modelContainer)
        let entry = try service.addEntry(rawText: "keep this")
        let failing = NoteService(
            modelContainer: modelContainer,
            saveContext: { _ in throw NoteServiceInjectedSaveFailure.diskUnavailable }
        )

        #expect(throws: NoteServiceError.self) {
            try failing.deleteEntry(entry.id)
        }
        #expect(service.allEntries().map(\.id) == [entry.id])
    }

    @Test("entry update failure restores the previous text")
    func updateFailureRollsBack() throws {
        let modelContainer = try makeNoteServiceContainer()
        let service = NoteService(modelContainer: modelContainer)
        let entry = try service.addEntry(rawText: "original")
        let failing = NoteService(
            modelContainer: modelContainer,
            saveContext: { _ in throw NoteServiceInjectedSaveFailure.diskUnavailable }
        )

        #expect(throws: NoteServiceError.self) {
            try failing.updateEntry(entry.id, text: "unsaved")
        }
        #expect(service.allEntries().first?.rawText == "original")
    }

    @Test("bulk entry delete failure restores every selected entry")
    func bulkDeleteFailureRollsBack() throws {
        let modelContainer = try makeNoteServiceContainer()
        let service = NoteService(modelContainer: modelContainer)
        let first = try service.addEntry(rawText: "one")
        let second = try service.addEntry(rawText: "two")
        let failing = NoteService(
            modelContainer: modelContainer,
            saveContext: { _ in throw NoteServiceInjectedSaveFailure.diskUnavailable }
        )

        #expect(throws: NoteServiceError.self) {
            try failing.deleteEntries([first.id, second.id])
        }
        #expect(Set(service.allEntries().map(\.id)) == [first.id, second.id])
    }
}
