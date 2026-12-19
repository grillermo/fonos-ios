import CoreML
import WhisperKit

/// Stops WhisperKit 0.18.0 from ending a transcription inside its own prompt.
///
/// Its decode loop stops when the model predicts end-of-text, even at a prompt
/// position whose prediction is thrown away, and the result is empty text
/// (Argmax #372, fixed upstream after 0.18.0). While the prompt is being read,
/// and again at the first output position, the last token is still the final
/// prefill token; the filter cannot tell those apart, so it bans end-of-text in
/// both. A prompted window therefore always emits at least one token. Runs
/// without a prompt are untouched.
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
