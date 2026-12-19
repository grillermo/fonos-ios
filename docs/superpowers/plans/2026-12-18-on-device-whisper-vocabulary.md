# On-Device Whisper Vocabulary (Fonos) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use subagent-driven-development (recommended) or executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Whisper running on the iPhone spells the user's project names correctly in Fonos.

**Architecture:** Fix the words server URL so the list arrives, pass the list to WhisperKit as an initial prompt, and run a sound-alike correction over the transcript for the names the prompt misses. The prompt policy and the corrector are pure code in the app; the only vendored edits are a prompt parameter and a filter that works around a WhisperKit bug.

**Tech Stack:** Swift 6 app, Swift 5 vendored package (`Vendor/Dictus`), WhisperKit 0.18.0, Swift Testing.

---

## Background

- The words server answers `GET /projects` (basic auth, `text/plain`) with one project name per line, the names Whisper is most likely to misspell **first**.
- Whisper accepts a short text before the audio (the *prompt*) that biases its spelling. WhisperKit 0.18.0 has a bug: when the model predicts end-of-text at a prompt position, decoding stops and the result is empty (Argmax #372). `PromptEndGuard` bans that token while the prompt is being read. Do not drop it, and do not replace it with `firstTokenLogProbThreshold = nil` or a shorter prompt: neither one alone fixes the empty text.
- WhisperKit keeps only the **last** 111 prompt tokens, so the app must cut the list itself, keeping names from the front.
- Stay on WhisperKit 0.18.0 and keep its default retries.
- Cost measured on the Mac mini with Whisper Medium: about 1.9 s more on a 14 s clip (3.6 s to 5.5 s), and about 4.3 s more on 3 s of near-silence (0.7 s to 5.0 s). The iPhone has not been measured; the last task does that.

## Ground rules

- Repo: `~/c/fonos-ios`, branch `main`. Run every command from the repo root.
- Set this once per shell:

~~~bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=clone.defaultRemoteName GIT_CONFIG_VALUE_0=origin
~~~

- New app and test files must be registered in `FonosApp.xcodeproj`. Files under `Vendor/Dictus` must not: it is a Swift package.
- Parakeet and Nemotron take no prompt. They still get the spelling correction, like every other engine, because it runs on the finished transcript.

## Files

| File | Change |
|---|---|
| `FonosApp/Services/WordsServerSettings.swift` | New default URL; a stored old default reads as the new one |
| `FonosApp/Services/SoundAlikeCorrector.swift` | New: restores names by sound |
| `FonosApp/Services/VoiceWorkflowSupport.swift` | Runs the corrector after the vocabulary rules |
| `FonosApp/Services/WhisperPromptPolicy.swift` | New: what fits in the prompt |
| `Vendor/Dictus/Sources/DictusModels/Facade/PromptEndGuard.swift` | New: the empty-text guard |
| `Vendor/Dictus/Sources/DictusModels/Vendored/SpeechModelProtocol.swift` | `WhisperKitEngine` installs the guard and accepts a prompt |
| `Vendor/Dictus/Sources/DictusModels/Facade/OnDeviceModels.swift` | Passes the prompt to `WhisperKitEngine` |
| `Vendor/Dictus/VENDORED.md` | Lists both vendored changes |
| `FonosApp/Services/OnDeviceSTT.swift` | Builds the prompt from the vocabulary |
| `FonosAppTests/OnDeviceVocabularyTests.swift` | New tests |
| `FonosAppTests/WordsSyncTests.swift` | URL tests |

---

### Task 1: Point the words server at `/projects`

The server renamed its route, and the app's default URL still ends in `/words`, which answers 404.

**Files:**
- Modify: `FonosApp/Services/WordsServerSettings.swift:7,24`
- Test: `FonosAppTests/WordsSyncTests.swift` (suite `WordsServerSettingsTests`)

- [ ] **Step 1: Write the failing tests**

In `FonosAppTests/WordsSyncTests.swift`, replace:

~~~swift
        #expect(s.url == "https://my-projects.chiq.me/words")
        #expect(s.credentials == nil)
    }
~~~

with:

~~~swift
        #expect(s.url == "https://my-projects.chiq.me/projects")
        #expect(s.credentials == nil)
    }

    @Test("a saved copy of the old default URL reads as the new one")
    func oldDefaultURL() throws {
        let s = settings()
        try s.save(url: "https://my-projects.chiq.me/words", username: "words", password: "pw")
        #expect(s.url == "https://my-projects.chiq.me/projects")
        #expect(s.credentials?.url == "https://my-projects.chiq.me/projects")
    }
~~~

- [ ] **Step 2: Run them to see them fail**

~~~bash
xcodebuild test -project FonosApp.xcodeproj -scheme FonosApp -destination 'platform=iOS Simulator,name=iPhone 16e' -only-testing:FonosAppTests/WordsServerSettingsTests 2>&1 | tail -30
~~~

Expected: `defaults` and `oldDefaultURL` fail, reporting the `/words` URL.

- [ ] **Step 3: Implement**

In `FonosApp/Services/WordsServerSettings.swift`, replace:

~~~swift
    static let defaultURL = "https://my-projects.chiq.me/words"
~~~

with:

~~~swift
    static let defaultURL = "https://my-projects.chiq.me/projects"
    /// The default until the server renamed its route. Saving the settings
    /// stored it in the Keychain, so it is still there on existing installs.
    private static let retiredDefaultURL = "https://my-projects.chiq.me/words"
~~~

and replace:

~~~swift
    var url: String { read("url").flatMap { $0.isEmpty ? nil : $0 } ?? Self.defaultURL }
~~~

with:

~~~swift
    var url: String {
        guard let saved = read("url"), !saved.isEmpty, saved != Self.retiredDefaultURL else {
            return Self.defaultURL
        }
        return saved
    }
~~~

- [ ] **Step 4: Run the tests again**

Same command as Step 2. Expected: the suite passes.

- [ ] **Step 5: Commit**

~~~bash
git add FonosApp/Services/WordsServerSettings.swift FonosAppTests/WordsSyncTests.swift
git commit -m "Fetch the project names from /projects

The server renamed the route, so the old default URL answers 404. Installs that saved the old default are moved along.

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
~~~

---

### Task 2: Correct names by sound

**Files:**
- Create: `FonosApp/Services/SoundAlikeCorrector.swift`
- Create: `FonosAppTests/OnDeviceVocabularyTests.swift`
- Modify: `FonosApp/Services/VoiceWorkflowSupport.swift:15-17`
- Modify: `FonosApp.xcodeproj/project.pbxproj`

- [ ] **Step 1: Save the project-file helper outside the repo**

~~~bash
cat > /tmp/pbx-add.rb <<'RUBY'
# usage: ruby /tmp/pbx-add.rb <group-anchor-file> <new-file> <id-prefix> [tests]
# group-anchor-file: an existing file in the same group, e.g. VocabStore.swift
path = "FonosApp.xcodeproj/project.pbxproj"
anchor, name, id, tests = ARGV
ref, build = "#{id}01", "#{id}02"
s = File.read(path)
abort "already registered" if s.include?("/* #{name} */")
def after(s, needle, line)
  hits = s.lines.select { |l| l.include?(needle) }
  abort "anchor not unique: #{needle} (#{hits.size})" unless hits.size == 1
  s.sub(/^.*#{Regexp.escape(needle)}.*\n/) { |m| m + line + "\n" }
end
s = after(s, "/* #{anchor} in Sources */ = {isa",
  "\t\t#{build} /* #{name} in Sources */ = {isa = PBXBuildFile; fileRef = #{ref} /* #{name} */; };")
s = after(s, "/* #{anchor} */ = {isa = PBXFileReference",
  "\t\t#{ref} /* #{name} */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = #{name}; sourceTree = \"<group>\"; };")
s = after(s, "\t\t\t\t" + s[/\S+ \/\* #{Regexp.escape(anchor)} \*\/(?=,\n)/], "\t\t\t\t#{ref} /* #{name} */,")
s = after(s, "\t\t\t\t" + s[/\S+ \/\* #{Regexp.escape(anchor)} in Sources \*\/(?=,\n)/], "\t\t\t\t#{build} /* #{name} in Sources */,")
File.write(path, s)
RUBY
~~~

- [ ] **Step 2: Write the failing tests**

Create `FonosAppTests/OnDeviceVocabularyTests.swift`:

~~~swift
import Foundation
import Testing
@testable import FonosApp

@Suite("Sound-alike name correction")
struct SoundAlikeCorrectorTests {
    private let names = ["yosubee", "daisolar", "ventas-libres", "mema"]

    @Test("a name written the way it sounds gets its spelling back")
    func restoresNames() {
        #expect(SoundAlikeCorrector.correct("Open Yosubi, please.", names: names) == "Open yosubee, please.")
        #expect(SoundAlikeCorrector.correct("Yosubi and Dysolar", names: names) == "yosubee and daisolar")
        #expect(SoundAlikeCorrector.correct("ventas libres está caído", names: names) == "ventas-libres está caído")
    }

    @Test("ordinary speech is left alone")
    func leavesOrdinarySpeech() {
        for text in ["yo subí ayer", "ventas, libres", "la mima de la casa", ""] {
            #expect(SoundAlikeCorrector.correct(text, names: names) == text)
        }
        #expect(SoundAlikeCorrector.correct("Open Yosubi", names: []) == "Open Yosubi")
    }

    @Test("the workflow corrects only with the words server's book, after the rules")
    func workflowUsesTheWordsBook() {
        let words = VocabBook(id: VocabStore.wordsBookID, name: "My projects", terms: ["yosubee"])
        let other = VocabBook(
            id: "other", name: "Other", terms: ["daisolar"],
            rules: [VocabRule(from: "you subi", to: "Yosubi")]
        )
        let vocabulary = VoiceWorkflowVocabulary(effectiveBooks: [words, other])
        #expect(vocabulary.correct("open you subi and Dysolar") == "open yosubee and Dysolar")
    }
}
~~~

- [ ] **Step 3: Register both files and run the tests to see them fail**

~~~bash
ruby /tmp/pbx-add.rb VoiceWorkflowSupport.swift SoundAlikeCorrector.swift FE00F0EE00F0EE00F0EE00
ruby /tmp/pbx-add.rb VocabTests.swift OnDeviceVocabularyTests.swift FE00F0AB00F0AB00F0AB00
plutil -lint FonosApp.xcodeproj/project.pbxproj
xcodebuild test -project FonosApp.xcodeproj -scheme FonosApp -destination 'platform=iOS Simulator,name=iPhone 16e' -only-testing:FonosAppTests/SoundAlikeCorrectorTests 2>&1 | tail -30
~~~

Expected: `plutil` says OK, then the build fails because `SoundAlikeCorrector.swift` does not exist.

- [ ] **Step 4: Create `FonosApp/Services/SoundAlikeCorrector.swift`**

~~~swift
import Foundation

/// Restores the spelling of the user's own names when speech recognition wrote
/// something that sounds the same ("Yosubi" for "yosubee", "Dysolar" for
/// "daisolar").
///
/// A name written as one word only ever replaces one word, so "yo subí" stays
/// as it is; "ventas-libres" replaces two. Names whose sound key is under five
/// letters ("mema", "awh") are skipped: too many ordinary words sound like them.
enum SoundAlikeCorrector {
    private static let minimumKeyLength = 5
    /// From this length on, one different vowel inside the word is tolerated.
    private static let minimumFuzzyLength = 7

    static func correct(_ text: String, names: [String]) -> String {
        let candidates = Dictionary(grouping: names.compactMap(Candidate.init), by: \.wordCount)
        let wordCounts = candidates.keys.sorted(by: >)
        guard !wordCounts.isEmpty else { return text }

        let words = wordRanges(in: text)
        var output = ""
        var copied = text.startIndex
        var index = 0
        while index < words.count {
            var match: Candidate?
            for wordCount in wordCounts {
                guard let spoken = spokenKey(text, words: words, at: index, wordCount: wordCount) else { continue }
                match = candidates[wordCount]?.first { soundsAlike(spoken, $0.key) }
                if match != nil { break }
            }
            guard let match else {
                index += 1
                continue
            }
            output += text[copied..<words[index].lowerBound]
            output += match.name
            copied = words[index + match.wordCount - 1].upperBound
            index += match.wordCount
        }
        return output + text[copied...]
    }

    /// Letters that sound alike become the same letter; accents, case and
    /// punctuation are dropped.
    static func soundKey(_ text: String) -> String {
        var key = text
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
        key.removeAll { !isWordCharacter($0) }
        for (pattern, replacement) in soundRules {
            key = key.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        return key
    }

    private static let soundRules: [(String, String)] = [
        ("ph", "f"),
        ("ee|ea|ie|ey|ay|ai|ei|y", "i"),
        ("oo|ou", "u"),
        ("ck|qu|q|c(?![ei])", "k"),
        ("c", "s"),
        ("z", "s"),
        ("(.)\\1+", "$1"),
    ]

    private struct Candidate {
        let name: String
        let key: String
        let wordCount: Int

        init?(name: String) {
            let key = SoundAlikeCorrector.soundKey(name)
            guard key.count >= SoundAlikeCorrector.minimumKeyLength else { return nil }
            self.name = name
            self.key = key
            wordCount = SoundAlikeCorrector.wordRanges(in: name).count
        }
    }

    /// The sound key of `wordCount` words from `index`, or nil when there are
    /// not that many or punctuation separates them.
    private static func spokenKey(
        _ text: String,
        words: [Range<String.Index>],
        at index: Int,
        wordCount: Int
    ) -> String? {
        guard index + wordCount <= words.count else { return nil }
        let window = words[index..<(index + wordCount)]
        for (left, right) in zip(window, window.dropFirst()) {
            let gap = text[left.upperBound..<right.lowerBound]
            guard gap.allSatisfy({ $0 == " " || $0 == "-" || $0 == "_" }) else { return nil }
        }
        return soundKey(String(text[words[index].lowerBound..<words[index + wordCount - 1].upperBound]))
    }

    private static func soundsAlike(_ spoken: String, _ name: String) -> Bool {
        if spoken == name { return true }
        let a = Array(spoken), b = Array(name)
        guard a.count == b.count, a.count >= minimumFuzzyLength else { return false }
        let differences = a.indices.filter { a[$0] != b[$0] }
        guard differences.count == 1, let position = differences.first,
              position > 0, position < a.count - 1 else { return false }
        let vowels: Set<Character> = ["a", "e", "i", "o", "u"]
        return vowels.contains(a[position]) && vowels.contains(b[position])
    }

    private static func wordRanges(in text: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var start: String.Index?
        for index in text.indices {
            if isWordCharacter(text[index]) {
                if start == nil { start = index }
            } else if let begin = start {
                ranges.append(begin..<index)
                start = nil
            }
        }
        if let begin = start { ranges.append(begin..<text.endIndex) }
        return ranges
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber
    }
}
~~~

- [ ] **Step 5: Run it after the vocabulary rules**

In `FonosApp/Services/VoiceWorkflowSupport.swift`:

Replace:

~~~swift
    func correct(_ text: String) -> String {
        VocabApplier.applyRules(text, books: effectiveBooks)
    }
~~~

with:

~~~swift
    /// The user's rules first, then the project names by sound. Only the words
    /// server's book takes part: other books hold ordinary terms, which sound
    /// like too many other words.
    func correct(_ text: String) -> String {
        let names = effectiveBooks.first { $0.id == VocabStore.wordsBookID }?.terms ?? []
        return SoundAlikeCorrector.correct(
            VocabApplier.applyRules(text, books: effectiveBooks),
            names: names
        )
    }
~~~

- [ ] **Step 6: Run the tests**

~~~bash
xcodebuild test -project FonosApp.xcodeproj -scheme FonosApp -destination 'platform=iOS Simulator,name=iPhone 16e' -only-testing:FonosAppTests/SoundAlikeCorrectorTests 2>&1 | tail -30
~~~

Expected: 3 tests pass.

- [ ] **Step 7: Commit**

~~~bash
git add FonosApp/Services/SoundAlikeCorrector.swift FonosApp/Services/VoiceWorkflowSupport.swift FonosAppTests/OnDeviceVocabularyTests.swift FonosApp.xcodeproj/project.pbxproj
git commit -m "Restore project names that were transcribed by sound

Speech recognition writes yosubee as Yosubi. The synced names now replace words that sound the same, whichever engine wrote them.

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
~~~

---

### Task 3: Decide what goes in the prompt

**Files:**
- Create: `FonosApp/Services/WhisperPromptPolicy.swift`
- Modify: `FonosAppTests/OnDeviceVocabularyTests.swift`, `FonosApp.xcodeproj/project.pbxproj`

- [ ] **Step 1: Append the failing tests to `FonosAppTests/OnDeviceVocabularyTests.swift`**

~~~swift
@Suite("Whisper prompt policy")
struct WhisperPromptPolicyTests {
    /// One token per byte, so a prompt can be compared as text.
    private func encode(_ text: String) -> [Int] { text.utf8.map(Int.init) }

    @Test("long audio gets a shorter prompt")
    func budget() {
        #expect(WhisperPromptPolicy.tokenBudget(audioSeconds: 12) == 111)
        #expect(WhisperPromptPolicy.tokenBudget(audioSeconds: 12.1) == 56)
    }

    @Test("names are kept from the front until the budget is full")
    func keepsTheFront() {
        let expected = encode(" Vocabulary: alpha, beta.")
        let tokens = WhisperPromptPolicy.promptTokens(
            base: "", names: ["alpha", "beta", "gamma"], budget: expected.count, encode: encode
        )
        #expect(tokens == expected)
    }

    @Test("the base text comes before the names and survives without them")
    func baseText() {
        #expect(WhisperPromptPolicy.promptTokens(
            base: " Notes. ", names: ["alpha"], budget: 111, encode: encode
        ) == encode(" Notes. Vocabulary: alpha."))
        #expect(WhisperPromptPolicy.promptTokens(
            base: "A long base.", names: ["alpha"], budget: 3, encode: encode
        ) == encode(" A long base."))
    }

    @Test("nothing to say means no prompt")
    func noPrompt() {
        #expect(WhisperPromptPolicy.promptTokens(base: " ", names: [], budget: 111, encode: encode) == nil)
    }
}
~~~

- [ ] **Step 2: Register the file and see the tests fail**

~~~bash
ruby /tmp/pbx-add.rb VoiceWorkflowSupport.swift WhisperPromptPolicy.swift FE00F0FF00F0FF00F0FF00
plutil -lint FonosApp.xcodeproj/project.pbxproj
xcodebuild test -project FonosApp.xcodeproj -scheme FonosApp -destination 'platform=iOS Simulator,name=iPhone 16e' -only-testing:FonosAppTests/WhisperPromptPolicyTests 2>&1 | tail -30
~~~

Expected: the build fails because `WhisperPromptPolicy.swift` does not exist. (If `/tmp/pbx-add.rb` is gone, create it again from Task 2, Step 1.)

- [ ] **Step 3: Create `FonosApp/Services/WhisperPromptPolicy.swift`**

~~~swift
import Foundation

/// Chooses how much vocabulary goes into Whisper's initial prompt.
///
/// WhisperKit keeps only the LAST 111 prompt tokens, while the words server
/// ranks the hardest names FIRST, so an oversized prompt silently loses exactly
/// the names that need it. This keeps names from the front.
enum WhisperPromptPolicy {
    /// WhisperKit's own cap: half the 224-token context, minus one.
    static let shortAudioTokens = 111
    /// Prompt and transcript share the 224-token context. Half a minute of fast
    /// speech needs about 150 tokens, so longer audio gets a shorter prompt.
    static let longAudioTokens = 56
    static let longAudioSeconds = 12.0

    static func tokenBudget(audioSeconds: Double) -> Int {
        audioSeconds > longAudioSeconds ? longAudioTokens : shortAudioTokens
    }

    /// The prompt tokens, or nil when there is nothing to say. `base` is kept
    /// ahead of the names; names are dropped from the end until everything fits.
    static func promptTokens(
        base: String,
        names: [String],
        budget: Int,
        encode: (String) -> [Int]
    ) -> [Int]? {
        let base = base.trimmingCharacters(in: .whitespacesAndNewlines)
        var best = base.isEmpty ? [] : encode(" " + base)
        // A base that fills the window alone is cut by WhisperKit; leave no room for names.
        guard best.count <= budget else { return best }
        var kept: [String] = []
        for name in names {
            let sentence = "Vocabulary: " + (kept + [name]).joined(separator: ", ") + "."
            let tokens = encode(" " + (base.isEmpty ? sentence : base + " " + sentence))
            guard tokens.count <= budget else { break }
            kept.append(name)
            best = tokens
        }
        return best.isEmpty ? nil : best
    }
}
~~~

- [ ] **Step 4: Run the tests**

~~~bash
xcodebuild test -project FonosApp.xcodeproj -scheme FonosApp -destination 'platform=iOS Simulator,name=iPhone 16e' -only-testing:FonosAppTests/WhisperPromptPolicyTests 2>&1 | tail -30
~~~

Expected: 4 tests pass.

- [ ] **Step 5: Commit**

~~~bash
git add FonosApp/Services/WhisperPromptPolicy.swift FonosAppTests/OnDeviceVocabularyTests.swift FonosApp.xcodeproj/project.pbxproj
git commit -m "Choose which names fit in the Whisper prompt

WhisperKit cuts a long prompt from the front, where the hardest names are. This keeps the front and shortens the prompt for long audio.

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
~~~

---

### Task 4: Give on-device Whisper the prompt

The engine needs a real Core ML model, so this task has no unit test. The build checks it here and Task 5 checks it on the iPhone.

**Files:**
- Create: `Vendor/Dictus/Sources/DictusModels/Facade/PromptEndGuard.swift`
- Modify: `Vendor/Dictus/Sources/DictusModels/Vendored/SpeechModelProtocol.swift` (class `WhisperKitEngine`)
- Modify: `Vendor/Dictus/Sources/DictusModels/Facade/OnDeviceModels.swift`
- Modify: `Vendor/Dictus/VENDORED.md`
- Modify: `FonosApp/Services/OnDeviceSTT.swift`

- [ ] **Step 1: Create `Vendor/Dictus/Sources/DictusModels/Facade/PromptEndGuard.swift`**

~~~swift
import CoreML
import WhisperKit

/// Stops WhisperKit 0.18.0 from ending a transcription inside its own prompt.
///
/// Its decode loop stops when the model predicts end-of-text, even at a prompt
/// position whose prediction is thrown away, and the result is empty text
/// (Argmax #372, fixed upstream after 0.18.0). While the prompt is being read
/// the last token is still the final prompt token, so end-of-text is banned
/// exactly until the first real token. Runs without a prompt are untouched.
final class PromptEndGuard: LogitsFiltering {
    private let specialTokens: SpecialTokens

    init(specialTokens: SpecialTokens) {
        self.specialTokens = specialTokens
    }

    func filterLogits(_ logits: MLMultiArray, withTokens tokens: [Int]) -> MLMultiArray {
        guard tokens.first == specialTokens.startOfPreviousToken,
              let last = tokens.last,
              last == specialTokens.noTimestampsToken || last == specialTokens.timeTokenBegin
        else { return logits }
        logits[[0, 0, specialTokens.endToken as NSNumber]] = NSNumber(value: -Float.infinity)
        return logits
    }
}
~~~

- [ ] **Step 2: Install the guard in `WhisperKitEngine.prepare`**

In `Vendor/Dictus/Sources/DictusModels/Vendored/SpeechModelProtocol.swift`:

Replace:

~~~swift
        let kit = try await WhisperKit(config)
        self.whisperKit = kit
~~~

with:

~~~swift
        let kit = try await WhisperKit(config)
        // Fonos: lets `transcribe` pass a prompt without getting empty text back.
        if let tokenizer = kit.tokenizer {
            kit.textDecoder.logitsFilters = [PromptEndGuard(specialTokens: tokenizer.specialTokens)]
        }
        self.whisperKit = kit
~~~

- [ ] **Step 3: Accept a prompt in `WhisperKitEngine`**

Same file. Replace:

~~~swift
    func transcribe(audioSamples: [Float], language: String?) async throws -> SpeechTranscription {
        guard let whisperKit else {
~~~

with:

~~~swift
    func transcribe(audioSamples: [Float], language: String?) async throws -> SpeechTranscription {
        try await transcribe(audioSamples: audioSamples, language: language, prompt: nil)
    }

    /// Fonos: `prompt` turns the model's text encoder into the initial prompt tokens.
    func transcribe(
        audioSamples: [Float],
        language: String?,
        prompt: OnDevicePromptBuilder?
    ) async throws -> SpeechTranscription {
        guard let whisperKit else {
~~~

Replace:

~~~swift
        let options = DecodingOptions(
            task: .transcribe,
            language: language,
            temperature: 0.0,
            usePrefillPrompt: true,
            usePrefillCache: true,
            detectLanguage: language == nil,
            skipSpecialTokens: true,
            chunkingStrategy: .vad
        )
~~~

with:

~~~swift
        var options = DecodingOptions(
            task: .transcribe,
            language: language,
            temperature: 0.0,
            usePrefillPrompt: true,
            usePrefillCache: true,
            detectLanguage: language == nil,
            skipSpecialTokens: true,
            chunkingStrategy: .vad
        )
        if let prompt, let tokenizer = whisperKit.tokenizer {
            let tokens = prompt { text in
                tokenizer.encode(text: text).filter { $0 < tokenizer.specialTokens.specialTokenBegin }
            }
            if let tokens {
                options.promptTokens = tokens
                // This check reads the first prediction, which belongs to the prompt here.
                options.firstTokenLogProbThreshold = nil
            }
        }
~~~

The long comment above `let options` stays. `runWarmInference` has its own `let options` and does not change.

- [ ] **Step 4: Pass the prompt through the facade**

In `Vendor/Dictus/Sources/DictusModels/Facade/OnDeviceModels.swift`:

Replace:

~~~swift
public enum OnDeviceModelsError: LocalizedError, Equatable {
~~~

with:

~~~swift
/// Builds Whisper's initial prompt. It receives the loaded model's text encoder
/// and returns the prompt tokens, or nil for no prompt.
public typealias OnDevicePromptBuilder = @Sendable (_ encode: (String) -> [Int]) -> [Int]?

public enum OnDeviceModelsError: LocalizedError, Equatable {
~~~

Replace:

~~~swift
    /// or nil for auto-detect (Parakeet always auto-detects).
    public func transcribe(samples: [Float], modelID: String, language: String?) async throws -> OnDeviceTranscription {
~~~

with:

~~~swift
    /// or nil for auto-detect (Parakeet always auto-detects). Only the WhisperKit
    /// models take a `prompt`; the other engines ignore it.
    public func transcribe(
        samples: [Float],
        modelID: String,
        language: String?,
        prompt: OnDevicePromptBuilder? = nil
    ) async throws -> OnDeviceTranscription {
~~~

Replace:

~~~swift
        let result = try await engine.transcribe(audioSamples: samples, language: language)
~~~

with:

~~~swift
        let result: SpeechTranscription
        if let whisper = engine as? WhisperKitEngine {
            result = try await whisper.transcribe(audioSamples: samples, language: language, prompt: prompt)
        } else {
            result = try await engine.transcribe(audioSamples: samples, language: language)
        }
~~~

- [ ] **Step 5: List the changes in `Vendor/Dictus/VENDORED.md`**

Add after item 6:

~~~markdown
7. `Vendored/SpeechModelProtocol.swift`: `WhisperKitEngine` installs `PromptEndGuard` in `prepare` and has a
   `transcribe` that takes a prompt (both marked `Fonos:`).
8. `Facade/PromptEndGuard.swift`: Fonos-written filter for Argmax #372. Remove it with the first WhisperKit
   release that includes the fix.
~~~

and in "Updating", change `re-apply changes 1–2` to `re-apply changes 1–2 and 7`.

- [ ] **Step 6: Build the prompt in `OnDeviceSTT`**

In `FonosApp/Services/OnDeviceSTT.swift`:

Replace:

~~~swift
/// Vocabulary and prompt hints are not passed on: Parakeet takes none, and
/// WhisperKit's `promptTokens` is reported to return empty text (Argmax #372).
~~~

with:

~~~swift
/// The WhisperKit models get the vocabulary and the mode's hint as their initial
/// prompt. Parakeet and Nemotron take none and ignore it.
~~~

Replace:

~~~swift
    func transcribe(audioData: Data, language: String?) async throws -> String {
        let samples = try OnDeviceAudio.samples(fromWAV: audioData)
~~~

with:

~~~swift
    func transcribe(audioData: Data, language: String?) async throws -> String {
        try await transcribe(audioData: audioData, language: language, vocabulary: [], promptHint: "")
    }

    func transcribe(
        audioData: Data,
        language: String?,
        vocabulary: [String],
        promptHint: String
    ) async throws -> String {
        let samples = try OnDeviceAudio.samples(fromWAV: audioData)
        let budget = WhisperPromptPolicy.tokenBudget(
            audioSeconds: Double(samples.count) / OnDeviceAudio.sampleRate
        )
        let prompt: OnDevicePromptBuilder = { encode in
            WhisperPromptPolicy.promptTokens(
                base: promptHint, names: vocabulary, budget: budget, encode: encode
            )
        }
~~~

Replace:

~~~swift
            try await OnDeviceModels.shared.transcribe(samples: samples, modelID: modelID, language: code)
~~~

with:

~~~swift
            try await OnDeviceModels.shared.transcribe(
                samples: samples, modelID: modelID, language: code, prompt: prompt
            )
~~~

- [ ] **Step 7: Build, then run the on-device suites**

~~~bash
xcodebuild build -project FonosApp.xcodeproj -scheme FonosApp -destination 'generic/platform=iOS Simulator' ARCHS=arm64 CODE_SIGNING_ALLOWED=NO 2>&1 | tail -5
xcodebuild test -project FonosApp.xcodeproj -scheme FonosApp -destination 'platform=iOS Simulator,name=iPhone 16e' -only-testing:FonosAppTests/OnDeviceSTTTests 2>&1 | tail -30
~~~

Expected: `** BUILD SUCCEEDED **`, then the suite passes.

- [ ] **Step 8: Commit**

~~~bash
git add Vendor/Dictus/Sources/DictusModels Vendor/Dictus/VENDORED.md FonosApp/Services/OnDeviceSTT.swift
git commit -m "Prompt on-device Whisper with the vocabulary

The vocabulary was held back because WhisperKit 0.18.0 can return empty text with a prompt. A logits filter now prevents that.

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
~~~

---

### Task 5: Full check, deploy and iPhone test

- [ ] **Step 1: Run the whole test suite**

~~~bash
xcodebuild test -project FonosApp.xcodeproj -scheme FonosApp -destination 'platform=iOS Simulator,name=iPhone 16e' 2>&1 | tail -30
~~~

Expected: `** TEST SUCCEEDED **`. Fix any failure before going on.

- [ ] **Step 2: Deploy**

Run the `deploy-ios` skill (standing permission in `CLAUDE.local.md`; only from `main`, with a clean tree and passing tests).

- [ ] **Step 3: Ask the user to check on the iPhone**

1. Settings, Vocab, Words Server: press **Save & Sync**. It should report a word count, not "The server answered 404."
2. With Whisper Medium selected, dictate a short sentence with three project names. They should be spelled as in `~/c`.
3. Dictate naturally for more than 20 seconds, with two project names. The text must be complete.
4. Record two seconds of silence. The result should be "no speech", not a list of project names.
5. Settings, On-device models, "Last run": note the time for steps 2 and 3.

- [ ] **Step 4: Report the times**

Compare them with a run whose "My projects" book is disabled. If the wait is too long, the change to propose is `shortAudioTokens = 56` in `WhisperPromptPolicy`, which adds about half as much time. Let the user decide.
