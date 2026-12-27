#if DEBUG
import Foundation

/// Stands in for the language model in previews and UI tests.
/// It finds the one task that `ScriptedEngine` says, every time it is said.
nonisolated struct ScriptedExtractor: TaskExtractor {
    func readiness() -> ExtractorReadiness { .ready }

    func spot(_ request: ExtractionRequest) async throws -> [SpottedItem] {
        guard request.passage.contains(ScriptedEngine.taskSentence) else { return [] }
        return [SpottedItem(
            quote: ScriptedEngine.taskSentence,
            kind: .commitment,
            assignee: "Me",
            title: "Send the report to Dana",
            dueWords: "by Friday"
        )]
    }
}
#endif
