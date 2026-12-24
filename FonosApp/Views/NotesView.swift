import SwiftUI
import SwiftData

/// The Notes tab: one list of every note, newest first.
struct NotesView: View {

    @StateObject private var noteViewModel: NoteViewModel
    private let noteService: NoteService
    private let recordingRequest: NoteRecordingDeepLinkRequest?

    @State private var entries: [NoteEntry] = []
    @State private var pendingRecordings: [PendingRecording] = []
    @State private var isRecording = false
    /// The article note a deep-link recording goes into; nil for a new note.
    @State private var recordingTargetEntryID: UUID?
    @State private var editingEntry: NoteEntry?
    /// A deep link that arrived over the editor or the record sheet, held
    /// until that sheet has closed.
    @State private var requestAwaitingSheetClose: NoteRecordingDeepLinkRequest?
    @State private var handledRecordingRequestID: UUID?
    @State private var routeError: String?
    @State private var persistenceError: String?
    @State private var retryError: String?

    // MARK: - Init

    /// Default init for use in ContentView — creates its own NoteService.
    init() {
        // Use an in-memory container for preview/default initialisation.
        // In production, ContentView passes a real container.
        let schema = Schema([NoteEntry.self])
        let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = (try? ModelContainer(for: schema, configurations: [config]))
            ?? { fatalError("Cannot create default ModelContainer") }()
        let service = NoteService(modelContainer: container)
        self._noteViewModel = StateObject(wrappedValue: NoteViewModel(noteService: service))
        self.noteService = service
        self.recordingRequest = nil
    }

    init(
        noteService: NoteService,
        noteViewModel: NoteViewModel,
        recordingRequest: NoteRecordingDeepLinkRequest? = nil
    ) {
        self.noteService = noteService
        self._noteViewModel = StateObject(wrappedValue: noteViewModel)
        self.recordingRequest = recordingRequest
    }

    // MARK: - Body

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottomTrailing) {
                Color(hex: "#1a1917")
                    .ignoresSafeArea()

                Group {
                    if entries.isEmpty && pendingRecordings.isEmpty {
                        emptyState
                    } else {
                        entriesList
                    }
                }

                MicActionButton {
                    recordingTargetEntryID = nil
                    isRecording = true
                }
                    .padding(24)
            }
            .navigationTitle("Notes")
            .navigationBarTitleDisplayMode(.large)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button {
                            shareExport(format: .markdown)
                        } label: {
                            Label("Export as Markdown", systemImage: "doc.text")
                        }
                        Button {
                            shareExport(format: .json)
                        } label: {
                            Label("Export as JSON", systemImage: "curlybraces")
                        }
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                            .foregroundColor(Color(hex: "#fafaf9").opacity(0.7))
                    }
                }
            }
            .onAppear { reloadEntries() }
            .onReceive(NotificationCenter.default.publisher(for: .pendingRecordingsChanged)) { _ in
                // A successful retry discards the item and changes a note.
                reloadEntries()
            }
            // Captured so that `body` reads the target: a sheet closure that
            // alone reads a @State can see its old value on first presentation.
            .sheet(isPresented: $isRecording, onDismiss: openRecordedNote) { [recordingTargetEntryID] in
                RecordNoteSheet(
                    noteViewModel: noteViewModel,
                    appendingTo: recordingTargetEntryID,
                    onDismiss: { isRecording = false }
                )
            }
            .sheet(item: $editingEntry, onDismiss: editorDismissed) { entry in
                EditNoteSheet(
                    entry: entry,
                    noteViewModel: noteViewModel,
                    load: { noteService.shownText(of: entry.id) },
                    onSave: { try noteService.updateEntry(entry.id, text: $0) },
                    onDelete: {
                        try noteService.deleteEntries([entry.id])
                        // Drop the deleted model at once, so neither this sheet
                        // nor the list reads it again while the sheet closes.
                        editingEntry = nil
                        reloadEntries()
                    }
                )
            }
            .alert(
                "Notes Unavailable",
                isPresented: Binding(
                    get: { routeError != nil },
                    set: { if !$0 { routeError = nil } }
                )
            ) {
                Button("OK", role: .cancel) { routeError = nil }
            } message: {
                Text(routeError ?? "")
            }
            .alert(
                "Entry Could Not Be Deleted",
                isPresented: Binding(
                    get: { persistenceError != nil },
                    set: { if !$0 { persistenceError = nil } }
                )
            ) {
                Button("OK", role: .cancel) { persistenceError = nil }
            } message: {
                Text(persistenceError ?? "")
            }
            .alert(
                "Retry Failed",
                isPresented: Binding(
                    get: { retryError != nil },
                    set: { if !$0 { retryError = nil } }
                )
            ) {
                Button("OK", role: .cancel) { retryError = nil }
            } message: {
                Text(retryError ?? "")
            }
        }
        .preferredColorScheme(.dark)
        // Not `.task`: it would rerun each time the list reappears.
        .onChange(of: recordingRequest?.id, initial: true) {
            guard let recordingRequest,
                  handledRecordingRequestID != recordingRequest.id else { return }
            handledRecordingRequestID = recordingRequest.id
            openAndRecord(request: recordingRequest)
        }
    }

    // MARK: - Empty State

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "mic.circle")
                .font(.system(size: 56, weight: .light))
                .foregroundColor(Color(hex: "#fafaf9").opacity(0.2))
            Text("No entries yet")
                .font(.system(size: 17, weight: .medium))
                .foregroundColor(Color(hex: "#fafaf9").opacity(0.4))
            Text("Tap the mic button to record your first note")
                .font(.system(size: 14))
                .foregroundColor(Color(hex: "#fafaf9").opacity(0.3))
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Entries List

    private var entriesList: some View {
        List {
            ForEach(pendingRecordings) { recording in
                PendingRecordingRow(
                    recording: recording,
                    title: recording.noteEntryID == nil
                        ? String(localized: "Voice note")
                        : String(localized: "Addition to a note"),
                    isRetrying: noteViewModel.retryingPendingIDs.contains(recording.id),
                    onRetry: { retry(recording.id) },
                    onDiscard: { noteViewModel.discardPendingRecording(recording.id) }
                )
                .listRowBackground(Color(hex: "#1a1917"))
                .listRowSeparator(.hidden)
            }
            ForEach(entries, id: \.id) { entry in
                Button {
                    editingEntry = entry
                } label: {
                    EntryRow(entry: entry)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(Color(hex: "#1a1917"))
                .listRowSeparatorTint(Color(hex: "#fafaf9").opacity(0.08))
            }
            .onDelete { indexSet in
                let ids = indexSet.map { entries[$0].id }
                do {
                    try noteService.deleteEntries(ids)
                    reloadEntries()
                } catch {
                    persistenceError = error.localizedDescription
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    // MARK: - Helpers

    private func reloadEntries() {
        entries = noteService.allEntries()
        pendingRecordings = noteViewModel.pendingStore.pending(for: .notes)
    }

    /// After a recording sheet closes, opens the note it wrote to (a new note
    /// or the article's note) for editing, cursor at the end, instead of
    /// leaving the user on the list.
    private func openRecordedNote() {
        recordingTargetEntryID = nil
        reloadEntries()
        // A link is waiting: record for it rather than opening the editor.
        if replayHeldRequest() { return }
        guard noteViewModel.recordingState == .done,
              let id = noteViewModel.lastCreatedEntryID,
              let entry = entries.first(where: { $0.id == id }) else { return }
        editingEntry = entry
    }

    private func editorDismissed() {
        reloadEntries()
        _ = replayHeldRequest()
    }

    private func replayHeldRequest() -> Bool {
        guard let request = requestAwaitingSheetClose else { return false }
        requestAwaitingSheetClose = nil
        openAndRecord(request: request)
        return true
    }

    private func retry(_ id: UUID) {
        Task {
            do {
                try await noteViewModel.retryPendingRecording(id)
            } catch is CancellationError {
                // Cancelled, not failed: nothing to report.
            } catch {
                retryError = error.localizedDescription
            }
            reloadEntries()
        }
    }

    /// Exports every note (chronological order) and presents the share sheet.
    private func shareExport(format: NoteExportFormat) {
        let chronological = Array(noteService.allEntries().reversed())
        guard let url = try? noteService.exportFileURL(entries: chronological, format: format) else {
            return
        }

        guard let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
              let rootVC = windowScene.windows.first?.rootViewController else {
            return
        }
        let activityVC = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        var presenter = rootVC
        while let presented = presenter.presentedViewController {
            presenter = presented
        }
        presenter.present(activityVC, animated: true)
    }

    /// Starts recording for a deep link (into the article's note when the link
    /// names a URL, else a new note) unless one is already starting or in
    /// progress. An open editor is closed first, and recording starts once it
    /// has: it saves as it closes, and left open it would hold an older copy of
    /// the note than the one the transcript is added to. A record sheet still
    /// showing how the last recording ended is closed first too: it only
    /// starts recording as it appears.
    private func openAndRecord(request: NoteRecordingDeepLinkRequest) {
        guard !noteViewModel.isCapturePendingOrActive else {
            routeError = "A voice note is already starting or recording. Finish it before starting another."
            return
        }
        switch noteViewModel.recordingState {
        case .recording, .processing:
            routeError = "A voice note is already in progress. Finish it before starting another."
            return
        case .idle, .done, .error:
            break
        }
        // A second link while a sheet is closing replaces the first.
        guard editingEntry == nil, !isRecording, requestAwaitingSheetClose == nil else {
            requestAwaitingSheetClose = request
            editingEntry = nil
            isRecording = false
            return
        }
        if let url = request.url {
            do {
                let entry = try noteService.findOrCreateEntry(sourceURL: url, title: request.title)
                recordingTargetEntryID = entry.id
                reloadEntries()
            } catch {
                routeError = error.localizedDescription
                return
            }
        } else {
            recordingTargetEntryID = nil
        }
        isRecording = true
    }
}

// MARK: - EntryRow

private struct EntryRow: View {
    let entry: NoteEntry

    private var hasDistinctRaw: Bool {
        guard let processed = entry.processedText else { return false }
        return processed != entry.rawText
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(entry.createdAt, style: .time)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(Color(hex: "#fafaf9").opacity(0.4))

            Text(entry.processedText ?? entry.rawText)
                .font(.system(size: 15))
                .foregroundColor(Color(hex: "#fafaf9"))
                .lineLimit(4)
                .multilineTextAlignment(.leading)

            // Notes from earlier builds may carry AI-processed text; show what
            // the transcription heard beneath it.
            if hasDistinctRaw {
                Text(entry.rawText)
                    .font(.system(size: 12))
                    .foregroundColor(Color(hex: "#fafaf9").opacity(0.35))
                    .lineLimit(4)
            }
        }
        .padding(.vertical, 8)
        .contextMenu {
            if hasDistinctRaw {
                Button {
                    UIPasteboard.general.string = entry.rawText
                } label: {
                    Label("Copy raw transcript", systemImage: "doc.on.doc")
                }
            }
            Button {
                UIPasteboard.general.string = entry.processedText ?? entry.rawText
            } label: {
                Label("Copy text", systemImage: "doc.on.doc.fill")
            }
        }
    }
}

#Preview {
    NotesView()
}
