// A record link that arrives while the record sheet is still showing how the
// last recording ended must start its own recording, not be dropped.
//
// Run: xcodebuild test -scheme FonosApp -only-testing:FonosAppTests/NotesViewRoutingTests

import Testing
import SwiftData
import SwiftUI
import AVFoundation
@testable import FonosApp

/// Refuses the mic, so each recording ends on the sheet's error state, and
/// counts how many recordings were asked for.
private final class CountingDeniedCapture: AudioCapturing, @unchecked Sendable {
    var currentAudioLevel: Float = 0
    var isRecording = false
    var isStarting = false
    private(set) var attempts = 0
    func micPermissionStatus() -> AVAudioSession.RecordPermission {
        attempts += 1
        return AVAudioSession.RecordPermission(rawValue: UInt(AVAudioApplication.recordPermission.denied.rawValue))!
    }
    func requestMicPermission() async -> Bool { false }
    func startCapture(
        onInterruption: @escaping @Sendable () -> Void,
        onMaximumDurationReached: @escaping @Sendable (Data?) -> Void,
        completion: @escaping @Sendable (Error?) -> Void
    ) -> AudioCaptureStartToken { AudioCaptureStartToken() }
    @MainActor func stopCapture() -> Data? { nil }
}

@MainActor
private func wait(until condition: () -> Bool) async throws {
    for _ in 0..<100 where !condition() {
        try await Task.sleep(for: .milliseconds(50))
    }
}

@Suite("Notes record links")
@MainActor
struct NotesViewRoutingTests {
    @Test("a link over a finished record sheet records into its own note")
    func linkOverFinishedSheetIsReplayed() async throws {
        let container = try ModelContainer(
            for: Schema([NoteEntry.self]),
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        let service = NoteService(modelContainer: container)
        let capture = CountingDeniedCapture()
        let viewModel = NoteViewModel(noteService: service, audioCapture: capture)
        func view(_ url: String) -> NotesView {
            NotesView(
                noteService: service,
                noteViewModel: viewModel,
                recordingRequest: NoteRecordingDeepLinkRequest(url: url, title: nil)
            )
        }

        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        )
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: view("https://example.com/first"))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            host.dismiss(animated: false)
            window.isHidden = true
        }

        try await wait { capture.attempts == 1 && host.presentedViewController != nil }
        try #require(capture.attempts == 1)
        // Let the sheet finish presenting.
        try await Task.sleep(for: .seconds(1))

        host.rootView = view("https://example.com/second")
        try await wait { capture.attempts == 2 }

        #expect(capture.attempts == 2)
        #expect(service.allEntries().count == 2)
    }
}
