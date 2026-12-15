import Foundation
import SwiftData

/// Persisted voice note entry (text-only after transcription).
@Model
final class NoteEntry {
    var id: UUID
    var createdAt: Date
    var sourceType: String
    var rawText: String
    var processedText: String?
    var mode: String
    var durationMs: Double?
    var language: String?
    /// Normalized article URL (see `ArticleURLNormalizer`); one note per URL.
    /// Nil for ordinary notes. Optional, so the SwiftData migration is lightweight.
    var sourceURL: String?
    /// Title of the article, used to name the note's iCloud Drive file.
    var sourceTitle: String?

    init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        sourceType: String = "note",
        rawText: String = "",
        processedText: String? = nil,
        mode: String = "raw",
        durationMs: Double? = nil,
        language: String? = nil,
        sourceURL: String? = nil,
        sourceTitle: String? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.sourceType = sourceType
        self.rawText = rawText
        self.processedText = processedText
        self.mode = mode
        self.durationMs = durationMs
        self.language = language
        self.sourceURL = sourceURL
        self.sourceTitle = sourceTitle
    }
}
