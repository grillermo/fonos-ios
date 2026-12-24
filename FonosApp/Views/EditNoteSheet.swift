import SwiftUI

/// Opens a note's text for editing, with the cursor at the end so new text
/// can be appended straight away, by typing or with the microphone. The text
/// is saved every second and when the sheet is swiped closed, so there is no
/// Done or Cancel; closing the app loses at most the last second. Text added
/// to the note from elsewhere while it is open (a background retry) shows up
/// in the editor within a second.
struct EditNoteSheet: View {
    @ObservedObject var noteViewModel: NoteViewModel
    let onSave: (String) throws -> Void
    let onDelete: () throws -> Void

    private let entryID: UUID
    // In @State because this view is rebuilt from the note, which the
    // autosaves change: the first autosaver has to outlive those rebuilds.
    @State private var autosaver: NoteAutosaver
    @State private var text: String
    @State private var showRecordSheet = false
    @State private var showCopied = false
    @State private var copiedReset: Task<Void, Never>?
    @State private var confirmDelete = false
    @State private var deleteError: String?
    @FocusState private var isEditing: Bool
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss

    init(
        entry: NoteEntry,
        noteViewModel: NoteViewModel,
        load: @escaping () -> String?,
        onSave: @escaping (String) throws -> Void,
        onDelete: @escaping () throws -> Void
    ) {
        let shownText = entry.processedText ?? entry.rawText
        self.noteViewModel = noteViewModel
        self.onSave = onSave
        self.onDelete = onDelete
        self.entryID = entry.id
        self._autosaver = State(initialValue: NoteAutosaver(originalText: shownText, load: load, save: onSave))
        self._text = State(initialValue: shownText)
    }

    private var isBlank: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottomTrailing) {
                Color(hex: "#1a1917").ignoresSafeArea()

                ResultTextEditor(text: $text, isFocused: $isEditing, maxHeight: .infinity)
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    // Keeps the last lines clear of the microphone.
                    .padding(.bottom, 84)

                MicActionButton {
                    isEditing = false
                    showRecordSheet = true
                }
                .padding(24)

                HStack(spacing: 12) {
                    // Shares the text as shown (edits included) through the system
                    // share sheet, where Shortcuts with "Show in Share Sheet" appear.
                    ShareLink(item: text) {
                        roundIcon("square.and.arrow.up")
                    }
                    .accessibilityLabel("Share")
                    .disabled(isBlank)
                    .opacity(isBlank ? 0.4 : 1)

                    // Copies the text as shown (edits included); the icon turns
                    // into a checkmark for a moment to confirm it.
                    Button(action: copyText) {
                        roundIcon(showCopied ? "checkmark" : "doc.on.doc")
                    }
                    .accessibilityLabel(showCopied ? "Copied" : "Copy")
                    .disabled(isBlank)
                    .opacity(isBlank ? 0.4 : 1)

                    // Deletes the whole note, after a confirmation, and closes
                    // the editor. Works on a blank note too.
                    Button {
                        isEditing = false
                        confirmDelete = true
                    } label: {
                        roundIcon("trash")
                    }
                    .accessibilityLabel("Delete")
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }
            .navigationTitle("Edit Note")
            .navigationBarTitleDisplayMode(.inline)
            .confirmationDialog("Delete this note?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive, action: deleteNote)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This cannot be undone.")
            }
            .alert(
                "Note Could Not Be Deleted",
                isPresented: Binding(
                    get: { deleteError != nil },
                    set: { if !$0 { deleteError = nil } }
                )
            ) {
                Button("OK", role: .cancel) { deleteError = nil }
            } message: {
                Text(deleteError ?? "")
            }
        }
        .onAppear { isEditing = true }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                autosave()
            }
        }
        // The tick stops while the app is suspended, so save on the way out.
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { autosave() }
        }
        // Swiping the sheet down closes it; keep the last edit.
        .onDisappear { autosave() }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showRecordSheet) {
            RecordNoteSheet(
                noteViewModel: noteViewModel,
                appendingTo: entryID,
                onTranscribed: { text = NoteViewModel.appending($0, to: text) },
                onDismiss: { showRecordSheet = false }
            )
        }
    }

    private func autosave() {
        let merged = autosaver.autosave(text)
        if merged != text { text = merged }
    }

    private func deleteNote() {
        do {
            try autosaver.delete(onDelete)
            dismiss()
        } catch {
            deleteError = error.localizedDescription
        }
    }

    private func roundIcon(_ systemName: String) -> some View {
        ZStack {
            Circle()
                .fill(Color(hex: "#fafaf9").opacity(0.1))
                .frame(width: 60, height: 60)
            Image(systemName: systemName)
                .font(.system(size: 22, weight: .medium))
                .foregroundColor(Color(hex: "#fbbf24"))
                .contentTransition(.symbolEffect(.replace))
        }
    }

    private func copyText() {
        UIPasteboard.general.string = text
        withAnimation { showCopied = true }
        copiedReset?.cancel()
        copiedReset = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            withAnimation { showCopied = false }
        }
    }

}
