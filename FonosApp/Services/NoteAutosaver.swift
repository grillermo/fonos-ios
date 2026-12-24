import Foundation
import os.log

private let autosaveLog = Logger(subsystem: "com.fonos.ios", category: "NoteAutosaver")

/// Keeps an open note on disk while it is edited, and decides what Done,
/// Cancel and Delete leave behind once the autosaves have already changed the note.
///
/// The editor is not the only writer: a background retry appends its transcript
/// to the stored note. `load` reads the note, so that text is taken into the
/// editor's copy before the copy is written back.
@MainActor
final class NoteAutosaver {
    let originalText: String

    private let load: () -> String?
    private let save: (String) throws -> Void
    private var savedText: String
    /// Set by Done, Cancel and Delete, so a tick during the sheet's closing animation
    /// cannot write over what they decided.
    private var isFinished = false

    init(
        originalText: String,
        load: @escaping () -> String? = { nil },
        save: @escaping (String) throws -> Void
    ) {
        self.originalText = originalText
        self.savedText = originalText
        self.load = load
        self.save = save
    }

    /// Returns the text the editor should show: `text`, plus anything appended
    /// to the stored note since the last save.
    ///
    /// A failure is only logged: the next tick tries again, and Done reports it.
    /// Blank text is skipped because Done refuses to save a blank note.
    @discardableResult
    func autosave(_ text: String) -> String {
        guard !isFinished else { return text }
        let text = takingInAppendedText(text)
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return text }
        do {
            try write(text)
        } catch {
            autosaveLog.error("Autosave failed: \(error.localizedDescription)")
        }
        return text
    }

    /// Done: the note ends up with exactly `text`.
    func commit(_ text: String) throws {
        try write(takingInAppendedText(text))
        isFinished = true
    }

    /// Cancel: the note goes back to the text it opened with.
    func revert() throws {
        try write(originalText)
        isFinished = true
    }

    /// Delete: runs `deleteNote`, then stops saving, so neither a tick nor
    /// the sheet closing writes the deleted note back. A failed delete
    /// rethrows and leaves the note open to edit, still autosaved.
    func delete(_ deleteNote: () throws -> Void) throws {
        try deleteNote()
        isFinished = true
    }

    private func takingInAppendedText(_ text: String) -> String {
        guard let stored = load(), stored != savedText else { return text }
        let merged: String
        if text == savedText {
            merged = stored
        } else {
            // Other writers only append. Should one ever rewrite the note,
            // keep both versions rather than drop either.
            let added = stored.hasPrefix(savedText) ? String(stored.dropFirst(savedText.count)) : stored
            merged = NoteViewModel.appending(String(added.drop(while: \.isWhitespace)), to: text)
        }
        // Taken in now: a failed save must not append it a second time.
        savedText = stored
        return merged
    }

    private func write(_ text: String) throws {
        guard text != savedText else { return }
        try save(text)
        savedText = text
    }
}
