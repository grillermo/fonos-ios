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
