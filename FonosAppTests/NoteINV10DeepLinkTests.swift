// NoteINV10: Deep link fonos://note is handled by FonosApp, posting the correct
// notification so the Notes tab opens and starts recording a new note. A
// `notebook` query item from earlier builds is ignored.
//
// Verifier: auto
// Level: unit (notification, buffering, and destination contracts)
// Run: xcodebuild test -scheme FonosApp -only-testing:FonosAppTests/NoteINV10DeepLinkTests

import Testing
import Foundation
import AVFoundation
import os
@testable import FonosApp

// MARK: - Tests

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

private final class DeepLinkAudioCapture: AudioCapturing, @unchecked Sendable {
    var currentAudioLevel: Float { 0 }
    var isRecording: Bool { false }
    var isStarting: Bool { false }

    func micPermissionStatus() -> AVAudioSession.RecordPermission {
        legacyRecordPermission(.granted)
    }

    func requestMicPermission() async -> Bool { true }

    func startCapture(
        onInterruption: @escaping @Sendable () -> Void,
        onMaximumDurationReached: @escaping @Sendable (Data?) -> Void,
        completion: @escaping @Sendable (Error?) -> Void
    ) -> AudioCaptureStartToken {
        AudioCaptureStartToken()
    }

    @MainActor
    func stopCapture() -> Data? { nil }
}

private final class PermissionPendingAudioCapture: AudioCapturing, @unchecked Sendable {
    var currentAudioLevel: Float { 0 }
    var isRecording: Bool { false }
    var isStarting: Bool { false }

    func micPermissionStatus() -> AVAudioSession.RecordPermission {
        legacyRecordPermission(.undetermined)
    }

    func requestMicPermission() async -> Bool {
        await Task.yield()
        return false
    }

    func startCapture(
        onInterruption: @escaping @Sendable () -> Void,
        onMaximumDurationReached: @escaping @Sendable (Data?) -> Void,
        completion: @escaping @Sendable (Error?) -> Void
    ) -> AudioCaptureStartToken {
        Issue.record("Capture must not start after permission was denied")
        return AudioCaptureStartToken()
    }

    @MainActor
    func stopCapture() -> Data? { nil }
}

@Suite(.serialized)
@MainActor
struct NoteINV10DeepLinkTests {

    // MARK: - fonos://note base URL

    @Test("handleDeepLink with fonos://note posts a notification")
    func deepLinkNotePostsNotification() async throws {
        await confirmation("Expected .fonosOpenNotes notification to be posted") { confirm in
            let token = NotificationCenter.default.addObserver(
                forName: .fonosOpenNotes,
                object: nil,
                queue: .main
            ) { _ in
                confirm()
            }
            defer { NotificationCenter.default.removeObserver(token) }

            let url = URL(string: "fonos://note")!
            DeepLinkRouter.handle(url)
        }
    }

    @Test("handleDeepLink with fonos://note posts only the routed request in userInfo")
    func deepLinkNoteUserInfoCarriesRequest() async throws {
        let received = OSAllocatedUnfairLock<(keys: Set<String>, requestID: UUID?)>(
            initialState: ([], nil)
        )
        let routed = await confirmation("Expected .fonosOpenNotes notification to be posted") { confirm in
            let token = NotificationCenter.default.addObserver(
                forName: .fonosOpenNotes,
                object: nil,
                queue: .main
            ) { notification in
                let keys = Set((notification.userInfo ?? [:]).keys.compactMap { $0 as? String })
                let requestID = (notification.userInfo?["request"] as? NoteRecordingDeepLinkRequest)?.id
                received.withLock { $0 = (keys, requestID) }
                confirm()
            }
            defer { NotificationCenter.default.removeObserver(token) }

            let url = URL(string: "fonos://note")!
            return DeepLinkRouter.handle(url)
        }

        #expect(received.withLock { $0.keys } == ["request"])
        #expect(received.withLock { $0.requestID } == routed?.id)
    }

    // MARK: - fonos://note?notebook=<id> from earlier builds

    @Test("handleDeepLink ignores a notebook query item and still routes a note recording")
    func deepLinkNoteIgnoresNotebookQueryItem() async throws {
        let receivedKeys = OSAllocatedUnfairLock<Set<String>>(initialState: [])
        let routed = await confirmation("Expected .fonosOpenNotes notification to be posted") { confirm in
            let token = NotificationCenter.default.addObserver(
                forName: .fonosOpenNotes,
                object: nil,
                queue: .main
            ) { notification in
                let keys = Set((notification.userInfo ?? [:]).keys.compactMap { $0 as? String })
                receivedKeys.withLock { $0 = keys }
                confirm()
            }
            defer { NotificationCenter.default.removeObserver(token) }

            let url = URL(string: "fonos://note?notebook=\(UUID().uuidString)")!
            return DeepLinkRouter.handle(url)
        }

        guard case .noteRecording = routed else {
            Issue.record("Expected note-recording route")
            return
        }
        #expect(receivedKeys.withLock { $0 } == ["request"])
    }

    // MARK: - fonos://note?url=…&title=… (article notes)

    @Test("fonos://note carries a percent-encoded article URL and title")
    func deepLinkNoteCarriesArticle() throws {
        var components = try #require(URLComponents(string: "fonos://note"))
        components.queryItems = [
            URLQueryItem(name: "url", value: "https://example.com/a?x=1&y=2+3#frag"),
            URLQueryItem(name: "title", value: "Café & Crème = 100%"),
        ]
        let link = try #require(components.url)
        let routed = try #require(DeepLinkRouter.handle(link))
        guard case .noteRecording(let request) = routed else {
            Issue.record("Expected note-recording route")
            return
        }
        #expect(request.url == "https://example.com/a?x=1&y=2+3#frag")
        #expect(request.title == "Café & Crème = 100%")
    }

    @Test("fonos://note with a URL and no title carries the URL only")
    func deepLinkNoteURLOnly() throws {
        let link = try #require(URL(string: "fonos://note?url=https%3A%2F%2Fexample.com%2Fa"))
        guard case .noteRecording(let request) = try #require(DeepLinkRouter.handle(link)) else {
            Issue.record("Expected note-recording route")
            return
        }
        #expect(request.url == "https://example.com/a")
        #expect(request.title == nil)
    }

    @Test("empty url and title values are treated as absent")
    func deepLinkNoteEmptyValues() throws {
        let link = try #require(URL(string: "fonos://note?url=%20&title="))
        guard case .noteRecording(let request) = try #require(DeepLinkRouter.handle(link)) else {
            Issue.record("Expected note-recording route")
            return
        }
        #expect(request.url == nil)
        #expect(request.title == nil)
    }

    @Test("plain fonos://note still routes a request with no article")
    func deepLinkPlainNoteHasNoArticle() throws {
        let link = try #require(URL(string: "fonos://note"))
        guard case .noteRecording(let request) = try #require(DeepLinkRouter.handle(link)) else {
            Issue.record("Expected note-recording route")
            return
        }
        #expect(request.url == nil)
        #expect(request.title == nil)
    }

    @Test("cold-start note request remains pending until the root view drains it")
    func coldStartNoteRequestIsBuffered() throws {
        _ = DeepLinkRouter.takePendingRequests()
        let routed = DeepLinkRouter.Request.noteRecording(NoteRecordingDeepLinkRequest())
        DeepLinkRouter.buffer(routed)

        let pending = DeepLinkRouter.takePendingRequests()
        #expect(pending == [routed])
    }

    @Test("acknowledging a live request prevents cold-start replay")
    func acknowledgedRequestIsNotReplayed() throws {
        _ = DeepLinkRouter.takePendingRequests()
        let routed = try #require(DeepLinkRouter.handle(
            URL(string: "fonos://record?destination=messages")!
        ))
        DeepLinkRouter.acknowledge(routed.id)
        #expect(DeepLinkRouter.takePendingRequests().isEmpty)
    }

    @Test("dictation destination aliases are explicit and unsupported values throw")
    func oneShotDestinationValidation() throws {
        #expect(try DictationOneShotDestination.resolve("copy") == .clipboard)
        #expect(try DictationOneShotDestination.resolve("sms") == .messages)
        #expect(try DictationOneShotDestination.resolve("mail") == .email)
        #expect(try DictationOneShotDestination.resolve("share_sheet") == .share)
        #expect(throws: DictationOneShotDestinationError.unsupported("printer")) {
            try DictationOneShotDestination.resolve("printer")
        }
    }

    @Test("one-shot route replaces run outputs without changing persisted destination config")
    func oneShotDestinationIsEphemeral() {
        let viewModel = DictationViewModel(
            sttProvider: nil,
            audioCapture: DeepLinkAudioCapture()
        )
        viewModel.config.autoSendDestination = "messages"
        viewModel.config.destinations.append(
            AnyTextDestination(MessagesDestination())
        )
        let persistedConfig = viewModel.config

        let started = viewModel.startRecording(from: DictationDeepLinkRequest(
            modeID: nil,
            destinationID: "clipboard"
        ))

        #expect(started)
        #expect(viewModel.pendingOneShotDestinationID == nil)
        #expect(viewModel.config == persistedConfig)
        let outputNodes = viewModel.workflowPresentation.nodes.filter { $0.role == .output }
        #expect(outputNodes.count == 1)
        #expect(outputNodes.first?.name == "Clipboard")
        #expect(outputNodes.first?.typeTag == "ios_destination")
    }

    @Test("invalid one-shot destination reports an error and does not start capture")
    func invalidOneShotDestinationIsVisible() {
        let viewModel = DictationViewModel(
            sttProvider: nil,
            audioCapture: DeepLinkAudioCapture()
        )

        #expect(!viewModel.startRecording(from: DictationDeepLinkRequest(
            modeID: nil,
            destinationID: "printer"
        )))
        guard case .error(let message) = viewModel.recordingState else {
            Issue.record("Expected a visible destination error")
            return
        }
        #expect(message.contains("Unsupported dictation destination"))
        #expect(viewModel.pendingOneShotDestinationID == nil)
    }

    @Test("dictation rejects a deep link while the previous audio is processing")
    func processingRunCannotBeSilentlyReplaced() {
        let viewModel = DictationViewModel(
            sttProvider: nil,
            audioCapture: DeepLinkAudioCapture()
        )
        viewModel.recordingState = .processing

        #expect(!viewModel.startRecording(from: DictationDeepLinkRequest(
            modeID: "raw",
            destinationID: "clipboard"
        )))
        #expect(viewModel.recordingState == .processing)
        #expect(viewModel.pendingOneShotDestinationID == nil)
    }

    @Test("permission wait freezes the first deep-link destination")
    func permissionWaitRejectsDuplicateDeepLink() async {
        let viewModel = DictationViewModel(
            sttProvider: nil,
            audioCapture: PermissionPendingAudioCapture()
        )

        #expect(viewModel.startRecording(from: DictationDeepLinkRequest(
            modeID: nil,
            destinationID: "clipboard"
        )))
        #expect(!viewModel.startRecording(from: DictationDeepLinkRequest(
            modeID: nil,
            destinationID: "messages"
        )))
        #expect(viewModel.recordingState == .starting)
        #expect(viewModel.pendingOneShotDestinationID == "clipboard")

        for _ in 0..<10 {
            if case .error = viewModel.recordingState { break }
            await Task.yield()
        }
        guard case .error(let message) = viewModel.recordingState else {
            Issue.record("Expected permission denial to finish the pending request")
            return
        }
        #expect(message.contains("permission"))
        #expect(viewModel.pendingOneShotDestinationID == nil)
    }

    // MARK: - Unrelated URL is not handled as a note deep link

    @Test("handleDeepLink with fonos://record does not post .fonosOpenNotes notification")
    func deepLinkRecordDoesNotPostNotesNotification() async throws {
        await confirmation(
            "fonos://record must not trigger the Notes deep link handler",
            expectedCount: 0
        ) { confirm in
            let token = NotificationCenter.default.addObserver(
                forName: .fonosOpenNotes,
                object: nil,
                queue: .main
            ) { _ in
                confirm()
            }
            defer { NotificationCenter.default.removeObserver(token) }

            let url = URL(string: "fonos://record")!
            DeepLinkRouter.handle(url)
        }
    }

    @Test("fonos://keyboard-ready routes a buffered Keyboard Ready request")
    func deepLinkKeyboardReady() throws {
        _ = DeepLinkRouter.takePendingRequests()
        let url = try #require(URL(string: "fonos://keyboard-ready"))
        let routed = try #require(DeepLinkRouter.handle(url))
        guard case .keyboardReady = routed else {
            Issue.record("Expected keyboard-ready route")
            return
        }
        // The test host's ContentView may acknowledge the live notification,
        // so only assert the queue never holds anything else.
        let pending = DeepLinkRouter.takePendingRequests()
        #expect(pending.allSatisfy { $0 == routed })
    }

    @Test("handleDeepLink rejects an unrecognised scheme")
    func deepLinkUnrecognisedScheme() throws {
        let url = try #require(URL(string: "https://example.com/note"))
        #expect(DeepLinkRouter.handle(url) == nil)
    }
}
