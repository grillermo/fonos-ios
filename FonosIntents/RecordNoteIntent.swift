import AppIntents
import Foundation
import UIKit

enum RecordNoteIntentLaunchError: LocalizedError, Equatable {
    case invalidDeepLink
    case couldNotOpenApp

    var errorDescription: String? {
        switch self {
        case .invalidDeepLink:
            "Fonos could not create the requested note link."
        case .couldNotOpenApp:
            "Fonos could not open the note recorder."
        }
    }
}

// MARK: - RecordNoteIntent

/// AppIntent for Shortcuts / Siri / Back Tap: "Record a Note"
///
/// Opens Fonos on the Notes tab and starts recording a new note.
struct RecordNoteIntent: AppIntent {
    // MARK: - Metadata

    static let title: LocalizedStringResource = "Record a Note"

    static let description = IntentDescription(
        "Opens Fonos and starts recording a voice note.",
        categoryName: "Notes"
    )

    /// Intent opens the app to begin recording.
    static let openAppWhenRun: Bool = true

    // MARK: - Instance accessors (for testability)

    var title: LocalizedStringResource { Self.title }
    var openAppWhenRun: Bool { Self.openAppWhenRun }
    var intentDescription: String? { "Opens Fonos and starts recording a voice note." }

    // MARK: - Perform

    func deepLinkURL() throws -> URL {
        guard let url = URL(string: "fonos://note") else {
            throw RecordNoteIntentLaunchError.invalidDeepLink
        }
        return url
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let url = try deepLinkURL()
        guard await UIApplication.shared.open(url) else {
            throw RecordNoteIntentLaunchError.couldNotOpenApp
        }
        return .result(value: "Fonos opened and requested note recording")
    }
}
