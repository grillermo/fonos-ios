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
}
