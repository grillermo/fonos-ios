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
/// Opens Fonos on the Notes tab and starts recording a note: a new one, or,
/// given a URL, that article's note.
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

    // MARK: - Parameters

    /// The page the note is about. Fonos keeps one note per URL and adds
    /// each recording to its end.
    @Parameter(title: "URL", description: "Article or page URL to attach this note to.")
    var articleURL: URL?

    /// Heads the note when this URL has no note yet.
    @Parameter(title: "Title", description: "Title for a newly created note.")
    var articleTitle: String?

    // MARK: - Perform

    /// `fonos://note`, plus `url` and `title` when a URL was given. A title
    /// alone is dropped: Fonos only uses it to head an article's note.
    func deepLinkURL() throws -> URL {
        guard var components = URLComponents(string: "fonos://note") else {
            throw RecordNoteIntentLaunchError.invalidDeepLink
        }
        var queryItems: [URLQueryItem] = []
        if let articleURL, !articleURL.absoluteString.isEmpty {
            queryItems.append(URLQueryItem(name: "url", value: articleURL.absoluteString))
            if let title = articleTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
               !title.isEmpty {
                queryItems.append(URLQueryItem(name: "title", value: title))
            }
        }
        components.queryItems = queryItems.isEmpty ? nil : queryItems
        guard let url = components.url else {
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
