# Words server vocabulary sync: design

Date: 2026-12-18

## Goal

Fonos always transcribes with the right spelling of the names in the user's own projects (`grillermo`, `vvterm`, `yosubee`...) by loading them, as a vocabulary book, from the user's words server. Whisper Medium (the app's STT model of choice) gets them in its initial prompt.

## The server (already built and running)

Project: `~/c/words` on the macmini. `GET https://my-projects.chiq.me/words` with HTTP Basic auth returns `text/plain`: one name per line, **ranked most-likely-to-be-misheard first**, capped at 450 characters joined with `", "` (about 33 names today). An LLM picks them; the server re-picks whenever a folder is created, renamed or removed. `401` without valid credentials. An empty body means the server has no list yet.

The ranking and the cap are on purpose: Whisper reads only the last ~224 tokens of its initial prompt, invented words cost 3 to 5 tokens each, and `VocabApplier.buildSTTPrompt` keeps terms **from the front** until its 600-character budget is spent. So the app must keep the server's order and must not change the 600-character budget.

## Decisions

| Topic | Decision |
|---|---|
| Where words live | One managed vocab book, id `my-projects-words`, name "My projects", in the existing `VocabStore`. |
| Overwrite rule | Every successful fetch replaces the book's `terms` and nothing else. The server always wins; local edits to the terms are overwritten. |
| First sync | Creates the book and mounts it globally. Later syncs leave `enabled` and the mounts as the user set them, so the book can still be switched off. |
| Order | Preserved exactly as served. Never sorted or deduplicated out of order. |
| Credentials | Required. URL (prefilled `https://my-projects.chiq.me/words`, editable), username and password. All three in the Keychain (`KeychainStore`, service `com.fonos.words-server`). Without username and password nothing is fetched. |
| When it syncs | On launch and every time the app becomes active (this covers opening from the widget, Siri, a deep link or the keyboard). No polling, no throttle. Concurrent triggers share one request. |
| Offline or server down | Silently keep the cached list (the book already in `VocabStore` is the cache). No banner. |
| Wrong credentials (401) | Keep the cached list; show "Wrong username or password" in Settings › Vocab. No banner. |
| Empty list | Treated as no data: keep the previous terms, show "Server sent an empty list" in Settings. |
| Test button | In Settings › Vocab › Words server: fetches with the values currently typed (saved or not) and shows the result inline ("Works: 33 words" or the failure). Does not change the stored list. |
| Scenario import | `VocabStore.replace` (used by scenario import) must keep the managed book and its global mount. |
| Privacy | The app sends only the credentials to the user's own server, no user data. No new tracked API, so `PrivacyInfo.xcprivacy` is unchanged. |

## Components

- `WordsClient` (new, `Services/WordsClient.swift`): one async `fetch(url:username:password:)` returning `[String]`, typed failures (`unauthorized`, `offline`, `badURL`, `badResponse`). Injectable `URLSession`. Pure `parse` (trim, drop blanks, drop repeats, keep order).
- `WordsServerSettings` (new): URL, username, password in Keychain plus last-sync date and count in UserDefaults.
- `WordsSync` (new, main actor, `ObservableObject`): `refresh()` applies the policy above and publishes a `Status` for the UI.
- `VocabStore` (changed): `wordsBookID`, `applyServerWords(_:)`, and `replace` keeps the managed book.
- `WordsServerSection` (new view) at the top of `VocabTab`: URL, username, password, Test, Save & Sync, status line.
- `FonosApp` (changed): owns one `WordsSync`, runs `refresh()` at launch and on `scenePhase == .active`.

## Out of scope

Editing the server's list from the app, per-mode word lists, background fetches, shipping a build (`./deploy` is separate).
