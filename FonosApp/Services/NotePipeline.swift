import Foundation

/// The voice workflow every note recording runs: microphone, transcription,
/// back to the caller. Notes have no AI step; the transcription uses the
/// default speech-to-text profile and the global vocabulary, and executes on
/// the same schema/compiler/engine as Dictate and the keyboard.
enum NotePipeline {

    static let workflowID = "note"

    struct WorkflowRecipe: Equatable, Sendable {
        let definition: WorkflowDefinition
        let catalog: WorkflowCatalog
    }

    static func workflowRecipe() -> WorkflowRecipe {
        let sourceID = "\(workflowID).source"
        let sttID = "\(workflowID).stt"
        let outputID = "\(workflowID).output"

        let widgets: [WorkflowWidget] = [
            WorkflowWidget(
                id: sourceID,
                role: .source,
                typeTag: "microphone",
                name: "Note microphone",
                props: .object(["capture": .string("toggle")])
            ),
            WorkflowWidget(
                id: sttID,
                role: .processor,
                typeTag: "stt",
                name: "Note transcription",
                props: .object([
                    "model_profile": .string(""),
                    "stt_prompt": .string(""),
                    "vocab_books": .array([]),
                    "temperature": .number(0),
                    "language": .string("auto")
                ])
            ),
            WorkflowWidget(
                id: outputID,
                role: .output,
                typeTag: "return_to_caller",
                name: "Save note"
            )
        ]
        let definition = WorkflowDefinition(
            id: workflowID,
            name: "Notes",
            icon: "note.text",
            source: sourceID,
            processors: [sttID],
            outputs: [outputID]
        )
        return WorkflowRecipe(
            definition: definition,
            catalog: WorkflowCatalog(widgets: widgets, workflows: [definition])
        )
    }
}
