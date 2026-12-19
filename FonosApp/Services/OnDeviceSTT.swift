import DictusModels
import Foundation

/// Speech-to-text on the phone, through the vendored Dictus engines (WhisperKit,
/// Parakeet, Nemotron). The profile's `modelID` is a Dictus catalogue identifier.
///
/// The WhisperKit models get the vocabulary and the mode's hint as their initial
/// prompt. Parakeet and Nemotron take none and ignore it.
struct OnDeviceSTT: STTProvider {
    static let provider = "ondevice"

    let modelID: String
    var watch: TerminationWatch = .shared
    var runLog: OnDeviceRunLog = .shared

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
        let code = STTLanguageCode.normalized(language)
        let modelID = modelID
        watch.resetPeak()
        let loadMilliseconds = try await watch.during(.loading, modelID: modelID) {
            try await OnDeviceModels.shared.load(modelID)
        }
        let result = try await watch.during(.transcribing, modelID: modelID) {
            try await OnDeviceModels.shared.transcribe(
                samples: samples, modelID: modelID, language: code, prompt: prompt
            )
        }
        runLog.append(OnDeviceRun(
            modelID: modelID,
            finishedAt: Date(),
            audioSeconds: result.audioSeconds,
            loadMilliseconds: loadMilliseconds,
            transcribeMilliseconds: result.transcribeMilliseconds,
            peakFootprintMB: watch.currentBreadcrumb.peakFootprintMB,
            characters: result.text.count
        ))
        let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw STTError.noTranscript }
        return text
    }
}

extension ModelProfile {
    /// The profile that selects one on-device model as an STT engine.
    static func onDevice(modelID: String, displayName: String) -> ModelProfile {
        ModelProfile(
            id: "\(OnDeviceSTT.provider)-\(modelID)",
            name: "On-device · \(displayName)",
            provider: OnDeviceSTT.provider,
            modelID: modelID,
            capabilities: ["stt"]
        )
    }
}
