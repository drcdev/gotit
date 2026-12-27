import Foundation
import FoundationModels

/// Finds tasks with the language model that Apple Intelligence keeps on the device.
///
/// Each passage gets a session of its own, so that nothing from one stretch of
/// the transcript colours the reading of the next, and the model's limited
/// memory is never filled by a long transcription.
nonisolated struct FoundationModelExtractor: TaskExtractor {
    func readiness() -> ExtractorReadiness {
        switch SystemLanguageModel.default.availability {
        case .available:
            .ready
        case .unavailable(.deviceNotEligible):
            .unsupported("This device doesn't support Apple Intelligence.")
        case .unavailable(.appleIntelligenceNotEnabled):
            .notReady("Apple Intelligence is turned off in Settings.")
        case .unavailable(.modelNotReady):
            .notReady("The language model is still downloading.")
        case .unavailable:
            .notReady("The language model isn't available right now.")
        }
    }

    func spot(_ request: ExtractionRequest) async throws -> [SpottedItem] {
        let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: Self.instructions)
        do {
            let response = try await session.respond(
                to: Self.prompt(for: request),
                generating: Spotted.self,
                // Greedy sampling gives the same answer for the same passage. The token limit only stops a runaway answer.
                options: GenerationOptions(samplingMode: .greedy, maximumResponseTokens: 1500)
            )
            let items = response.content.items
            // A full list may have been cut short, with tasks left unlisted. A shorter passage gets a whole one.
            guard items.count < Spotted.mostItems else { throw ExtractionError.tooLong }
            return items.map(\.item)
        } catch let error as LanguageModelError {
            switch error {
            case .rateLimited(let limit):
                throw ExtractionError.busy(retryAfter: limit.resetDate)
            case .timeout:
                throw ExtractionError.timedOut
            case .contextSizeExceeded:
                throw ExtractionError.tooLong
            default:
                // The safety filter objected, the model refused, or it cannot read this language.
                throw ExtractionError.rejected(error.localizedDescription)
            }
        } catch is LanguageModelSession.Error {
            throw ExtractionError.busy(retryAfter: nil)
        } catch is SystemLanguageModel.Error {
            // The model's files went away, for example while the system updates them.
            throw ExtractionError.busy(retryAfter: nil)
        } catch let error as GeneratedContent.ParsingError {
            throw ExtractionError.rejected(error.localizedDescription)
        }
    }

    static func prompt(for request: ExtractionRequest) -> String {
        var parts: [String] = []
        if !request.knownTitles.isEmpty {
            let list = request.knownTitles.map { "- \($0)" }.joined(separator: "\n")
            parts.append("Already on the list, so do not list these again:\n\(list)")
        }
        if !request.context.isEmpty {
            parts.append(
                "Said just before the passage, only to help you understand it. "
                    + "Do not list anything from here: \(request.context)"
            )
        }
        parts.append("Passage: \(request.passage)")
        return parts.joined(separator: "\n\n")
    }

    /// What the model is told, with one worked example. The example does more for accuracy than the rules do.
    static var instructions: Instructions {
        Instructions {
            """
            You read a passage from a live speech-to-text transcript and pick out what people need to do.

            List each thing that sounds like something to do, and say what kind it is. \
            Be honest about the kind: things that already happened are alreadyDone, and wishes, maybes and \
            hypotheticals that nobody decided on are idea. A reply that only agrees to a request is notATask, \
            and so is small talk.

            The transcript has no speaker labels and may contain recognition mistakes. \
            Copy date words exactly as they were said; do not work out the date. \
            Each item only gets the date words that belong to it. \
            Never invent a person or a date that the passage does not mention.

            Example passage: Sam, can you send the invoice to Acme by Friday? Sure, I'll get on it. \
            And I'll book the room next Tuesday. Priya is going to start on the redesign in January. \
            I already emailed the client. It would be nice to redo the website someday. \
            Did you catch the match last night? Okay, sounds good, thanks everyone.
            Example result:
            """
            Spotted(items: [
                Spotted.Item(
                    quote: "Sam, can you send the invoice to Acme by Friday?", kind: .request, assignee: "Sam",
                    title: "Send the invoice to Acme", dueWords: "by Friday", startWords: ""
                ),
                Spotted.Item(
                    quote: "Sure, I'll get on it.", kind: .notATask, assignee: "",
                    title: "", dueWords: "", startWords: ""
                ),
                Spotted.Item(
                    quote: "I'll book the room next Tuesday.", kind: .commitment, assignee: "Me",
                    title: "Book the room", dueWords: "next Tuesday", startWords: ""
                ),
                Spotted.Item(
                    quote: "Priya is going to start on the redesign in January.", kind: .commitment, assignee: "Priya",
                    title: "Start on the redesign", dueWords: "", startWords: "in January"
                ),
                Spotted.Item(
                    quote: "I already emailed the client.", kind: .alreadyDone, assignee: "Me",
                    title: "Email the client", dueWords: "", startWords: ""
                ),
                Spotted.Item(
                    quote: "It would be nice to redo the website someday.", kind: .idea, assignee: "",
                    title: "Redo the website", dueWords: "", startWords: ""
                ),
                Spotted.Item(
                    quote: "Did you catch the match last night?", kind: .notATask, assignee: "",
                    title: "", dueWords: "", startWords: ""
                ),
                Spotted.Item(
                    quote: "Okay, sounds good, thanks everyone.", kind: .notATask, assignee: "",
                    title: "", dueWords: "", startWords: ""
                ),
            ])
        }
    }
}

/// The shape the model's answer is held to. The model writes the properties in the order they are declared,
/// so the quote comes first and everything after it is about words the model has just copied out.
@Generable
nonisolated struct Spotted {
    /// The most entries the model may list. An answer this long may have been cut off.
    static let mostItems = 16

    @Guide(
        description: "One entry for each thing in the passage that sounds like something to do. Empty when there are none.",
        .maximumCount(16)
    )
    var items: [Item]

    @Generable
    nonisolated struct Item {
        @Guide(description: "The sentence or clause from the passage that states it, copied exactly.")
        var quote: String
        @Guide(description: """
            commitment: someone says they will do it. request: someone is asked or told to do it. \
            need: it must be done but nobody took it. alreadyDone: it already happened. \
            idea: a wish, a maybe, a hypothetical, or undecided. notATask: small talk, agreement or a description.
            """)
        var kind: Kind
        @Guide(description: """
            Who will do it: the person's name, or "Me" when the speaker takes it on \
            ("I'll", "I need to", "remind me to"). Empty when nobody is named.
            """)
        var assignee: String
        @Guide(description: "A short instruction that starts with a verb, such as \"Send the budget to finance\".")
        var title: String
        @Guide(description: """
            The words that say when it is due or when it will be done, copied exactly, \
            such as "by Friday" or "on March 12th". Empty if nothing says.
            """)
        var dueWords: String
        @Guide(description: """
            The words that say when work begins, copied exactly, such as "starting next Monday". Empty if nothing says.
            """)
        var startWords: String

        var item: SpottedItem {
            SpottedItem(
                quote: quote,
                kind: SpottedItem.Kind(rawValue: kind.rawValue) ?? .notATask,
                assignee: assignee,
                title: title,
                dueWords: dueWords,
                startWords: startWords
            )
        }
    }

    @Generable
    nonisolated enum Kind: String {
        case commitment
        case request
        case need
        case alreadyDone
        case idea
        case notATask
    }
}
