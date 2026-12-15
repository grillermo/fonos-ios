// NoteINV13: ModelContainer registers DictationSession and NoteEntry.
//
// Verifier: auto
// Levels: static (FonosApp.swift modelContainer includes both model types — checked at build),
//         unit (ModelContainer can be constructed with both types without migration error)
// Run: xcodebuild test -scheme FonosApp -only-testing:FonosAppTests/NoteINV13ContainerTests

import Testing
import SwiftData
import Foundation
@testable import FonosApp

// MARK: - In-memory container helper

@MainActor
private func makeAppSchemaContainer() throws -> ModelContainer {
    let schema = Schema([
        DictationSession.self,
        NoteEntry.self
    ])
    let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
    return try ModelContainer(for: schema, configurations: [config])
}

// MARK: - Tests

@MainActor
struct NoteINV13ContainerTests {

    @Test("Combined ModelContainer mainContext is non-nil and accepts inserts for both types")
    func combinedContainerMainContextAcceptsInserts() throws {
        let container = try makeAppSchemaContainer()
        let context = container.mainContext

        // Insert one instance of each type
        let session = DictationSession(
            id: UUID(),
            date: .now,
            mode: "raw",
            inputText: "test session",
            outputText: "test session",
            destination: "clipboard",
            latencyMs: 100
        )
        let entry = NoteEntry(
            id: UUID(),
            createdAt: .now,
            sourceType: "note",
            rawText: "schema test entry",
            processedText: nil,
            mode: "raw",
            durationMs: nil,
            language: nil
        )

        context.insert(session)
        context.insert(entry)

        // save() must succeed — no migration errors, no constraint violations
        try context.save()

        let sessions = try context.fetch(FetchDescriptor<DictationSession>())
        let entries = try context.fetch(FetchDescriptor<NoteEntry>())

        #expect(sessions.count == 1)
        #expect(entries.count == 1)
    }

    @Test("DictationSession is unaffected when NoteEntry is inserted into same container")
    func dictationSessionUnaffectedByNoteModels() throws {
        let container = try makeAppSchemaContainer()
        let context = container.mainContext

        // Pre-insert a dictation session
        let session = DictationSession(
            id: UUID(),
            date: Date(timeIntervalSince1970: 1_700_000_000),
            mode: "polish",
            inputText: "um yeah so basically",
            outputText: "Essentially,",
            destination: "clipboard",
            latencyMs: 300
        )
        context.insert(session)
        try context.save()

        // Then insert a note
        let entry = NoteEntry(
            id: UUID(),
            createdAt: .now,
            sourceType: "note",
            rawText: "isolation test",
            processedText: nil,
            mode: "raw",
            durationMs: nil,
            language: nil
        )
        context.insert(entry)
        try context.save()

        // Dictation session must still be intact
        let sessions = try context.fetch(FetchDescriptor<DictationSession>())
        #expect(sessions.count == 1)
        #expect(sessions.first?.inputText == "um yeah so basically")
    }

    /// Phones running earlier builds have a store with a `NoteContainer`
    /// table and a `containerId` on every note. Opening it with the flat
    /// schema must migrate in place and keep every note.
    @Test("A store from the notebook era opens with the flat schema and keeps every note")
    func notebookEraStoreMigrates() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("NoteINV13-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("default.store")

        let firstID = UUID()
        let secondID = UUID()
        do {
            let legacy = try ModelContainer(
                for: Schema([
                    DictationSession.self,
                    NotebookEraSchema.NoteContainer.self,
                    NotebookEraSchema.NoteEntry.self
                ]),
                configurations: [ModelConfiguration(url: url, cloudKitDatabase: .none)]
            )
            let context = legacy.mainContext
            let work = NotebookEraSchema.NoteContainer(title: "Work")
            let quick = NotebookEraSchema.NoteContainer(title: "Quick Note")
            context.insert(work)
            context.insert(quick)
            context.insert(NotebookEraSchema.NoteEntry(
                id: firstID,
                createdAt: Date(timeIntervalSince1970: 1_700_000_000),
                rawText: "from work",
                processedText: "From work.",
                containerId: work.id,
                mode: "llm"
            ))
            context.insert(NotebookEraSchema.NoteEntry(
                id: secondID,
                createdAt: Date(timeIntervalSince1970: 1_700_000_100),
                rawText: "from quick note",
                processedText: nil,
                containerId: quick.id,
                mode: "raw"
            ))
            try context.save()
        }

        let current = try ModelContainer(
            for: Schema([DictationSession.self, NoteEntry.self]),
            configurations: [ModelConfiguration(url: url, cloudKitDatabase: .none)]
        )
        let entries = try current.mainContext.fetch(
            FetchDescriptor<NoteEntry>(sortBy: [SortDescriptor(\.createdAt)])
        )
        #expect(entries.map(\.id) == [firstID, secondID])
        #expect(entries.map(\.rawText) == ["from work", "from quick note"])
        #expect(entries.first?.processedText == "From work.")
        #expect(entries.map(\.mode) == ["llm", "raw"])
    }
}

/// The note models as earlier builds stored them, to write a store the way
/// phones still have it.
enum NotebookEraSchema {
    @Model
    final class NoteContainer {
        var id: UUID
        var title: String
        var containerType: String
        var processingMode: String
        var customPrompt: String?
        var sttModelOverride: String?
        var llmModelOverride: String?
        var systemPrompt: String = ""
        var sttLanguage: String?
        var outputLanguage: String?
        var showRawInline: Bool = true
        var siriPhrase: String?
        var createdAt: Date
        var updatedAt: Date

        init(title: String) {
            self.id = UUID()
            self.title = title
            self.containerType = "notebook"
            self.processingMode = "raw"
            self.createdAt = Date()
            self.updatedAt = Date()
        }
    }

    @Model
    final class NoteEntry {
        var id: UUID
        var createdAt: Date
        var sourceType: String
        var rawText: String
        var processedText: String?
        var containerId: UUID
        var mode: String
        var durationMs: Double?
        var language: String?

        init(id: UUID, createdAt: Date, rawText: String, processedText: String?, containerId: UUID, mode: String) {
            self.id = id
            self.createdAt = createdAt
            self.sourceType = "note"
            self.rawText = rawText
            self.processedText = processedText
            self.containerId = containerId
            self.mode = mode
        }
    }
}
