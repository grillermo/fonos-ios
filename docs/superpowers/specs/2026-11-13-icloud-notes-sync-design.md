# iCloud Drive sync for notes

## Goal

Notes sync automatically and transparently to iCloud Drive, so each notebook can be
opened on the Mac from the iCloud Drive "Fonos" folder.

## Decisions

- **One-way mirror.** The phone is the source of truth and writes files to iCloud Drive;
  edits made to those files on the Mac are overwritten. Keeps it simple, with no conflicts.
- **One `.md` file per notebook**, using the existing Markdown export format. Matches
  what the Share export already produces.
- **Always on, no settings UI.** Syncs whenever iCloud Drive is available and does nothing
  silently when it isn't.
- **Approach 1: debounced full mirror on save** (over per-mutation hooks in `NoteService`,
  and over SwiftData + CloudKit). Stateless and self-healing, catches every writer
  including background recording; CloudKit syncs the database, not files, so it misses
  the goal.

## Architecture

### Container and entitlements

- `FonosApp/Resources/FonosApp.entitlements` gains:
  - `com.apple.developer.icloud-container-identifiers` = `[iCloud.me.chiq.fonos]`
  - `com.apple.developer.ubiquity-container-identifiers` = `[iCloud.me.chiq.fonos]`
  - `com.apple.developer.icloud-services` = `[CloudDocuments]`
- The app's Info.plist gains `NSUbiquitousContainers` →
  `iCloud.me.chiq.fonos` → `NSUbiquitousContainerIsDocumentScopePublic = true`,
  `NSUbiquitousContainerName = Fonos`, `NSUbiquitousContainerSupportedFolderLevels = None`.
  This makes the folder appear as **iCloud Drive → Fonos** on the Mac.
- Files live in `<container>/Documents/`.
- Only the main app target gets the entitlement. Keyboard, widget and intents do not.
- **Manual prerequisite (user, developer.apple.com):** enable the iCloud capability on
  App ID `me.chiq.fonos` (team Q3WS4MWCW3) and create/assign the container
  `iCloud.me.chiq.fonos`. Automatic signing creates profiles, not App ID capabilities.
  The `ipa_builder.rb` header comment lists it alongside the existing App Group prerequisite.

### Units

**`NotesMirror`** (`FonosApp/Services/NotesMirror.swift`): pure file logic, no iCloud and
no SwiftData. Input: a root directory URL, a list of `(notebookID: UUID, title: String,
markdown: String)` snapshots, and a `FileWriting` abstraction (default: plain
`FileManager`; the iCloud layer passes a coordinated one). Behavior:

1. Read the manifest `<root>/.fonos-mirror.json`: `{ notebookID: filename }`. If it is
   missing or unreadable, treat it as empty.
2. Assign filenames: `NoteService.sanitizedFilename(title) + ".md"`. Sort notebooks by
   `createdAt` then `id` (passed in the snapshot) so assignment is stable. On a
   case-insensitive collision with an already assigned name, use `<name> (2).md`,
   `(3)`, and so on.
3. For each notebook, write the file only when it is missing or its bytes differ from
   the new Markdown.
4. Delete every file that the old manifest lists and that the new assignment no longer
   uses (covers deleted and renamed notebooks). Files not in the manifest are never
   touched.
5. Write the new manifest, only if it changed.

Returns a small result (`written`, `deleted`, `unchanged` counts) for logging and tests.

**`ICloudNotesSync`** (`FonosApp/Services/ICloudNotesSync.swift`): the iCloud adapter.
- Resolves the container with `FileManager.default.url(forUbiquityContainerIdentifier:
  "iCloud.me.chiq.fonos")` on a background task (Apple requires off-main), cached after
  the first success. A `nil` result (signed out or iCloud Drive off) skips the sync and
  logs once per launch via `os.Logger`.
- Builds snapshots on the main actor from `NoteService.allNotebooks()` and
  `entriesForNotebook(_:)` (same ordering as the Share export) and
  `exportMarkdown(notebook:entries:)`. Then it hands them to `NotesMirror` off-main.
- Writes and deletes go through `NSFileCoordinator` (`.forReplacing` / `.forDeleting`).
- Debounce: each trigger cancels a pending task and schedules a new one 2 s out.
  At most one mirror run happens at a time. A trigger during a run schedules one more run
  afterwards.
- Errors are logged and swallowed. They never surface in the UI or affect note saving.

### Triggers and wiring

- `FonosApp.init` creates `ICloudNotesSync(modelContainer:)` and holds it.
- Triggers:
  - `ModelContext.didSave` notifications (filtered to saves touching `NoteContainer` or
    `NoteEntry` when the payload exposes it; otherwise every save, since the run is cheap
    and skips unchanged files).
  - App launch.
  - `scenePhase` becoming `.active`.
- Screenshot demo mode (`ScreenshotDemoData.isEnabled`, in-memory store) disables the sync.

## File content

Exactly `NoteService.exportMarkdown` output: `# <title>`, then for each entry a bold
ISO-8601 timestamp, the processed text (falling back to raw), separated by `---`; empty
notebooks get `*No entries.*`. No format changes in this feature.

## Error handling

| Situation | Behavior |
|---|---|
| iCloud signed out, iCloud Drive off, or entitlement missing | Skip, log once, retry on next trigger |
| Write or delete fails for one file | Log, continue with the others; the manifest still reflects files actually written |
| Corrupt manifest | Treat as empty (worst case: stale files from before are left behind, never user files deleted) |
| User edits a file on the Mac | Overwritten on the next change to that notebook (one-way by decision) |
| User adds their own files to the folder | Never touched (not in manifest) |

## Testing

`FonosAppTests/NotesMirrorTests.swift`, against a temp directory with the plain
`FileManager` writer:

- creates one `.md` per notebook with the expected content and a manifest
- a second run with identical input writes nothing (`unchanged` = n, mtimes unchanged)
- a renamed notebook writes the new file and deletes the old one
- a deleted notebook's file is removed
- two notebooks with the same title get `X.md` and `X (2).md`, stable across runs
- a foreign file in the root survives every run
- a corrupt manifest does not crash and does not delete foreign files

The iCloud adapter is verified by hand after deploy: create, edit, rename and delete a
notebook on the phone and confirm the files in iCloud Drive → Fonos on the Mac.

## Out of scope

- Mac → phone edits (two-way sync), per-note files, a settings toggle or status UI.
- Syncing dictation history (`DictationSession`).
