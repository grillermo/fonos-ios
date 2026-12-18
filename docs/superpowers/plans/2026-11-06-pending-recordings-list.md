# Pending Recordings List Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use subagent-driven-development (recommended) or executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Failed audio is never lost, every pending recording is listed in a new Pending tab, and the app retries them by itself when the server returns.

**Architecture:** Typed failures (`STTError.http`, `EndpointFailoverError`) feed one classifier, `PendingRecordingFailure.classify`. The two view models record each attempt with that class. `PendingRecordingAutoRetrier` runs passes over `PendingRecordingStore` through an injected retry closure, so it is tested without view models. `ContentView` owns it and wires the triggers.

**Tech Stack:** Swift 6, SwiftUI, SwiftData, Network (`NWPathMonitor`), Swift Testing. No third-party dependencies.

**Spec:** `docs/superpowers/specs/2026-11-06-pending-recordings-list-design.md`

**Conventions:**
- Work on `main`, the release branch. `docs/` is gitignored, so never `git add` it.
- Every commit message ends with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.
- This Mac's simulator is `iPhone 16e`; `CLAUDE.md`'s `iPhone 16` is not installed. One test class runs with:
  `xcodebuild test -project FonosApp.xcodeproj -scheme FonosApp -destination 'platform=iOS Simulator,name=iPhone 16e' -only-testing:FonosAppTests/<Suite> 2>&1 | tail -20`
- `sd` is not installed on this Mac. Use the Edit tool.
- The Xcode project lists files by hand. New files go in with the helper from Task 1.

---

## Files

| File | Responsibility |
|---|---|
| Modify `FonosApp/Services/STTService.swift` | `STTError.http` case |
| Modify `FonosApp/Services/WhisperSTT.swift` | Throw `.http` from `validate` |
| Modify `FonosApp/Services/EndpointRouter.swift` | `EndpointFailoverError`, keep the primary error |
| Create `FonosApp/Services/PendingRecordingFailure.swift` | Failure classes |
| Modify `FonosApp/Models/PendingRecording.swift` | `autoRetryStoppedAt` |
| Modify `FonosApp/Services/PendingRecordingStore.swift` | Set and clear `autoRetryStoppedAt` |
| Modify `FonosApp/Services/DictationRecordingFlow.swift` | `copy:` argument, classified attempts, shared save flag |
| Modify `FonosApp/Services/NoteViewModel.swift` | `copy:` argument, classified attempts, `isRunBusy` |
| Modify `FonosApp/Services/BackgroundRecordingProcessing.swift` | Keep keyboard failures |
| Create `FonosApp/Services/PendingRecordingAutoRetrier.swift` | Passes, timer, network monitor |
| Create `FonosApp/Views/PendingRecordingsView.swift` | Pending tab list |
| Modify `FonosApp/Views/Components/PendingRecordingRow.swift` | "Won't retry automatically", Retry button, swipe to discard |
| Modify `FonosApp/Views/ContentView.swift` | Tab, badge, retrier wiring |

---

### Task 1: Typed HTTP status error and the project helper

**Files:**
- Modify: `FonosApp/Services/STTService.swift:302-335`
- Modify: `FonosApp/Services/WhisperSTT.swift:223-236`
- Test: `FonosAppTests/INV04WhisperSTTTests.swift:235`

- [ ] **Step 1: Save the pbxproj helper**

It clones a sibling file's four project entries under fresh IDs. It lives in `.git`, so it is shared and never committed.

```bash
cat > /Users/grillermo/c/third-parties/fonos-ios/.git/add_to_pbxproj.py <<'EOF'
import re, sys, uuid
new_name, sibling = sys.argv[1:3]
path = "FonosApp.xcodeproj/project.pbxproj"
lines = open(path).read().split("\n")
ids, out, added = {}, [], 0
for line in lines:
    out.append(line)
    if f"{sibling} " in line or f"/{sibling}" in line or f"path = {sibling};" in line:
        clone = line
        for old in re.findall(r"\b[0-9A-F]{24}\b", line):
            clone = clone.replace(old, ids.setdefault(old, uuid.uuid4().hex[:24].upper()))
        out.append(clone.replace(sibling, new_name))
        added += 1
assert added == 4, f"expected 4 entries for {sibling}, found {added}"
open(path, "w").write("\n".join(out))
print(f"added {new_name} beside {sibling}")
EOF
```

- [ ] **Step 2: Write the failing test**

In `FonosAppTests/INV04WhisperSTTTests.swift`, change line 235 to:

```swift
        await #expect(throws: STTError.http(status: 500, body: "")) {
```

After that test's closing brace, add:

```swift
    @Test("HTTP failures keep their status and their wording")
    func httpFailureIsTyped() {
        #expect(STTError.http(status: 415, body: "x").errorDescription
            == "Recognizer error: Server returned HTTP 415: x")
        #expect(STTError.http(status: 400, body: "x").errorDescription
            == "Recognizer error: Bad request: x")
    }
```

- [ ] **Step 3: Run it and confirm it fails**

Run the test command with `<Suite>` = `INV04WhisperSTTTests`.
Expected: build FAILS, `type 'STTError' has no member 'http'`.

- [ ] **Step 4: Add the case**

In `FonosApp/Services/STTService.swift`, after `case m4aUnsupported` add:

```swift
    case http(status: Int, body: String)
```

In `errorDescription`, after the `.m4aUnsupported` case add:

```swift
        case .http(let status, let body):
            status == 400
                ? "Recognizer error: Bad request: \(body)"
                : "Recognizer error: Server returned HTTP \(status): \(body)"
```

- [ ] **Step 5: Throw it from `validate`**

In `FonosApp/Services/WhisperSTT.swift`, replace the `case 400:` and `default:` branches of `validate` with:

```swift
        default:
            let body = String(data: data, encoding: .utf8) ?? ""
            sttLog.error("🌐 HTTP \(httpResponse.statusCode): \(body)")
            throw STTError.http(status: httpResponse.statusCode, body: String(body.prefix(200)))
```

- [ ] **Step 6: Run the tests**

Run `INV04WhisperSTTTests`. Expected: PASS. If a test expected the old `.recognizerError("Bad request…")`, change it to `.http(status: 400, body: …)`.

- [ ] **Step 7: Commit**

```bash
git add FonosApp/Services/STTService.swift FonosApp/Services/WhisperSTT.swift FonosAppTests/INV04WhisperSTTTests.swift
git commit -m "feat(stt): keep the HTTP status on transcription failures

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 2: Report both failures when both routes fail

**Files:**
- Modify: `FonosApp/Services/EndpointRouter.swift:262-281`
- Test: `FonosAppTests/STTServiceTests.swift` (after `failoverSTTUsesFallback`, line 302)

- [ ] **Step 1: Write the failing tests**

Add after `failoverSTTUsesFallback`:

```swift
    @Test("when both routes fail the error names both")
    func failoverReportsBothErrors() async throws {
        let router = makeRouter(interfaces: MutableBox([homeWiFi]), reachable: true, probes: ProbeCounter())
        let stt = FailoverSTT(
            primary: StubSTT(result: .failure(.timeout), calls: ProbeCounter()),
            fallback: StubSTT(result: .failure(.http(status: 415, body: "x")), calls: ProbeCounter()),
            primaryBaseURL: lan,
            router: router
        )
        do {
            _ = try await stt.transcribe(audioData: Data(), language: nil)
            Issue.record("expected a failure")
        } catch let error as EndpointFailoverError {
            #expect(error.primary as? STTError == .timeout)
            #expect(error.fallback as? STTError == .http(status: 415, body: "x"))
            #expect(error.localizedDescription.hasPrefix("LAN: "))
            #expect(error.localizedDescription.contains(" · Tunnel: "))
        }
    }

    @Test("a fallback that finds no speech stays a no-speech result")
    func failoverKeepsNoTranscript() async throws {
        let router = makeRouter(interfaces: MutableBox([homeWiFi]), reachable: true, probes: ProbeCounter())
        let stt = FailoverSTT(
            primary: StubSTT(result: .failure(.timeout), calls: ProbeCounter()),
            fallback: StubSTT(result: .failure(.noTranscript), calls: ProbeCounter()),
            primaryBaseURL: lan,
            router: router
        )
        await #expect(throws: STTError.noTranscript) {
            _ = try await stt.transcribe(audioData: Data(), language: nil)
        }
    }

    @Test("a run that only tried the fallback throws its error unchanged")
    func failoverFallbackOnlyError() async throws {
        let router = makeRouter(interfaces: MutableBox([cafeWiFi]), reachable: true, probes: ProbeCounter())
        let stt = FailoverSTT(
            primary: StubSTT(result: .success("unused"), calls: ProbeCounter()),
            fallback: StubSTT(result: .failure(.timeout), calls: ProbeCounter()),
            primaryBaseURL: lan,
            router: router
        )
        await #expect(throws: STTError.timeout) {
            _ = try await stt.transcribe(audioData: Data(), language: nil)
        }
    }
```

- [ ] **Step 2: Run them and confirm they fail**

Run with `<Suite>` = `EndpointRouterTests`. Expected: build FAILS, `cannot find 'EndpointFailoverError'`.

- [ ] **Step 3: Implement**

In `FonosApp/Services/EndpointRouter.swift`, above `struct EndpointFailover`, add:

```swift
/// Both routes of a profile failed. Keeps both errors: the fallback's alone
/// can hide the real cause.
struct EndpointFailoverError: LocalizedError {
    let primary: any Error
    let fallback: any Error

    var errorDescription: String? {
        "LAN: \(primary.localizedDescription) · Tunnel: \(fallback.localizedDescription)"
    }
}
```

Replace the body of `EndpointFailover.run` with:

```swift
        var primaryError: (any Error)?
        if await router.prefersPrimary(primaryBaseURL) {
            do {
                return try await operation(primary)
            } catch {
                if error is CancellationError || Task.isCancelled { throw error }
                routeLog.info("🧭 primary failed (\(error.localizedDescription, privacy: .public)); retrying via fallback")
                await router.reportFailure(primaryBaseURL)
                primaryError = error
            }
        }
        try Task.checkCancellation()
        do {
            return try await operation(fallback)
        } catch {
            // "No speech" came from a server that heard the audio: not a route failure.
            guard let primaryError,
                  !(error is CancellationError),
                  !Task.isCancelled,
                  error as? STTError != .noTranscript else { throw error }
            throw EndpointFailoverError(primary: primaryError, fallback: error)
        }
```

- [ ] **Step 4: Run the tests**

Run `EndpointRouterTests`. Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add FonosApp/Services/EndpointRouter.swift FonosAppTests/STTServiceTests.swift
git commit -m "feat(stt): report both errors when LAN and tunnel fail

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 3: Failure classes

**Files:**
- Create: `FonosApp/Services/PendingRecordingFailure.swift`
- Test: `FonosAppTests/PendingRecordingFailureTests.swift`

- [ ] **Step 1: Write the failing test**

Create `FonosAppTests/PendingRecordingFailureTests.swift`:

```swift
// Temporary failures wait for the next auto-retry; permanent ones stop it.
//
// Run: xcodebuild test -scheme FonosApp -only-testing:FonosAppTests/PendingRecordingFailureTests

import Testing
import Foundation
@testable import FonosApp

private struct UnknownError: Error {}

struct PendingRecordingFailureTests {

    @Test("connection problems, overload and unknown errors are temporary", arguments: [
        URLError(.notConnectedToInternet) as any Error,
        STTError.timeout,
        STTError.networkUnavailable,
        STTError.recognizerError("Request failed"),
        STTError.http(status: 408, body: ""),
        STTError.http(status: 429, body: ""),
        STTError.http(status: 502, body: ""),
        STTError.http(status: 503, body: ""),
        UnknownError(),
    ])
    func temporary(_ error: any Error) {
        #expect(PendingRecordingFailure.classify(error) == .temporary)
    }

    @Test("failures a retry cannot fix are permanent", arguments: [
        STTError.http(status: 400, body: "") as any Error,
        STTError.http(status: 415, body: ""),
        STTError.badRequest,
        STTError.authenticationFailed,
        STTError.consentRequired("x"),
        STTError.insecureEndpoint,
        STTError.m4aUnsupported,
        STTError.profileUnavailable("x"),
        PendingRecordingError.recipeUnavailable,
        PendingRecordingError.notebookUnavailable,
    ])
    func permanent(_ error: any Error) {
        #expect(PendingRecordingFailure.classify(error) == .permanent)
    }

    @Test("a busy app or a cancelled run is not a failure", arguments: [
        PendingRecordingError.dictationBusy as any Error,
        PendingRecordingError.alreadyRetrying,
        CancellationError(),
    ])
    func busy(_ error: any Error) {
        #expect(PendingRecordingFailure.classify(error) == .busy)
    }

    @Test("a recording that no longer exists is gone")
    func gone() {
        #expect(PendingRecordingFailure.classify(PendingRecordingError.notFound) == .gone)
    }

    @Test("both routes failing is temporary if either side is")
    func failover() {
        let temporary = STTError.timeout
        let permanent = STTError.http(status: 415, body: "")
        #expect(PendingRecordingFailure.classify(
            EndpointFailoverError(primary: temporary, fallback: permanent)
        ) == .temporary)
        #expect(PendingRecordingFailure.classify(
            EndpointFailoverError(primary: permanent, fallback: temporary)
        ) == .temporary)
        #expect(PendingRecordingFailure.classify(
            EndpointFailoverError(primary: permanent, fallback: permanent)
        ) == .permanent)
    }
}
```

Register it:

```bash
python3 /Users/grillermo/c/third-parties/fonos-ios/.git/add_to_pbxproj.py PendingRecordingFailureTests.swift PendingRecordingStoreTests.swift
python3 /Users/grillermo/c/third-parties/fonos-ios/.git/add_to_pbxproj.py PendingRecordingFailure.swift PendingRecordingStore.swift
```

- [ ] **Step 2: Create an empty source file and confirm the test fails**

```bash
touch FonosApp/Services/PendingRecordingFailure.swift
```

Run with `<Suite>` = `PendingRecordingFailureTests`.
Expected: build FAILS, `cannot find 'PendingRecordingFailure'`.

- [ ] **Step 3: Implement**

Write `FonosApp/Services/PendingRecordingFailure.swift`:

```swift
import Foundation

/// What a failed retry means for auto-retry.
enum PendingRecordingFailure: Equatable, Sendable {
    /// The server may come back: end the pass and wait for the timer.
    case temporary
    /// Retrying the same way won't help: leave the item for a manual Retry.
    case permanent
    /// Nothing was attempted: end the pass without recording anything.
    case busy
    /// The recording no longer exists: move on.
    case gone

    /// Unknown errors are temporary, so a recording never silently leaves
    /// auto-retry.
    static func classify(_ error: any Error) -> PendingRecordingFailure {
        if error is CancellationError { return .busy }
        if let both = error as? EndpointFailoverError {
            return classify(both.primary) == .permanent && classify(both.fallback) == .permanent
                ? .permanent
                : .temporary
        }
        if let pending = error as? PendingRecordingError {
            switch pending {
            case .notFound: return .gone
            case .alreadyRetrying, .dictationBusy: return .busy
            case .recipeUnavailable, .notebookUnavailable: return .permanent
            }
        }
        if let stt = error as? STTError {
            switch stt {
            case .http(let status, _):
                return status == 408 || status == 429 || status >= 500 ? .temporary : .permanent
            case .badRequest, .authenticationFailed, .consentRequired, .insecureEndpoint,
                 .m4aUnsupported, .profileUnavailable:
                return .permanent
            default:
                return .temporary
            }
        }
        return .temporary
    }
}
```

- [ ] **Step 4: Run the tests**

Run `PendingRecordingFailureTests`. Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add FonosApp/Services/PendingRecordingFailure.swift FonosAppTests/PendingRecordingFailureTests.swift FonosApp.xcodeproj/project.pbxproj
git commit -m "feat(pending): classify retry failures as temporary or permanent

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 4: Remember when auto-retry stopped

**Files:**
- Modify: `FonosApp/Models/PendingRecording.swift:29`
- Modify: `FonosApp/Services/PendingRecordingStore.swift` (`save`, `recordAttempt`)
- Test: `FonosAppTests/PendingRecordingStoreTests.swift`

- [ ] **Step 1: Write the failing tests**

Add inside the `PendingRecordingStoreTests` suite:

```swift
    @Test("metadata from earlier builds decodes without autoRetryStoppedAt")
    func decodesOldMetadata() throws {
        let json = """
        {"id":"\(UUID().uuidString)","surface":"note","createdAt":0,
         "lastError":"e","attempts":1,"durationSeconds":2}
        """
        let recording = try JSONDecoder().decode(PendingRecording.self, from: Data(json.utf8))
        #expect(recording.autoRetryStoppedAt == nil)
    }

    @Test("a permanent failure stops auto-retry and a temporary one restores it")
    func attemptSetsAndClearsStop() throws {
        let store = makeTempStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let saved = try store.save(wav: oneSecondWAV(), surface: .dictate, error: "e")
        #expect(saved.autoRetryStoppedAt == nil)

        store.recordAttempt(id: saved.id, failure: STTError.http(status: 415, body: ""))
        #expect(store.recording(id: saved.id)?.autoRetryStoppedAt != nil)

        store.recordAttempt(id: saved.id, failure: STTError.timeout)
        #expect(store.recording(id: saved.id)?.autoRetryStoppedAt == nil)
        #expect(store.recording(id: saved.id)?.attempts == 2)
    }

    @Test("a recording first saved with a permanent failure starts stopped")
    func saveWithPermanentFailure() throws {
        let store = makeTempStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let saved = try store.save(
            wav: oneSecondWAV(), surface: .dictate, error: "e", autoRetryStopped: true
        )
        #expect(store.recording(id: saved.id)?.autoRetryStoppedAt != nil)
    }
```

- [ ] **Step 2: Run them and confirm they fail**

Run with `<Suite>` = `PendingRecordingStoreTests`. Expected: build FAILS, no member `autoRetryStoppedAt`.

- [ ] **Step 3: Implement the model field**

In `FonosApp/Models/PendingRecording.swift`, after `var noteEntryID: UUID? = nil` add:

```swift
    /// Set when a failure can't be fixed by trying again. Auto-retry skips the
    /// item; a manual Retry still runs it. Optional so metadata from earlier
    /// builds still decodes.
    var autoRetryStoppedAt: Date? = nil
```

- [ ] **Step 4: Implement the store changes**

In `PendingRecordingStore.save`, add a parameter between `error:` and `now:`:

```swift
        autoRetryStopped: Bool = false,
```

and pass this after `noteEntryID: noteEntryID` in the `PendingRecording(…)` initializer:

```swift
            noteEntryID: noteEntryID,
            autoRetryStoppedAt: autoRetryStopped ? now : nil
```

Replace `recordAttempt` with:

```swift
    func recordAttempt(id: UUID, error: String, permanent: Bool = false, now: Date = Date()) {
        let updated: Bool = lock.withLock {
            guard var recording = readMetadata(at: metadataURL(id)) else { return false }
            recording.attempts += 1
            recording.lastError = error
            recording.autoRetryStoppedAt = permanent ? now : nil
            do {
                try writeMetadata(recording)
                return true
            } catch {
                pendingLog.error("Could not record retry attempt: \(error.localizedDescription)")
                return false
            }
        }
        if updated { postChange() }
    }

    /// Records a failed retry, stopping auto-retry when the failure is permanent.
    func recordAttempt(id: UUID, failure: any Error) {
        recordAttempt(
            id: id,
            error: failure.localizedDescription,
            permanent: PendingRecordingFailure.classify(failure) == .permanent
        )
    }
```

- [ ] **Step 5: Run the tests**

Run `PendingRecordingStoreTests`. Expected: PASS.

- [ ] **Step 6: Commit**

```bash
git add FonosApp/Models/PendingRecording.swift FonosApp/Services/PendingRecordingStore.swift FonosAppTests/PendingRecordingStoreTests.swift
git commit -m "feat(pending): remember when auto-retry stopped for a recording

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 5: View models classify attempts and can retry without copying

**Files:**
- Modify: `FonosApp/Services/DictationRecordingFlow.swift:343,352,488,500,530,546`
- Modify: `FonosApp/Services/NoteViewModel.swift:245-255,273,292,297`
- Test: `FonosAppTests/PendingRecordingDictationTests.swift`, `FonosAppTests/PendingRecordingNoteTests.swift`

- [ ] **Step 1: Write the failing tests**

Add inside `PendingRecordingNoteTests`:

```swift
    @Test("a retry with copy off saves the text and leaves the clipboard alone")
    func retryWithoutCopy() async throws {
        let stt = SwitchableNoteSTT(error: nil)
        let (vm, service, notebook, store) = try makeNotes(stt)
        defer { try? FileManager.default.removeItem(at: store.directory) }
        var copied: [String] = []
        vm.copyText = { copied.append($0) }
        let saved = try store.save(
            wav: Data(count: 44), surface: .note, notebookID: notebook.id, error: "e"
        )

        try await vm.retryPendingRecording(saved.id, copy: false)

        #expect(copied.isEmpty)
        #expect(store.all().isEmpty)
        #expect(service.entriesForNotebook(notebook.id).count == 1)
    }

    @Test("a permanent failure saved from a note stops auto-retry")
    func permanentFailureStartsStopped() async throws {
        let stt = SwitchableNoteSTT(error: .http(status: 415, body: ""))
        let (vm, _, notebook, store) = try makeNotes(stt)
        defer { try? FileManager.default.removeItem(at: store.directory) }

        await vm.recordAndStore(to: notebook.id, audioData: Data(count: 44))

        #expect(try #require(store.all().first).autoRetryStoppedAt != nil)
    }
```

Add inside the dictation suite, using the `container` setup from the test at line 295 of that file:

```swift
    @Test("a quiet retry with copy off leaves the clipboard alone")
    func quietRetryWithoutCopy() async throws {
        let (vm, store) = makeViewModel(SwitchableSTT(error: nil))
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let container = try makeContainer()
        vm.modelContext = container.mainContext
        var copied: [String] = []
        vm.copyText = { copied.append($0) }
        let saved = try store.save(wav: dummyWAV(), surface: .dictate, workflowID: "wf.dictation", error: "e")

        _ = try await vm.retryPendingRecordingQuietly(saved.id, copy: false)

        #expect(copied.isEmpty)
        #expect(store.all().isEmpty)
    }

    @Test("a quiet retry that hits a permanent failure stops auto-retry")
    func quietRetryPermanentFailure() async throws {
        let (vm, store) = makeViewModel(SwitchableSTT(error: .http(status: 415, body: "")))
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let saved = try store.save(wav: dummyWAV(), surface: .dictate, workflowID: "wf.dictation", error: "e")

        await #expect(throws: STTError.http(status: 415, body: "")) {
            try await vm.retryPendingRecordingQuietly(saved.id)
        }

        #expect(store.recording(id: saved.id)?.autoRetryStoppedAt != nil)
    }
```

- [ ] **Step 2: Run them and confirm they fail**

Run with `<Suite>` = `PendingRecordingNoteTests`. Expected: build FAILS, `extra argument 'copy'`.

- [ ] **Step 3: Update the dictation flow**

In `FonosApp/Services/DictationRecordingFlow.swift`:

Change the signature at line 500:

```swift
    func retryPendingRecordingQuietly(_ id: UUID, copy: Bool = true) async throws -> String {
```

Change line 530:

```swift
            if copy { copyText(result.finalText) }
```

Change lines 343, 488 and 546 to the same form, keeping each site's own `id` variable (`retryingPendingID` at 343, `id` at 488 and 546):

```swift
                pendingStore.recordAttempt(id: retryingPendingID, failure: error)
```

In `handleMainRunFailure`, add to the `pendingStore.save(…)` call after `error: error.localizedDescription`:

```swift
                error: error.localizedDescription,
                autoRetryStopped: PendingRecordingFailure.classify(error) == .permanent
```

Rename the flag so Task 6 can share it. At line 506 use `RunSaveFlag()`, and replace the class at line 624-625 with:

```swift
/// Carries "the text reached History" out of the engine's `@Sendable` recorder.
final class RunSaveFlag: @unchecked Sendable {
```

- [ ] **Step 4: Update the notes flow**

In `FonosApp/Services/NoteViewModel.swift`:

Change the signature at line 273:

```swift
    func retryPendingRecording(_ id: UUID, copy: Bool = true) async throws -> String {
```

Change line 292:

```swift
            if copy { copyText(text) }
```

Change line 297:

```swift
                pendingStore.recordAttempt(id: id, failure: error)
```

In `recordAndStore`'s catch, after `let message = error.localizedDescription` add:

```swift
                let permanent = PendingRecordingFailure.classify(error) == .permanent
```

and pass it to `store.save`, after `error: message`:

```swift
                            error: message,
                            autoRetryStopped: permanent
```

Add above `retryPendingRecording`:

```swift
    /// True while a recording or its transcription is in progress.
    var isRunBusy: Bool {
        recordingState == .recording || recordingState == .processing
    }

```

- [ ] **Step 5: Run the tests**

Run `PendingRecordingNoteTests`, then `PendingRecordingDictationTests`. Expected: PASS.

- [ ] **Step 6: Commit**

```bash
git add FonosApp/Services/DictationRecordingFlow.swift FonosApp/Services/NoteViewModel.swift FonosAppTests/PendingRecordingDictationTests.swift FonosAppTests/PendingRecordingNoteTests.swift
git commit -m "feat(pending): classify retry attempts and allow retries without copying

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 6: Keep the audio of failed keyboard recordings

**Files:**
- Modify: `FonosApp/Services/BackgroundRecordingProcessing.swift:23-41,67-79`
- Test: `FonosAppTests/PendingRecordingStoreTests.swift`

The audio is skipped when the text already reached History, matching decision 9 of the 2026-10-29 spec.

- [ ] **Step 1: Write the failing tests**

Add inside `PendingRecordingStoreTests`:

```swift
    @Test("a failed keyboard run keeps its audio as a dictation")
    func keyboardFailureKeepsAudio() throws {
        let store = makeTempStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }

        BackgroundRecordingService.keepFailedRecording(
            STTError.networkUnavailable,
            wavData: oneSecondWAV(),
            workflowID: "wf.keyboard",
            textSaved: false,
            store: store
        )

        let pending = try #require(store.all().first)
        #expect(pending.surface == .dictate)
        #expect(pending.workflowID == "wf.keyboard")
    }

    @Test("a keyboard run keeps nothing when cancelled or already in History")
    func keyboardFailureKeepsNothing() {
        let store = makeTempStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }

        BackgroundRecordingService.keepFailedRecording(
            CancellationError(), wavData: oneSecondWAV(), workflowID: "w",
            textSaved: false, store: store
        )
        BackgroundRecordingService.keepFailedRecording(
            STTError.timeout, wavData: oneSecondWAV(), workflowID: "w",
            textSaved: true, store: store
        )

        #expect(store.all().isEmpty)
    }
```

- [ ] **Step 2: Run them and confirm they fail**

Run `PendingRecordingStoreTests`. Expected: build FAILS, no member `keepFailedRecording`.

- [ ] **Step 3: Implement**

In `FonosApp/Services/BackgroundRecordingProcessing.swift`, add inside the extension, above `transcribeAndProcess`:

```swift
    /// A failed keyboard run keeps its audio like the Dictate tab, unless its
    /// text already reached History.
    nonisolated static func keepFailedRecording(
        _ error: any Error,
        wavData: Data,
        workflowID: String,
        textSaved: Bool,
        store: PendingRecordingStore = .shared
    ) {
        guard !textSaved, PendingRecordingStore.shouldKeep(error: error, audio: wavData) else { return }
        do {
            try store.save(
                wav: wavData,
                surface: .dictate,
                workflowID: workflowID,
                error: error.localizedDescription,
                autoRetryStopped: PendingRecordingFailure.classify(error) == .permanent
            )
        } catch let saveError {
            backgroundRecordingLog.error("🎙 BG: could not keep the recording: \(saveError.localizedDescription)")
        }
    }

```

Before `processingTask = Task { [weak self] in` add:

```swift
        let textSaved = RunSaveFlag()
```

Replace the `recorder:` closure with:

```swift
                    recorder: { [weak self] processed in
                        await self?.persistKeyboardSession(
                            processed: processed,
                            definition: prepared.definition,
                            destinationSummary: prepared.destinationSummary
                        )
                        textSaved.set(true)
                    }
```

In the final `catch`, directly after the `backgroundRecordingLog.error(…recipe failed…)` line, add:

```swift
                Self.keepFailedRecording(
                    error,
                    wavData: wavData,
                    workflowID: prepared.definition.id,
                    textSaved: textSaved.value
                )
```

- [ ] **Step 4: Run the tests**

Run `PendingRecordingStoreTests`. Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add FonosApp/Services/BackgroundRecordingProcessing.swift FonosAppTests/PendingRecordingStoreTests.swift
git commit -m "fix(keyboard): keep the audio when a keyboard recording fails

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 7: Auto-retrier

**Files:**
- Create: `FonosApp/Services/PendingRecordingAutoRetrier.swift`
- Test: `FonosAppTests/PendingRecordingAutoRetrierTests.swift`

- [ ] **Step 1: Write the failing tests**

Create `FonosAppTests/PendingRecordingAutoRetrierTests.swift`:

```swift
// Pending recordings retry by themselves, oldest first, while the app is open.
//
// Run: xcodebuild test -scheme FonosApp -only-testing:FonosAppTests/PendingRecordingAutoRetrierTests

import Testing
import Foundation
@testable import FonosApp

/// Records each wait and holds it until the test calls `fire()`.
private final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [TimeInterval] = []
    private var fires = 0

    var delays: [TimeInterval] { lock.withLock { recorded } }
    func fire() { lock.withLock { fires += 1 } }

    func sleep(_ delay: TimeInterval) async throws {
        lock.withLock { recorded.append(delay) }
        while true {
            try Task.checkCancellation()
            let fired: Bool = lock.withLock {
                guard fires > 0 else { return false }
                fires -= 1
                return true
            }
            if fired { return }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
    }
}

@MainActor
private func waitFor(_ condition: () -> Bool) async throws {
    let start = Date()
    while !condition() {
        guard Date().timeIntervalSince(start) < 5 else {
            Issue.record("Timed out waiting")
            return
        }
        try await Task.sleep(nanoseconds: 2_000_000)
    }
}

@MainActor
private final class Harness {
    let store = PendingRecordingStore(
        directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("auto-\(UUID().uuidString)", isDirectory: true)
    )
    let clock = FakeClock()
    let retrier: PendingRecordingAutoRetrier
    var retried: [UUID] = []
    /// Errors thrown per recording. Anything not listed succeeds.
    var failures: [UUID: any Error] = [:]

    init() {
        let clock = clock
        retrier = PendingRecordingAutoRetrier(store: store, sleep: { try await clock.sleep($0) })
        retrier.retry = { [unowned self] recording in
            self.retried.append(recording.id)
            if let error = self.failures[recording.id] {
                self.store.recordAttempt(id: recording.id, failure: error)
                throw error
            }
            self.store.discard(id: recording.id)
        }
    }

    @discardableResult
    func add(age: TimeInterval) throws -> PendingRecording {
        try store.save(
            wav: Data(count: 44), surface: .dictate, workflowID: "w", error: "e",
            now: Date(timeIntervalSinceNow: -age)
        )
    }

    deinit { try? FileManager.default.removeItem(at: store.directory) }
}

@MainActor
struct PendingRecordingAutoRetrierTests {

    @Test("becoming active retries everything, oldest first")
    func oldestFirst() async throws {
        let h = Harness()
        let newer = try h.add(age: 10)
        let older = try h.add(age: 100)

        h.retrier.setActive(true)

        try await waitFor { h.store.all().isEmpty }
        #expect(h.retried == [older.id, newer.id])
        #expect(h.clock.delays.isEmpty)
    }

    @Test("a temporary failure ends the pass and waits 1, 2, 5, then 15 minutes")
    func temporaryBacksOff() async throws {
        let h = Harness()
        let first = try h.add(age: 100)
        let second = try h.add(age: 10)
        h.failures[first.id] = STTError.networkUnavailable

        h.retrier.setActive(true)

        for (index, expected) in [60.0, 120, 300, 900, 900].enumerated() {
            try await waitFor { h.clock.delays.count == index + 1 }
            #expect(h.clock.delays[index] == expected)
            #expect(!h.retried.contains(second.id))
            h.clock.fire()
        }
    }

    @Test("a success after failures resets the wait")
    func successResetsWait() async throws {
        let h = Harness()
        let first = try h.add(age: 100)
        h.failures[first.id] = STTError.networkUnavailable
        h.retrier.setActive(true)
        try await waitFor { h.clock.delays.count == 1 }
        h.clock.fire()
        try await waitFor { h.clock.delays.count == 2 }
        h.failures[first.id] = nil
        h.clock.fire()
        try await waitFor { h.store.all().isEmpty }

        let next = try h.add(age: 1)
        h.failures[next.id] = STTError.networkUnavailable
        h.retrier.networkBecameAvailable()

        try await waitFor { h.clock.delays.count == 3 }
        #expect(h.clock.delays[2] == 60)
    }

    @Test("a permanent failure is skipped and never auto-retried again")
    func permanentContinues() async throws {
        let h = Harness()
        let bad = try h.add(age: 100)
        let good = try h.add(age: 10)
        h.failures[bad.id] = STTError.http(status: 415, body: "")

        h.retrier.setActive(true)

        try await waitFor { h.retried == [bad.id, good.id] }
        try await waitFor { h.store.all().count == 1 }

        h.retrier.networkBecameAvailable()
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(h.retried == [bad.id, good.id])
        #expect(h.clock.delays.isEmpty)
    }

    @Test("nothing runs while the app is busy; the timer tries again")
    func busyWaits() async throws {
        let h = Harness()
        try h.add(age: 10)
        var busy = true
        h.retrier.isBusy = { busy }

        h.retrier.setActive(true)
        try await waitFor { h.clock.delays.count == 1 }
        #expect(h.retried.isEmpty)

        busy = false
        h.clock.fire()
        try await waitFor { h.store.all().isEmpty }
    }

    @Test("an inactive app does not retry")
    func inactiveDoesNothing() async throws {
        let h = Harness()
        try h.add(age: 10)

        h.retrier.networkBecameAvailable()
        h.retrier.recordingsChanged()
        try await Task.sleep(nanoseconds: 50_000_000)

        #expect(h.retried.isEmpty)
        #expect(h.clock.delays.isEmpty)
    }

    @Test("a newly kept recording arms the timer instead of retrying at once")
    func newRecordingArmsTimer() async throws {
        let h = Harness()
        h.retrier.setActive(true)
        let recording = try h.add(age: 1)

        h.retrier.recordingsChanged()

        try await waitFor { h.clock.delays == [60] }
        #expect(h.retried.isEmpty)
        h.clock.fire()
        try await waitFor { h.retried == [recording.id] }
    }

    @Test("Retry All includes stopped items and stops at a temporary failure")
    func retryAll() async throws {
        let h = Harness()
        let stopped = try h.add(age: 100)
        h.store.recordAttempt(id: stopped.id, error: "e", permanent: true)
        let down = try h.add(age: 50)
        let last = try h.add(age: 10)
        h.failures[down.id] = STTError.networkUnavailable

        await h.retrier.retryAll()

        #expect(h.retried == [stopped.id, down.id])
        #expect(h.store.recording(id: last.id) != nil)
        #expect(h.retrier.isRetryingAll == false)
    }
}
```

Register both files:

```bash
python3 /Users/grillermo/c/third-parties/fonos-ios/.git/add_to_pbxproj.py PendingRecordingAutoRetrierTests.swift PendingRecordingStoreTests.swift
python3 /Users/grillermo/c/third-parties/fonos-ios/.git/add_to_pbxproj.py PendingRecordingAutoRetrier.swift PendingRecordingStore.swift
touch FonosApp/Services/PendingRecordingAutoRetrier.swift
```

- [ ] **Step 2: Run them and confirm they fail**

Run with `<Suite>` = `PendingRecordingAutoRetrierTests`.
Expected: build FAILS, `cannot find 'PendingRecordingAutoRetrier'`.

- [ ] **Step 3: Implement**

Write `FonosApp/Services/PendingRecordingAutoRetrier.swift`:

```swift
import Foundation
import Network
import os.log

private let autoRetryLog = Logger(subsystem: "com.fonos.ios", category: "PendingRecordingAutoRetrier")

/// Retries pending recordings one at a time, oldest first, while the app is
/// open. There is no server probe: the oldest item's own retry is the test.
/// Text is saved and never copied, and recipe outputs don't fire.
@MainActor
final class PendingRecordingAutoRetrier: ObservableObject {
    static let waits: [TimeInterval] = [60, 120, 300, 900]

    @Published private(set) var isRetryingAll = false

    /// True while a recording or transcription runs. Set by `ContentView`.
    var isBusy: @MainActor () -> Bool = { false }
    /// Retries one recording without copying. Set by `ContentView`.
    var retry: @MainActor (PendingRecording) async throws -> Void = { _ in }

    private let store: PendingRecordingStore
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private var isActive = false
    private var passTask: Task<Void, Never>?
    private var timerTask: Task<Void, Never>?
    private var waitIndex = 0

    init(
        store: PendingRecordingStore = .shared,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = {
            try await Task.sleep(for: .seconds($0))
        }
    ) {
        self.store = store
        self.sleep = sleep
    }

    func setActive(_ active: Bool) {
        isActive = active
        if active { wakeUp() } else { cancelTimer() }
    }

    func networkBecameAvailable() {
        guard isActive else { return }
        wakeUp()
    }

    /// A kept recording has only just failed, so it arms the timer rather than
    /// retrying straight away.
    func recordingsChanged() {
        scheduleTimer()
    }

    /// Retries every item, including those auto-retry skips.
    func retryAll() async {
        guard !isRetryingAll else { return }
        isRetryingAll = true
        await passTask?.value
        cancelTimer()
        let task = Task { [weak self] in await self?.runPass(includeStopped: true) }
        passTask = task
        await task.value
        passTask = nil
        isRetryingAll = false
        scheduleTimer()
    }

    private var hasEligibleItem: Bool {
        store.all().contains { $0.autoRetryStoppedAt == nil }
    }

    private func wakeUp() {
        waitIndex = 0
        cancelTimer()
        startPass()
    }

    private func startPass() {
        guard isActive, passTask == nil, hasEligibleItem else { return }
        passTask = Task { [weak self] in
            await self?.runPass(includeStopped: false)
            self?.passTask = nil
            self?.scheduleTimer()
        }
    }

    private func runPass(includeStopped: Bool) async {
        var tried: Set<UUID> = []
        while includeStopped || isActive, !isBusy() {
            let oldestFirst = store.all().reversed()
            guard let next = oldestFirst.first(where: {
                !tried.contains($0.id) && (includeStopped || $0.autoRetryStoppedAt == nil)
            }) else { return }
            tried.insert(next.id)
            do {
                try await retry(next)
                waitIndex = 0
            } catch {
                autoRetryLog.info("Retry of \(next.id.uuidString.prefix(8), privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                switch PendingRecordingFailure.classify(error) {
                case .permanent, .gone: continue
                case .temporary, .busy: return
                }
            }
        }
    }

    private func scheduleTimer() {
        guard isActive, passTask == nil, timerTask == nil, hasEligibleItem else { return }
        let delay = Self.waits[min(waitIndex, Self.waits.count - 1)]
        waitIndex += 1
        timerTask = Task { [weak self, sleep] in
            do { try await sleep(delay) } catch { return }
            guard !Task.isCancelled else { return }
            self?.timerTask = nil
            self?.startPass()
        }
    }

    private func cancelTimer() {
        timerTask?.cancel()
        timerTask = nil
    }
}

/// Reports when the phone has a usable network, so a pass starts as soon as it
/// comes back.
final class PendingNetworkMonitor: @unchecked Sendable {
    private let monitor = NWPathMonitor()
    private var started = false

    @MainActor
    func start(onSatisfied: @escaping @MainActor () -> Void) {
        guard !started else { return }
        started = true
        monitor.pathUpdateHandler = { path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in onSatisfied() }
        }
        monitor.start(queue: DispatchQueue(label: "com.fonos.ios.pending-network"))
    }
}
```

- [ ] **Step 4: Run the tests**

Run `PendingRecordingAutoRetrierTests`. Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add FonosApp/Services/PendingRecordingAutoRetrier.swift FonosAppTests/PendingRecordingAutoRetrierTests.swift FonosApp.xcodeproj/project.pbxproj
git commit -m "feat(pending): retry pending recordings when the server returns

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 8: Pending tab

**Files:**
- Create: `FonosApp/Views/PendingRecordingsView.swift`
- Modify: `FonosApp/Views/Components/PendingRecordingRow.swift:33-36`
- Modify: `FonosApp/Views/ContentView.swift:120-122,125,181-200,207,226-229`
- Test: `FonosAppTests/NoteINV03TabTests.swift:14-20`, `FonosAppTests/PendingRecordingFailureTests.swift`

- [ ] **Step 1: Write the failing tests**

In `FonosAppTests/NoteINV03TabTests.swift`, replace the test with:

```swift
    @Test("ContentView exposes the five production tabs in display order")
    func contentViewHasFiveTabs() {
        #expect(ContentView.AppTab.allCases == [
            .dictate, .history, .notes, .pending, .settings
        ])
    }
```

Add this suite at the end of `FonosAppTests/PendingRecordingFailureTests.swift`:

```swift
struct PendingRecordingTitleTests {
    private func recording(
        surface: PendingRecording.Surface,
        noteEntryID: UUID? = nil
    ) -> PendingRecording {
        PendingRecording(
            id: UUID(), surface: surface, workflowID: nil, notebookID: nil,
            createdAt: Date(), lastError: "e", attempts: 0, durationSeconds: 1,
            noteEntryID: noteEntryID
        )
    }

    @Test("titles say what each recording is")
    func titles() {
        #expect(PendingRecordingsView.title(
            for: recording(surface: .dictate), recipeName: "Polish", notebookName: nil
        ) == "Polish")
        #expect(PendingRecordingsView.title(
            for: recording(surface: .dictate), recipeName: nil, notebookName: nil
        ) == "Dictation")
        #expect(PendingRecordingsView.title(
            for: recording(surface: .note), recipeName: nil, notebookName: "Work"
        ) == "Voice note · Work")
        #expect(PendingRecordingsView.title(
            for: recording(surface: .note, noteEntryID: UUID()), recipeName: nil, notebookName: "Ideas"
        ) == "Addition · Ideas")
        #expect(PendingRecordingsView.title(
            for: recording(surface: .note), recipeName: nil, notebookName: nil
        ) == "Voice note")
    }
}
```

- [ ] **Step 2: Run them and confirm they fail**

Run with `<Suite>` = `NoteINV03TabTests`. Expected: build FAILS, no member `pending`.

- [ ] **Step 3: Add the row label**

In `FonosApp/Views/Components/PendingRecordingRow.swift`, after the `Text(recording.lastError)` block add:

```swift
                if recording.autoRetryStoppedAt != nil {
                    Text("Won't retry automatically")
                        .font(.system(size: 12))
                        .foregroundColor(Color(hex: "#fafaf9").opacity(0.5))
                }
```

Then give every row a visible Retry button. In the same file, change the `else` branch of `if isRetrying` so it starts with the button, leaving the `Menu` after it as it is:

```swift
            } else {
                Button(action: onRetry) {
                    Text("Retry")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(Self.accent)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)

                Menu {
```

`.borderless` matters: inside a `List`, any other style makes a tap anywhere on the row fire the button. The row is shared, so History and notebooks get the button too. No unit test covers this, so Step 7 verifies it.

Then make a left swipe discard the recording. In the same file, after the row's `.contextMenu { … }` modifier add:

```swift
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            if !isRetrying {
                Button(role: .destructive, action: onDiscard) {
                    Label("Discard", systemImage: "trash")
                }
            }
        }
```

A full swipe discards at once with no confirmation, which is what was asked for. The modifier does nothing outside a `List`, so the row's `#Preview` is unaffected.

- [ ] **Step 4: Create the view**

```bash
python3 /Users/grillermo/c/third-parties/fonos-ios/.git/add_to_pbxproj.py PendingRecordingsView.swift HistoryView.swift
```

Write `FonosApp/Views/PendingRecordingsView.swift`:

```swift
import SwiftUI

/// Every recording waiting for transcription, from Dictate, the keyboard and
/// Notes. A row's Retry copies the text; Retry All doesn't.
struct PendingRecordingsView: View {
    @ObservedObject var dictationViewModel: DictationViewModel
    @ObservedObject var noteViewModel: NoteViewModel
    @ObservedObject var autoRetrier: PendingRecordingAutoRetrier
    let noteService: NoteService

    @State private var recordings: [PendingRecording] = []
    @State private var retryError: String?

    private var store: PendingRecordingStore { dictationViewModel.pendingStore }

    var body: some View {
        NavigationStack {
            ZStack {
                Color(hex: "#1a1917")
                    .ignoresSafeArea()

                if recordings.isEmpty {
                    ContentUnavailableView(
                        "Nothing pending",
                        systemImage: "checkmark.circle",
                        description: Text("Recordings that couldn't be transcribed wait here.")
                    )
                } else {
                    list
                }
            }
            .navigationTitle("Pending")
            .navigationBarTitleDisplayMode(.large)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                if !recordings.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        if autoRetrier.isRetryingAll {
                            ProgressView()
                        } else {
                            Button("Retry All") {
                                Task { await autoRetrier.retryAll() }
                            }
                        }
                    }
                }
            }
            .onAppear(perform: reload)
            .onReceive(NotificationCenter.default.publisher(for: .pendingRecordingsChanged)) { _ in
                reload()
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
    }

    private var list: some View {
        List {
            ForEach(recordings) { recording in
                PendingRecordingRow(
                    recording: recording,
                    title: title(for: recording),
                    isRetrying: dictationViewModel.retryingPendingIDs.contains(recording.id)
                        || noteViewModel.retryingPendingIDs.contains(recording.id),
                    onRetry: { retry(recording) },
                    onDiscard: { discard(recording) }
                )
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    static func title(
        for recording: PendingRecording,
        recipeName: String?,
        notebookName: String?
    ) -> String {
        switch recording.surface {
        case .dictate:
            return recipeName ?? String(localized: "Dictation")
        case .note:
            let kind = recording.noteEntryID == nil
                ? String(localized: "Voice note")
                : String(localized: "Addition")
            return notebookName.map { "\(kind) · \($0)" } ?? kind
        }
    }

    private func title(for recording: PendingRecording) -> String {
        Self.title(
            for: recording,
            recipeName: recording.workflowID.flatMap {
                dictationViewModel.config.workflowCatalog.workflow(id: $0)?.name
            },
            notebookName: recording.notebookID.flatMap { noteService.notebook(id: $0)?.title }
        )
    }

    private func reload() {
        recordings = store.all()
    }

    private func retry(_ recording: PendingRecording) {
        Task {
            do {
                switch recording.surface {
                case .dictate:
                    _ = try await dictationViewModel.retryPendingRecordingQuietly(recording.id)
                case .note:
                    _ = try await noteViewModel.retryPendingRecording(recording.id)
                }
            } catch is CancellationError {
            } catch {
                retryError = error.localizedDescription
            }
            reload()
        }
    }

    private func discard(_ recording: PendingRecording) {
        switch recording.surface {
        case .dictate: dictationViewModel.discardPendingRecording(recording.id)
        case .note: noteViewModel.discardPendingRecording(recording.id)
        }
    }
}
```

- [ ] **Step 5: Add the tab and wire the retrier**

In `FonosApp/Views/ContentView.swift`:

Change the enum:

```swift
    enum AppTab: Hashable, CaseIterable {
        case dictate, history, notes, pending, settings
    }
```

After the `selectedTab` line add:

```swift
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var autoRetrier = PendingRecordingAutoRetrier()
    @State private var networkMonitor = PendingNetworkMonitor()
    @State private var pendingCount = 0
```

After the `NotesView` tab's `.tag(AppTab.notes)` add:

```swift
            PendingRecordingsView(
                dictationViewModel: dictationViewModel,
                noteViewModel: noteViewModel,
                autoRetrier: autoRetrier,
                noteService: noteService
            )
                .tabItem {
                    Label("Pending", systemImage: "waveform.badge.exclamationmark")
                }
                .badge(pendingCount)
                .tag(AppTab.pending)
```

At the end of the `.onAppear` block, after `drainPendingDeepLinks()`, add:

```swift
            startAutoRetry()
```

Directly after that `.onAppear { … }` block add:

```swift
        .onChange(of: scenePhase) { _, phase in
            autoRetrier.setActive(phase == .active)
        }
        .onReceive(NotificationCenter.default.publisher(for: .pendingRecordingsChanged)) { _ in
            pendingCount = dictationViewModel.pendingStore.all().count
            autoRetrier.recordingsChanged()
        }
```

Add this method to `ContentView`, after `body`:

```swift
    private func startAutoRetry() {
        pendingCount = dictationViewModel.pendingStore.all().count
        autoRetrier.isBusy = { [dictationViewModel, noteViewModel] in
            dictationViewModel.isRunBusy || noteViewModel.isRunBusy
        }
        autoRetrier.retry = { [dictationViewModel, noteViewModel] recording in
            switch recording.surface {
            case .dictate:
                _ = try await dictationViewModel.retryPendingRecordingQuietly(recording.id, copy: false)
            case .note:
                _ = try await noteViewModel.retryPendingRecording(recording.id, copy: false)
            }
        }
        networkMonitor.start { [autoRetrier] in autoRetrier.networkBecameAvailable() }
        autoRetrier.setActive(scenePhase == .active)
    }
```

- [ ] **Step 6: Run the tests**

Run `NoteINV03TabTests`, then `PendingRecordingTitleTests`. Expected: PASS.

- [ ] **Step 7: Check the screen in the simulator**

Build and launch on `iPhone 16e`. Confirm five tabs show with no "More" tab, and Pending shows the empty state. With a temporary debug recording, which must not be committed, confirm on Pending, History and a notebook that the Retry button is visible, that tapping it retries, that tapping elsewhere on the row does nothing, that the ⋯ menu still opens, that swiping left discards the recording, and that a row cannot be swiped while it is retrying. Also confirm that swiping History sessions and notes still deletes them as before.

- [ ] **Step 8: Commit**

```bash
git add FonosApp/Views/PendingRecordingsView.swift FonosApp/Views/Components/PendingRecordingRow.swift FonosApp/Views/ContentView.swift FonosAppTests/NoteINV03TabTests.swift FonosAppTests/PendingRecordingFailureTests.swift FonosApp.xcodeproj/project.pbxproj
git commit -m "feat(pending): add the Pending tab listing every waiting recording

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
```

---

### Task 8b: Playback button

**Files:** Create `FonosApp/Services/PendingRecordingPlayer.swift`, `FonosAppTests/PendingRecordingPlayerTests.swift`. Modify `PendingRecordingRow.swift`, `ContentView.swift`, `DictationRecordingFlow.swift` (`startRecording`), `NoteViewModel.swift` (`startRecording`).

Follow the spec's Playback section. Tests use a fake clip through the injected `makeClip` closure and cover: toggle starts and stops, a second recording replaces the first, reaching the end clears it, an unplayable file stays stopped, blocked does nothing, removing the recording stops it. The row's leading icon becomes a 44pt button: `play.circle.fill`, or `stop.circle.fill` while playing.

---

### Task 9: Full suite and deploy

- [ ] **Step 1: Run every test**

```bash
xcodebuild test -project FonosApp.xcodeproj -scheme FonosApp -destination 'platform=iOS Simulator,name=iPhone 16e' 2>&1 | tail -30
```

Expected: `** TEST SUCCEEDED **`. Fix any failure before going on, and report what failed.

- [ ] **Step 2: Run the static checks**

```bash
scripts/verify-static.sh
```

Expected: exit 0.

- [ ] **Step 3: Deploy**

Run the `deploy-ios` skill. `CLAUDE.local.md` gives standing approval for this once tests pass on `main`. After the deploy, success or failure, send the ntfy install link.
