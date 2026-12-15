// NoteINV06: Record flow pipeline — AudioCaptureService → shared VoiceWorkflowEngine
// → NoteService.addEntry() — produces a NoteEntry with the transcript as its text.
// Notes have no AI step: the recipe is microphone → STT → return to caller.
//
// Verifier: auto
// Level: unit (mocked STT provider with an in-memory NoteService)
// Run: xcodebuild test -scheme FonosApp -only-testing:FonosAppTests/NoteINV06RecordFlowTests

import Testing
import SwiftData
import Foundation
import AVFoundation
import SwiftUI
@testable import FonosApp

// MARK: - Mock STT provider

private func legacyRecordPermission(
    _ permission: AVAudioApplication.recordPermission
) -> AVAudioSession.RecordPermission {
    guard let result = AVAudioSession.RecordPermission(
        rawValue: UInt(permission.rawValue)
    ) else {
        preconditionFailure("Unexpected AVAudioApplication record-permission value")
    }
    return result
}

/// Immediately returns a canned transcript without touching the microphone.
private final class MockSTTProvider: STTProvider, @unchecked Sendable {
    var transcript: String
    var shouldThrow: Bool

    init(transcript: String = "mock transcribed text", shouldThrow: Bool = false) {
        self.transcript = transcript
        self.shouldThrow = shouldThrow
    }

    func transcribe(audioData: Data, language: String?) async throws -> String {
        if shouldThrow { throw STTError.transcriptionFailed }
        return transcript
    }
}

private final class NoteCaptureDouble: AudioCapturing, @unchecked Sendable {
    var currentAudioLevel: Float = 0
    var isRecording = false
    var isStarting = false
    private var maximumHandler: (@Sendable (Data?) -> Void)?

    func micPermissionStatus() -> AVAudioSession.RecordPermission {
        legacyRecordPermission(.granted)
    }
    func requestMicPermission() async -> Bool { true }

    func startCapture(
        onInterruption: @escaping @Sendable () -> Void,
        onMaximumDurationReached: @escaping @Sendable (Data?) -> Void,
        completion: @escaping @Sendable (Error?) -> Void
    ) -> AudioCaptureStartToken {
        isRecording = true
        maximumHandler = onMaximumDurationReached
        completion(nil)
        return AudioCaptureStartToken()
    }

    @MainActor
    func stopCapture() -> Data? {
        isRecording = false
        return Data([0])
    }

    func reachMaximumDuration(with data: Data) {
        isRecording = false
        maximumHandler?(data)
    }
}

private enum NoteSaveFailure: LocalizedError {
    case diskUnavailable

    var errorDescription: String? { "Test storage unavailable" }
}

// MARK: - In-memory container helper

@MainActor
private func makeRecordFlowContainer() throws -> ModelContainer {
    let schema = Schema([NoteEntry.self])
    let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
    return try ModelContainer(for: schema, configurations: [config])
}

// MARK: - View helpers

@MainActor
private func waitUntil(_ condition: () -> Bool) async throws {
    for _ in 0..<250 where !condition() {
        try await Task.sleep(for: .milliseconds(20))
    }
    try #require(condition())
}

@MainActor
private func textView(in view: UIView?) -> UITextView? {
    guard let view else { return nil }
    return view as? UITextView ?? view.subviews.lazy.compactMap { textView(in: $0) }.first
}

// MARK: - Tests

@MainActor
struct NoteINV06RecordFlowTests {

    // MARK: - Happy path

    @Test("Return stops a note recording and transcribes the audio so far")
    func routerStopsNoteRecording() async throws {
        let modelContainer = try makeRecordFlowContainer()
        let noteService = NoteService(modelContainer: modelContainer)
        let capture = NoteCaptureDouble()
        let viewModel = NoteViewModel(
            noteService: noteService,
            sttProvider: MockSTTProvider(transcript: "stopped by return"),
            audioCapture: capture
        )

        viewModel.startRecording()
        #expect(RecordingStopRouter.shared.isRegistered(viewModel))

        RecordingStopRouter.shared.stop(viewModel)

        #expect(!RecordingStopRouter.shared.isRegistered(viewModel))
        #expect(!capture.isRecording)
        #expect(viewModel.recordingState == .processing)
    }

    @Test("Record flow creates a raw NoteEntry with the STT transcript as rawText")
    func recordFlowRawMode() async throws {
        let modelContainer = try makeRecordFlowContainer()
        let noteService = NoteService(modelContainer: modelContainer)

        let sttMock = MockSTTProvider(transcript: "hello world from mic")
        let viewModel = NoteViewModel(
            noteService: noteService,
            sttProvider: sttMock
        )

        // Simulate the full record → transcribe → store pipeline
        await viewModel.recordAndStore(audioData: Data(repeating: 0, count: 64))

        let entries = noteService.allEntries()
        #expect(entries.count == 1)
        #expect(entries.first?.rawText == "hello world from mic")
        #expect(entries.first?.mode == "raw")
        // Notes never run an LLM, so there is no processed text.
        #expect(entries.first?.processedText == nil)
        #expect(entries.first?.language == nil)
        #expect(viewModel.recordingState == .done)
        #expect(viewModel.lastCreatedEntryID == entries.first?.id)
    }

    @Test("Each recording becomes its own note, newest first")
    func eachRecordingIsANewNote() async throws {
        let modelContainer = try makeRecordFlowContainer()
        let noteService = NoteService(modelContainer: modelContainer)
        let sttMock = MockSTTProvider(transcript: "first")
        let viewModel = NoteViewModel(noteService: noteService, sttProvider: sttMock)

        await viewModel.recordAndStore(audioData: Data(repeating: 0, count: 64))
        sttMock.transcript = "second"
        await viewModel.recordAndStore(audioData: Data(repeating: 0, count: 64))

        #expect(noteService.allEntries().map(\.rawText) == ["second", "first"])
    }

    @Test("Five-minute capture limit automatically completes the note workflow")
    func captureLimitAutomaticallyStoresNote() async throws {
        let modelContainer = try makeRecordFlowContainer()
        let noteService = NoteService(modelContainer: modelContainer)
        let capture = NoteCaptureDouble()
        let viewModel = NoteViewModel(
            noteService: noteService,
            sttProvider: MockSTTProvider(transcript: "bounded transcript"),
            audioCapture: capture
        )

        viewModel.startRecording()
        capture.reachMaximumDuration(with: Data([1, 2, 3]))
        for _ in 0..<20 where noteService.allEntries().isEmpty {
            await Task.yield()
        }

        #expect(viewModel.recordingState == .done)
        #expect(noteService.allEntries().first?.rawText == "bounded transcript")
    }

    // MARK: - STT failure: no entry created

    @Test("Record flow does not create NoteEntry when STT throws")
    func recordFlowSTTFailure() async throws {
        let modelContainer = try makeRecordFlowContainer()
        let noteService = NoteService(modelContainer: modelContainer)

        let sttMock = MockSTTProvider(shouldThrow: true)
        let viewModel = NoteViewModel(
            noteService: noteService,
            sttProvider: sttMock
        )

        await viewModel.recordAndStore(audioData: Data(repeating: 0, count: 64))

        // No entry should be created when STT fails
        #expect(noteService.allEntries().isEmpty)
    }

    @Test("Record flow reports a SwiftData save failure instead of showing Saved")
    func recordFlowSaveFailureIsVisible() async throws {
        let modelContainer = try makeRecordFlowContainer()
        let noteService = NoteService(
            modelContainer: modelContainer,
            saveContext: { _ in throw NoteSaveFailure.diskUnavailable }
        )
        let viewModel = NoteViewModel(
            noteService: noteService,
            sttProvider: MockSTTProvider(transcript: "must not become a ghost note")
        )

        await viewModel.recordAndStore(audioData: Data(repeating: 0, count: 64))

        #expect(noteService.allEntries().isEmpty)
        guard case .error(let message) = viewModel.recordingState else {
            Issue.record("Expected a visible storage error")
            return
        }
        #expect(message.contains("could not be saved"))
        #expect(message.contains("Test storage unavailable"))
    }

    // MARK: - Recording into an article note

    @Test("A recording aimed at a note is added to its end, and that note is reported")
    func recordingAppendsToTargetNote() async throws {
        let noteService = NoteService(modelContainer: try makeRecordFlowContainer())
        let article = try noteService.findOrCreateEntry(sourceURL: "https://example.com/a", title: "A")
        let sttMock = MockSTTProvider(transcript: "first thought")
        let viewModel = NoteViewModel(noteService: noteService, sttProvider: sttMock)

        await viewModel.recordAndStore(audioData: Data(repeating: 0, count: 64), appendingTo: article.id)
        sttMock.transcript = "second thought"
        await viewModel.recordAndStore(audioData: Data(repeating: 0, count: 64), appendingTo: article.id)

        let entries = noteService.allEntries()
        #expect(entries.count == 1)
        #expect(entries.first?.rawText == "# A\nhttps://example.com/a\n\nfirst thought second thought")
        #expect(viewModel.lastCreatedEntryID == article.id)
        #expect(viewModel.recordingState == .done)
    }

    @Test("A recording aimed at a deleted note becomes a new note")
    func recordingForDeletedNoteCreatesOne() async throws {
        let noteService = NoteService(modelContainer: try makeRecordFlowContainer())
        let article = try noteService.findOrCreateEntry(sourceURL: "https://example.com/a", title: "A")
        try noteService.deleteEntry(article.id)
        let viewModel = NoteViewModel(
            noteService: noteService,
            sttProvider: MockSTTProvider(transcript: "orphan thought")
        )

        await viewModel.recordAndStore(audioData: Data(repeating: 0, count: 64), appendingTo: article.id)

        let entries = noteService.allEntries()
        #expect(entries.map(\.rawText) == ["orphan thought"])
        #expect(viewModel.lastCreatedEntryID == entries.first?.id)
    }

    @Test("Stopping a recording started for a note appends to that note")
    func stopRecordingAppendsToTarget() async throws {
        let noteService = NoteService(modelContainer: try makeRecordFlowContainer())
        let article = try noteService.findOrCreateEntry(sourceURL: "https://example.com/a", title: nil)
        let viewModel = NoteViewModel(
            noteService: noteService,
            sttProvider: MockSTTProvider(transcript: "spoken"),
            audioCapture: NoteCaptureDouble()
        )

        viewModel.startRecording(appendingTo: article.id)
        viewModel.stopRecording()
        for _ in 0..<50 where viewModel.recordingState == .processing {
            try await Task.sleep(for: .milliseconds(20))
        }

        #expect(viewModel.recordingState == .done)
        #expect(noteService.allEntries().map(\.rawText) == ["https://example.com/a\n\nspoken"])
        #expect(viewModel.lastCreatedEntryID == article.id)
    }

    // MARK: - Deep link while the editor is open

    /// Hosts the real view, because the bug is in which sheet SwiftUI presents.
    @Test("A link arriving while the note editor is open closes it, then records into the note")
    func linkClosesEditorThenRecords() async throws {
        let noteService = NoteService(modelContainer: try makeRecordFlowContainer())
        let sttMock = MockSTTProvider(transcript: "first thought")
        let capture = NoteCaptureDouble()
        let viewModel = NoteViewModel(noteService: noteService, sttProvider: sttMock, audioCapture: capture)
        func link() -> NotesView {
            NotesView(
                noteService: noteService,
                noteViewModel: viewModel,
                recordingRequest: NoteRecordingDeepLinkRequest(url: "https://example.com/a", title: "A")
            )
        }

        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: link())
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        try await waitUntil { capture.isRecording }
        viewModel.stopRecording()
        // The recording sheet closes itself and the note's editor opens.
        try await waitUntil { textView(in: host.presentedViewController?.view) != nil }
        let editor = try #require(textView(in: host.presentedViewController?.view))
        // Typed just before the link, so only the closing save can keep it.
        editor.selectedRange = NSRange(location: editor.text.utf16.count, length: 0)
        editor.insertText(" typed")

        sttMock.transcript = "second thought"
        host.rootView = link()
        try await waitUntil { capture.isRecording }
        // The recording sheet is up, with no editor under or over it.
        #expect(textView(in: host.presentedViewController?.view) == nil)
        #expect(host.presentedViewController?.presentedViewController == nil)
        viewModel.stopRecording()
        let expected = "# A\nhttps://example.com/a\n\nfirst thought typed second thought"
        // The editor comes back afterwards, showing everything.
        try await waitUntil { textView(in: host.presentedViewController?.view)?.text == expected }
        #expect(noteService.allEntries().map(\.rawText) == [expected])
    }

    // MARK: - Workflow recipe

    @Test("Notes compile into the shared workflow schema without an LLM step")
    func noteRecipeHasNoLLM() {
        let recipe = NotePipeline.workflowRecipe()
        #expect(NotePipeline.workflowID == "note")
        #expect(recipe.definition.id == NotePipeline.workflowID)
        #expect(recipe.catalog.widget(id: recipe.definition.source)?.typeTag == "microphone")
        #expect(recipe.definition.processors.count == 1)
        let stt = recipe.catalog.widget(id: recipe.definition.processors[0])
        #expect(stt?.typeTag == "stt")
        #expect(stt?.props["model_profile"]?.stringValue == "")
        #expect(stt?.props["language"]?.stringValue == "auto")
        #expect(recipe.definition.outputs.count == 1)
        let output = recipe.catalog.widget(id: recipe.definition.outputs[0])
        #expect(output?.typeTag == "return_to_caller")
    }
}
