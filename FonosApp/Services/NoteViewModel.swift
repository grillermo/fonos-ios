import Foundation
import SwiftUI
import os.log

private let noteVMLog = Logger(subsystem: "com.fonos.ios", category: "NoteViewModel")

// MARK: - NoteViewModel

/// Orchestrates the recording → transcription → storage pipeline for voice notes.
/// Follows the DictationViewModel pattern for provider resolution and audio level polling.
@MainActor
final class NoteViewModel: ObservableObject, @unchecked Sendable {

    // MARK: - Recording State

    enum RecordingState: Equatable {
        case idle
        case recording
        case processing
        case done
        case error(message: String)
    }

    @Published var recordingState: RecordingState = .idle {
        didSet { updateRecordingStopRoute() }
    }
    @Published var audioLevel: Float = 0

    /// The note the last recording created or added to, so the Notes tab can open it.
    /// Cleared when a new recording starts.
    @Published private(set) var lastCreatedEntryID: UUID?

    /// True while permission is pending or a capture is running. This closes
    /// the brief `.idle` window during the system permission sheet so a second
    /// deep link cannot start another recording over an in-flight one.
    var isCapturePendingOrActive: Bool { activeCaptureID != nil }

    // MARK: - Services

    private let noteService: NoteService
    private let audioCapture: any AudioCapturing
    private var levelPollTimer: Timer?
    /// Identifies the capture in flight, so late callbacks from an earlier
    /// one are ignored.
    private var activeCaptureID: UUID?
    private var transcriptHandler: (@MainActor (String) -> Void)?
    private var appendTargetID: UUID?

    // MARK: - Injected providers (for tests)

    private var _testSTT: (any STTProvider)?

    // MARK: - Config (for production provider resolution)

    var config: AppConfig = AppConfig()

    /// Vocab books + mounts: the global mounts feed note STT biasing and
    /// deterministic corrections.
    var vocabStore = VocabStore()

    // MARK: - Pending recordings

    /// Failed recordings kept for retry. Tests swap in a temporary store.
    var pendingStore = PendingRecordingStore.shared

    /// True when the last failure kept its audio, so the sheet can say so.
    /// Cleared when that item is retried successfully or discarded, so the
    /// sheet never claims audio that no longer exists.
    @Published var lastFailureSavedForRetry = false
    private var lastFailurePendingID: UUID?

    /// Pending recordings being retried, for row spinners.
    @Published var retryingPendingIDs: Set<UUID> = []

    /// Retries copy their text. Tests replace this.
    var copyText: @MainActor (String) -> Void = { UIPasteboard.general.string = $0 }

    // MARK: - Init (production)

    init(noteService: NoteService, audioCapture: any AudioCapturing = AudioCaptureService()) {
        self.noteService = noteService
        self.audioCapture = audioCapture
    }

    /// Test/injection initialiser. Overrides are frozen into the same workflow
    /// plan used in production rather than selecting a separate test pipeline.
    init(noteService: NoteService,
         sttProvider: (any STTProvider)?,
         audioCapture: any AudioCapturing = AudioCaptureService()) {
        self.noteService = noteService
        self._testSTT = sttProvider
        self.audioCapture = audioCapture
    }

    // MARK: - Recording Control

    private func updateRecordingStopRoute() {
        if recordingState == .recording, activeCaptureID != nil {
            RecordingStopRouter.shared.register(self) { [weak self] in
                self?.stopRecording()
            }
        } else {
            RecordingStopRouter.shared.unregister(self)
        }
    }

    /// With `onTranscribed`, the recording's text goes to that closure instead
    /// of being stored, which is how an open note takes dictated text.
    /// `appendingTo` names the note the text goes into (or, with
    /// `onTranscribed`, the note a failed run retries into).
    func startRecording(
        appendingTo entryID: UUID? = nil,
        onTranscribed: (@MainActor (String) -> Void)? = nil
    ) {
        PendingRecordingPlayer.shared.stop()
        guard activeCaptureID == nil,
              (recordingState == .idle || {
            if case .done = recordingState { return true }
            if case .error = recordingState { return true }
            return false
        }()) else { return }
        let captureID = UUID()
        activeCaptureID = captureID
        transcriptHandler = onTranscribed
        appendTargetID = entryID
        lastCreatedEntryID = nil
        clearSavedForRetryFlag()

        let permission = audioCapture.micPermissionStatus()
        switch permission {
        case .granted:
            doStartCapture(captureID)
        case .undetermined:
            Task { @MainActor in
                let granted = await audioCapture.requestMicPermission()
                if granted, activeCaptureID == captureID {
                    doStartCapture(captureID)
                } else {
                    activeCaptureID = nil
                    clearSavedForRetryFlag()
                    recordingState = .error(message: "Microphone permission is required.")
                }
            }
        case .denied:
            activeCaptureID = nil
            clearSavedForRetryFlag()
            recordingState = .error(message: "Microphone permission denied.")
        @unknown default:
            activeCaptureID = nil
            clearSavedForRetryFlag()
            recordingState = .error(message: "Microphone permission unavailable.")
        }
    }

    private func doStartCapture(_ captureID: UUID) {
        recordingState = .recording
        startLevelPolling()
        audioCapture.startCapture(
            onInterruption: { [weak self] in
                Task { @MainActor in
                    guard let self, self.activeCaptureID == captureID else { return }
                    self.activeCaptureID = nil
                    self.stopLevelPolling()
                    self.clearSavedForRetryFlag()
                    self.recordingState = .error(message: "Recording was interrupted.")
                }
            },
            onMaximumDurationReached: { [weak self] wavData in
                Task { @MainActor in
                    guard let self, self.activeCaptureID == captureID else { return }
                    self.activeCaptureID = nil
                    self.stopLevelPolling()
                    guard let wavData, !wavData.isEmpty else {
                        self.clearSavedForRetryFlag()
                        self.recordingState = .error(
                            message: "Recording reached the five-minute limit, but the audio could not be finalized."
                        )
                        return
                    }
                    self.recordingState = .processing
                    await self.recordAndStore(
                        audioData: wavData,
                        appendingTo: self.appendTargetID,
                        onTranscribed: self.transcriptHandler
                    )
                }
            },
            completion: { [weak self] error in
                Task { @MainActor in
                    guard let self else { return }
                    if let error {
                        self.activeCaptureID = nil
                        self.clearSavedForRetryFlag()
                        self.recordingState = .error(message: error.localizedDescription)
                        self.stopLevelPolling()
                    }
                }
            }
        )
    }

    func stopRecording() {
        guard case .recording = recordingState else { return }
        stopLevelPolling()
        activeCaptureID = nil

        // An empty capture must not be uploaded: the server cannot probe a
        // zero-byte file and answers HTTP 415 "Unsupported audio". It still
        // goes in the queue, as a 0:00 row, so the failure can be told apart
        // from a 415 on real audio.
        guard let wavData = audioCapture.stopCapture(), !wavData.isEmpty else {
            clearSavedForRetryFlag()
            recordingState = .processing
            let entryID = appendTargetID
            Task {
                let message = PendingRecordingStore.noAudioMessage
                await keepForRetry(
                    audio: Data(),
                    appendingTo: entryID,
                    error: message,
                    permanent: true
                )
                recordingState = .error(message: message)
            }
            return
        }
        recordingState = .processing

        let onTranscribed = transcriptHandler
        let entryID = appendTargetID
        Task {
            await recordAndStore(
                audioData: wavData,
                appendingTo: entryID,
                onTranscribed: onTranscribed
            )
        }
    }

    // MARK: - Core workflow

    /// Run the note workflow (transcription only); the result is appended to
    /// `entryID` while that note exists, otherwise stored as a new note.
    /// Dictate, keyboard and Notes share provider resolution, vocabulary,
    /// correction and tracing. A failure keeps the audio so it can be retried.
    func recordAndStore(
        audioData: Data,
        appendingTo entryID: UUID? = nil,
        onTranscribed: (@MainActor (String) -> Void)? = nil
    ) async {
        clearSavedForRetryFlag()

        do {
            let result = try await runRecipe(audioData: audioData)
            if let onTranscribed {
                onTranscribed(result.rawText)
            } else if let entryID, try noteService.appendToEntry(entryID, text: result.rawText) {
                lastCreatedEntryID = entryID
            } else {
                let entry = try persist(result)
                lastCreatedEntryID = entry.id
            }
            recordingState = .done
        } catch {
            noteVMLog.error("Note workflow failed: \(error.localizedDescription)")
            if PendingRecordingStore.shouldKeep(error: error, audio: audioData) {
                await keepForRetry(
                    audio: audioData,
                    appendingTo: entryID,
                    error: error.localizedDescription,
                    permanent: PendingRecordingFailure.classify(error) == .permanent
                )
            }
            recordingState = .error(message: error.localizedDescription)
        }
    }

    /// Adds a failed recording to the retry queue, and flags it for the sheet.
    private func keepForRetry(
        audio: Data,
        appendingTo entryID: UUID?,
        error message: String,
        permanent: Bool
    ) async {
        let store = pendingStore
        do {
            // Encoding a five-minute clip must not block the main actor.
            let saved = try await Task.detached(priority: .userInitiated) {
                try store.save(
                    wav: audio,
                    surface: .note,
                    noteEntryID: entryID,
                    error: message,
                    autoRetryStopped: permanent
                )
            }.value
            lastFailurePendingID = saved.id
            lastFailureSavedForRetry = true
        } catch {
            noteVMLog.error("Could not keep the recording for retry: \(error.localizedDescription)")
        }
    }

    /// True while a recording or its transcription is in progress.
    var isRunBusy: Bool {
        recordingState == .recording || recordingState == .processing
    }

    /// Retry with the current settings: the text goes to the end of the note
    /// it was recorded for, or into a new note when it had none or that note
    /// is gone. Either way it is then copied.
    @discardableResult
    func retryPendingRecording(_ id: UUID, copy: Bool = true) async throws -> String {
        guard !retryingPendingIDs.contains(id) else { throw PendingRecordingError.alreadyRetrying }
        guard let pending = pendingStore.recording(id: id) else { throw PendingRecordingError.notFound }
        retryingPendingIDs.insert(id)
        defer { retryingPendingIDs.remove(id) }

        do {
            let audioData = try pendingStore.audio(id: id)
            let text = try await transcribeAndStore(
                audioData: audioData,
                appendingTo: pending.noteEntryID
            )
            pendingStore.discard(id: id)
            clearSavedForRetryFlag(for: id)
            if copy { copyText(text) }
            return text
        } catch {
            // A cancelled retry is not a failed attempt.
            if !(error is CancellationError) {
                pendingStore.recordAttempt(id: id, failure: error)
            }
            throw error
        }
    }

    /// Returns false, changing nothing, while the item is being retried.
    @discardableResult
    func discardPendingRecording(_ id: UUID) -> Bool {
        guard !retryingPendingIDs.contains(id) else { return false }
        pendingStore.discard(id: id)
        clearSavedForRetryFlag(for: id)
        return true
    }

    /// Forgets which failure was kept, so the record sheet's "saved for
    /// retry" message only ever accompanies the failure that was saved.
    private func clearSavedForRetryFlag() {
        lastFailurePendingID = nil
        lastFailureSavedForRetry = false
    }

    private func clearSavedForRetryFlag(for id: UUID) {
        if lastFailurePendingID == id {
            lastFailurePendingID = nil
            lastFailureSavedForRetry = false
        }
    }

    /// Runs the note recipe and stores the text, at the end of `entryID`
    /// if that note still exists, otherwise as a new note. Returns the text.
    private func transcribeAndStore(
        audioData: Data,
        appendingTo entryID: UUID? = nil
    ) async throws -> String {
        let result = try await runRecipe(audioData: audioData)
        if let entryID, try noteService.appendToEntry(entryID, text: result.rawText) {
            return result.rawText
        }
        return try persist(result).rawText
    }

    private func runRecipe(audioData: Data) async throws -> VoiceWorkflowResult {
        let recipe = NotePipeline.workflowRecipe()
        let factory = VoiceWorkflowPlanFactory(
            config: config,
            vocabStore: vocabStore,
            sttProviderOverride: _testSTT,
            effectiveVocabularyBooks: vocabStore.effectiveBooks(modeID: nil)
        )
        let compilation = try factory.compile(
            definition: recipe.definition,
            catalog: recipe.catalog,
            legacyScopeID: nil,
            supportedOutputTypes: ["return_to_caller"],
            resolveOutput: { _ in ReturnToCallerVoiceWorkflowOutput() }
        )
        return try await VoiceWorkflowEngine().run(
            VoiceWorkflowRunInput(audioData: audioData),
            using: compilation.plan
        )
    }

    /// Adds dictated text to the end of a note, separated by one space unless
    /// the note is empty or already ends in whitespace.
    static func appending(_ addition: String, to text: String) -> String {
        guard !text.isEmpty, text.last?.isWhitespace == false else { return text + addition }
        return addition.isEmpty ? text : text + " " + addition
    }

    private func persist(_ result: VoiceWorkflowResult) throws -> NoteEntry {
        try noteService.addEntry(rawText: result.rawText)
    }

    // MARK: - Audio Level Polling

    private func startLevelPolling() {
        levelPollTimer?.invalidate()
        levelPollTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            // This timer is created by the @MainActor view model, so it is
            // attached to the main run loop. Make that executor guarantee
            // explicit to Swift 6 without spawning an untracked Task per tick.
            MainActor.assumeIsolated {
                guard let self else { return }
                let level = self.audioCapture.currentAudioLevel
                if abs(self.audioLevel - level) > 0.01 {
                    self.audioLevel = level
                }
            }
        }
    }

    private func stopLevelPolling() {
        levelPollTimer?.invalidate()
        levelPollTimer = nil
        audioLevel = 0
    }
}
