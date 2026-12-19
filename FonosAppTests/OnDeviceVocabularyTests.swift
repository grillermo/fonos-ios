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
        for text in ["yo subí ayer", "ventas, libres", "la mima de la casa", "desolar el campo", "ventas libros", ""] {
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

    @Test("the words server's names lead the vocabulary, whatever the mount order")
    func wordsBookLeads() {
        let other = VocabBook(id: "other", name: "Other", terms: ["zeta"])
        let words = VocabBook(
            id: VocabStore.wordsBookID, name: "My projects", terms: ["yosubee", "daisolar"]
        )
        let vocabulary = VoiceWorkflowVocabulary(effectiveBooks: [other, words])
        #expect(vocabulary.terms == ["yosubee", "daisolar", "zeta"])
    }
}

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
