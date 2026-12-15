// NoteQD03: Data model uses UUID IDs and is sync-friendly.
// All IDs are UUID type; no sync tokens or CloudKit metadata in base models.
//
// Verifier: auto
// Level: unit (type introspection via Mirror + SwiftData fetch)
// Run: xcodebuild test -scheme FonosApp -only-testing:FonosAppTests/NoteQD03SyncFriendlyTests

import Testing
import SwiftData
import Foundation
@testable import FonosApp

// MARK: - In-memory container helper

@MainActor
private func makeSyncTestContainer() throws -> ModelContainer {
    let schema = Schema([NoteEntry.self])
    let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
    return try ModelContainer(for: schema, configurations: [config])
}

// MARK: - Tests

@MainActor
struct NoteQD03SyncFriendlyTests {

    // MARK: - UUID types

    @Test("NoteEntry.id is of type UUID")
    func noteEntryIdIsUUID() throws {
        let modelContainer = try makeSyncTestContainer()
        let context = modelContainer.mainContext

        let entry = NoteEntry(
            id: UUID(),
            createdAt: Date(),
            sourceType: "note",
            rawText: "uuid entry",
            processedText: nil,
            mode: "raw",
            durationMs: nil,
            language: nil
        )
        context.insert(entry)
        try context.save()

        let fetched = try context.fetch(FetchDescriptor<NoteEntry>()).first
        guard let id = fetched?.id else {
            Issue.record("NoteEntry.id is nil after fetch")
            return
        }
        let mirror = Mirror(reflecting: id)
        let isUUID = mirror.subjectType == UUID.self
        #expect(isUUID,
                "NoteEntry.id must be UUID, got \(mirror.subjectType)")
    }

    @Test("NoteEntry.id round-trips through SwiftData without losing precision")
    func noteEntryIdRoundTrip() throws {
        let modelContainer = try makeSyncTestContainer()
        let context = modelContainer.mainContext

        let originalId = UUID()
        let entry = NoteEntry(
            id: originalId,
            createdAt: Date(),
            sourceType: "note",
            rawText: "id round-trip",
            processedText: nil,
            mode: "raw",
            durationMs: nil,
            language: nil
        )
        context.insert(entry)
        try context.save()

        let fetched = try context.fetch(FetchDescriptor<NoteEntry>()).first
        #expect(fetched?.id == originalId)
    }

    // MARK: - No sync-specific fields

    @Test("NoteEntry has no CloudKit-specific or sync-token fields")
    func noteEntryHasNoSyncFields() throws {
        let entry = NoteEntry(
            id: UUID(),
            createdAt: Date(),
            sourceType: "note",
            rawText: "sync field check",
            processedText: nil,
            mode: "raw",
            durationMs: nil,
            language: nil
        )
        let mirror = Mirror(reflecting: entry)
        let propertyNames = Set(mirror.children.compactMap { $0.label })

        let forbiddenFields: Set<String> = [
            "ckRecordID", "ckRecord", "syncToken", "changeTag",
            "cloudKitMetadata", "remoteId", "syncStatus", "vectorClock"
        ]
        let violations = propertyNames.intersection(forbiddenFields)
        #expect(violations.isEmpty,
                "NoteEntry must not have CloudKit/sync fields in v1: \(violations)")
    }

    // MARK: - UUID uniqueness

    @Test("Each NoteEntry added by NoteService has a unique UUID")
    func noteEntryUUIDsAreUnique() throws {
        let modelContainer = try makeSyncTestContainer()
        let service = NoteService(modelContainer: modelContainer)

        var ids = Set<UUID>()
        for i in 0..<10 {
            let entry = try service.addEntry(
                rawText: "entry \(i)",
                processedText: nil,
                mode: "raw",
                durationMs: nil,
                language: nil
            )
            ids.insert(entry.id)
        }
        #expect(ids.count == 10)
    }
}
