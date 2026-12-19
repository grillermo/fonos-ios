import Foundation

/// Immutable vocabulary resolved while a canonical VoiceWorkflow plan is
/// compiled. Book order is significant: global books precede scoped books,
/// and deterministic rules run in that order.
struct VoiceWorkflowVocabulary: Equatable, Sendable {
    let effectiveBooks: [VocabBook]
    let terms: [String]

    init(effectiveBooks: [VocabBook]) {
        self.effectiveBooks = effectiveBooks
        self.terms = VocabApplier.collectTerms(effectiveBooks)
    }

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

    var glossary: String? {
        VocabApplier.buildGlossaryBlock(terms: terms)
    }
}
