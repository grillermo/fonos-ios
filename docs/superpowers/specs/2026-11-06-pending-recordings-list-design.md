# Pending recordings list

## Goal

Audio whose transcription fails stays on the phone until the server comes back
or the user retries it. Every kept recording is visible in one place, and the
app retries them by itself when the server returns.

## Background

The report was an HTTP 415 while recording a note, with the server believed
down, and the suspicion that a fallback transcriber rejected M4A. What the code
and the `mema` log on the PC show:

- There is no second transcriber. The fallback is the profile's Fallback URL:
  the same `mema` server through its public tunnel.
- `mema` returned the 415 itself at 14:01:17 on 2026-11-06, through the tunnel:
  `ffprobe` could not read the upload ("Could not read audio duration"). It is
  assumed to be the reported error because it is the most recent 415 in the log.
- There was one request and no WAV re-send, so it was most likely a Retry of a
  kept M4A. Why that file was unreadable is unknown.
- The main app's Dictate and Notes flows keep the audio on any failure, except
  for empty audio or no speech.
- The keyboard flow keeps nothing: `BackgroundRecordingProcessing` only writes
  the error.
- Kept notes appear only inside their notebook and dictations only in History.
  Nothing retries them automatically.

## Decisions

1. **Keep the tunnel route.** The profile's Fallback URL stays; it is the same
   server, not another transcriber. Rationale: transcription keeps working away
   from home. If LAN and tunnel both fail, the audio stays pending.
2. **Show both failures when both routes fail.** Rationale: showing only the
   tunnel's error hid the real cause.
3. **Auto-retry when the server returns, plus manual Retry.** Replaces decision
   4 of `2026-10-29-retry-failed-transcriptions-design.md`. Rationale: "the
   audio file stays on the device until the server comes back or I click
   retry".
4. **A fifth Pending tab with a count badge** lists all pending recordings.
   Rationale: user's choice over a conditional banner or a Settings row; it
   stays one tap away.
5. **Keyboard failures keep their audio.** Rationale: the same expectation
   applies to every recording.
6. **Auto-retry saves the text but does not copy it; manual Retry still
   copies.** Rationale: copying would overwrite the clipboard unprompted.
7. **Auto-retry never fires recipe outputs.** Decision 6 of the 2026-10-29 spec
   applies: later retries must not cause surprising side effects.
8. **Existing rows in History and each notebook stay.** Rationale: decision 3
   of the 2026-10-29 spec still holds.
9. **Every recording has a playback button on its left**, replacing the warning
   icon: a circle with a triangle that turns into a stop button while playing.
   No pause. Supersedes the earlier "no playback" answer; the user asked for it
   during implementation. `PendingRecordingRow` is shared, so History and
   notebooks get it too.
10. **The cause of the 415 is out of scope.** Finding it needs `mema` to keep
    rejected uploads, which is a separate change in that repo.
11. **Every recording has a visible Retry button.** It sits on the row, beside
    the ⋯ menu, and `PendingRecordingRow` is shared, so History and notebooks get
    it too. Rationale: the user asked for it; a menu item is easy to miss.
12. **Swiping left on a recording discards it.** A full swipe deletes the audio
    with no confirmation, and it is off while that item is retrying. It lives on
    `PendingRecordingRow`, so History and notebooks get it too. Rationale: the
    user asked for it.

## Part 1: keeping the audio

### Keyboard failures

When the recipe fails in `BackgroundRecordingProcessing`, and
`PendingRecordingStore.shouldKeep` allows it, save the audio with surface
`.dictate` and the workflow ID that ran. Then write the error to the keyboard as
today. A failure to save is logged and does not change the error the keyboard
receives. A cancelled run keeps nothing.

### Error when both routes fail

`EndpointFailover.run` currently drops the primary's error once it falls back.
When the fallback also fails, it throws a new
`EndpointFailoverError(primary: Error, fallback: Error)`. Its description reads
`LAN: <primary error> · Tunnel: <fallback error>`. Cancellation is rethrown
unwrapped, and a run that only tried the fallback throws that error unchanged.

### Typed HTTP status

Add `STTError.http(status: Int, body: String)`, thrown by `WhisperSTT.validate`
for statuses other than 200, 400 and 401. Status 400 changes to this case too.
401 stays `.authenticationFailed`. The description text stays as it is now.

## Part 2: Pending tab

- `ContentView.AppTab` gains `.pending`, between `.notes` and `.settings`.
- The tab uses `.badge(count)`. The count comes from `pendingStore.all().count`,
  refreshed on launch and on `.pendingRecordingsChanged`.
- New `PendingRecordingsView` lists `all()`, newest first, using
  `PendingRecordingRow`. The list shows an empty state when there is nothing
  pending.
- Row titles:
  - dictation: the recipe's name, or `Dictation`;
  - new note: `Voice note · <notebook name>`;
  - addition: `Addition · <notebook name>`;
  - a deleted notebook drops the suffix.
- Each row shows a Retry button beside the ⋯ menu, and a spinner in their place
  while retrying. The menu keeps Retry, Copy error and Discard.
- Swiping left on a row discards it. There is no swipe while it is retrying.
- Row actions Retry and Discard go to `DictationViewModel` or `NoteViewModel` by
  surface. Both are the existing quiet retry paths.
- The row shows `Won't retry automatically` when `autoRetryStoppedAt` is set.
- A **Retry All** toolbar button runs every item, oldest first, including
  stopped ones. It stops at the first temporary failure, skips past permanent
  ones, and copies nothing. It shows a spinner and is disabled while running.

### Playback

`PendingRecordingPlayer` (`@MainActor`, one shared instance) plays one recording
at a time. `toggle(id)` starts it, or stops it if it is already playing. Starting
another recording stops the first.

- Playback stops when it reaches the end, when that recording is removed, when
  the app leaves the foreground, and when a recording starts. Otherwise the mic
  would pick it up.
- It refuses to start while a recording or transcription runs.
- Keyboard Ready and capture share `AVAudioSession`. If the session is already
  `.playAndRecord`, the player keeps it and routes output to the speaker for the
  length of the clip. Otherwise it uses `.playback` and deactivates afterwards.
- A file that can't be played leaves the button as play and logs the error.

## Part 3: auto-retry

New `PendingRecordingAutoRetrier` (`@MainActor`), owned by `ContentView`. It
takes a retry closure, a busy check and an injectable clock, so it can be tested
without view models.

### Triggers

A pass starts when any of these happens, if something is eligible and no pass is
running:

- the app becomes active (`scenePhase`);
- `NWPathMonitor` reports a path change to satisfied;
- the timer fires.

A newly kept recording does not start a pass, because it has only just failed.
It arms the timer instead, so the first retry comes a minute later.

The timer runs only while the app is active and an eligible item exists. Waits
are 1, 2, 5, then 15 minutes, staying at 15. Becoming active, a network change,
or a success resets it to 1 minute. There is no background execution.

### A pass

Takes eligible items (`autoRetryStoppedAt == nil`) oldest first, one at a time.
There is no separate server probe; the oldest item's retry is the test.

| Result | Action |
|---|---|
| Success | Discard the audio, reset the timer, next item |
| Temporary failure | Record the attempt, end the pass, wait for the timer |
| Permanent failure | Record the attempt, set `autoRetryStoppedAt`, next item |
| Item gone (`notFound`) | Next item |
| Busy or cancelled | End the pass, no attempt recorded |

Before each item, the pass ends if a run is busy: `DictationViewModel.isRunBusy`,
or `NoteViewModel.recordingState` is `.recording` or `.processing`.

### Failure classes

New `PendingRecordingFailure.classify(_:) -> .temporary | .permanent | .busy`:

- **Temporary:** `URLError`; `STTError.timeout` and `.networkUnavailable`;
  `.http` with 408, 429 or 5xx; any other unknown error. Unknown errors are
  temporary so a recording never silently leaves auto-retry.
- **Permanent:** `.http` with any other status, including 400 and 415;
  `.badRequest`, `.authenticationFailed`, `.consentRequired`,
  `.insecureEndpoint`,
  `.m4aUnsupported`, `.profileUnavailable`;
  `PendingRecordingError.recipeUnavailable` and `.notebookUnavailable`.
- **Busy:** `PendingRecordingError.dictationBusy`, `.alreadyRetrying`,
  `CancellationError`.

An `EndpointFailoverError` is temporary if either side is temporary, otherwise
permanent.

### Model and store

- `PendingRecording` gains `var autoRetryStoppedAt: Date? = nil`. It is optional
  so JSON saved by earlier builds still decodes.
- `recordAttempt` gains a `permanent: Bool` argument: true sets
  `autoRetryStoppedAt`, false clears it. So a manual Retry that fails temporarily
  puts the item back in auto-retry.
- A recording first saved with a permanent failure is saved with
  `autoRetryStoppedAt` set.

### Clipboard

`DictationViewModel.retryPendingRecordingQuietly` and
`NoteViewModel.retryPendingRecording` gain a `copy: Bool = true` argument.
Auto-retry and Retry All pass `false`.

## Error handling

- Audio is discarded only after the text is saved, as today.
- A note whose retry appends to a deleted note becomes a new note, as today.
- Auto-retry shows no error dialog: its failures appear only as the row's last
  error.

## Testing

- `PendingRecordingAutoRetrier`, with a fake retry closure and clock: oldest
  first, timer sequence and resets, pausing when busy, ending on temporary,
  continuing past permanent, skipping stopped items, no parallel passes.
- `PendingRecordingFailure.classify`: every case above, including both sides of
  `EndpointFailoverError`.
- `EndpointFailover`: both errors reported, cancellation unwrapped.
- `WhisperSTT`: 415 and 503 produce `.http` with the same description as before.
- `PendingRecordingStore`: JSON without `autoRetryStoppedAt` decodes;
  `recordAttempt` sets and clears it.
- Background processing: a failed run keeps the audio; cancellation does not.
- `copy: false` leaves the clipboard unchanged on both retry paths.
- `NoteINV03TabTests` expects the new tab.
