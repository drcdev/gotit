import Foundation
import Testing
@testable import GotIt

struct TaskVettingTests {
    private let passage = """
        Sarah, can you chase legal and get that back by Friday? Yeah, I can do that. \
        I'll put together the launch email tomorrow morning. Someone needs to update the FAQ. \
        I already sent the contract. It would be nice to go to Portugal someday. \
        The deadline is the thirty-first, so Kim, please submit your proposal before then.
        """

    private func vet(_ items: SpottedItem...) -> [FoundTask] {
        TaskVetting.tasks(from: items, in: passage)
    }

    @Test func keepsWhatSomeoneHasToDo() {
        let tasks = vet(
            SpottedItem(quote: "Sarah, can you chase legal and get that back by Friday?", kind: .request,
                        assignee: "Sarah", title: "chase legal for the sign-off.", dueWords: "by Friday"),
            SpottedItem(quote: "I'll put together the launch email tomorrow morning.", kind: .commitment,
                        assignee: "Me", title: "Put together the launch email", dueWords: "tomorrow morning"),
            SpottedItem(quote: "Someone needs to update the FAQ.", kind: .need, assignee: "someone", title: "Update the FAQ")
        )
        #expect(tasks == [
            FoundTask(title: "Chase legal for the sign-off", assignee: "Sarah", dueWords: "by Friday",
                      quote: "Sarah, can you chase legal and get that back by Friday?"),
            FoundTask(title: "Put together the launch email", assignee: "Me", dueWords: "tomorrow morning",
                      quote: "I'll put together the launch email tomorrow morning."),
            FoundTask(title: "Update the FAQ", quote: "Someone needs to update the FAQ."),
        ])
    }

    @Test func dropsWhatIsDoneOrOnlyAnIdea() {
        #expect(vet(
            SpottedItem(quote: "I already sent the contract.", kind: .alreadyDone, assignee: "Me", title: "Send the contract"),
            SpottedItem(quote: "It would be nice to go to Portugal someday.", kind: .idea, title: "Go to Portugal"),
            SpottedItem(quote: "Yeah, I can do that.", kind: .notATask, title: "")
        ).isEmpty)
    }

    @Test func dropsAnItemWhoseQuoteWasNotSaid() {
        #expect(vet(
            SpottedItem(quote: "Dave should book the flights to Berlin.", kind: .request, assignee: "Dave", title: "Book flights"),
            SpottedItem(quote: "", kind: .request, title: "Do something"),
            SpottedItem(quote: "Someone needs to update the FAQ.", kind: .need, title: "  ")
        ).isEmpty)
    }

    @Test func allowsAQuoteThatWasTidiedALittle() {
        // The model dropped "and get that back" and changed the punctuation.
        let tasks = vet(SpottedItem(
            quote: "Sarah can you chase legal by Friday", kind: .request, assignee: "Sarah", title: "Chase legal"
        ))
        #expect(tasks.map(\.title) == ["Chase legal"])
    }

    @Test func aQuoteMadeOfWordsFromAllOverThePassageWasNotSaid() {
        // Every word of the quote is in the passage somewhere. The sentence is not.
        let tasks = vet(SpottedItem(
            quote: "Someone needs to chase the contract by Friday", kind: .need, title: "Chase the contract"
        ))
        #expect(tasks.isEmpty)
    }

    @Test func dropsAPersonOrADateNobodyMentioned() {
        let tasks = vet(SpottedItem(
            quote: "Someone needs to update the FAQ.", kind: .need, assignee: "Jordan",
            title: "Update the FAQ", dueWords: "next Tuesday", startWords: "on the 20th"
        ))
        #expect(tasks == [FoundTask(title: "Update the FAQ", quote: "Someone needs to update the FAQ.")])
    }

    @Test func keepsDateWordsFromTheSentenceBefore() {
        let tasks = vet(SpottedItem(
            quote: "Kim, please submit your proposal before then.", kind: .request, assignee: "Kim",
            title: "Submit the proposal", dueWords: "the thirty-first"
        ))
        #expect(tasks.first?.dueWords == "the thirty-first")
    }

    @Test func readsTheSpeakerAsMeAndNobodyInParticularAsNobody() {
        func assignee(_ raw: String) -> String? {
            vet(SpottedItem(quote: "Someone needs to update the FAQ.", kind: .need, assignee: raw, title: "Update the FAQ"))
                .first?.assignee
        }
        #expect(assignee("me") == "Me")
        #expect(assignee("I") == "Me")
        #expect(assignee("Myself") == "Me")
        #expect(assignee("somebody") == "")
        #expect(assignee("the team") == "")
        #expect(assignee("We") == "")
        #expect(assignee(" sarah ") == "sarah")
    }

    @Test func aPersonNamedJustBeforeThePassageCounts() {
        let tasks = TaskVetting.tasks(
            from: [SpottedItem(quote: "Can you send it by Friday?", kind: .request, assignee: "Priya", title: "Send it")],
            in: "Can you send it by Friday? Sure.",
            context: "Priya has the final numbers."
        )
        #expect(tasks.first?.assignee == "Priya")
    }

    @Test func usesTheSameWordsForStartAndDueOnlyOnce() {
        let tasks = vet(SpottedItem(
            quote: "I'll put together the launch email tomorrow morning.", kind: .commitment, assignee: "Me",
            title: "Put together the launch email", dueWords: "tomorrow morning", startWords: "tomorrow morning"
        ))
        #expect(tasks.first?.dueWords == "tomorrow morning")
        #expect(tasks.first?.startWords == "")
    }

    @Test func wordsFiledAsAStartAreADueDateUnlessSomeoneSpokeOfStarting() {
        let passage = "I'll order the tablets today. Priya will start on the schema next Monday. Tom begins in June."
        let tasks = TaskVetting.tasks(from: [
            SpottedItem(quote: "I'll order the tablets today.", kind: .commitment, assignee: "Me",
                        title: "Order the tablets", startWords: "today"),
            SpottedItem(quote: "Priya will start on the schema next Monday.", kind: .commitment, assignee: "Priya",
                        title: "Start on the schema", startWords: "next Monday"),
            SpottedItem(quote: "Tom begins in June.", kind: .commitment, assignee: "Tom",
                        title: "Begin", dueWords: "in June", startWords: "June"),
        ], in: passage)

        #expect(tasks.map(\.dueWords) == ["today", "", "in June"])
        #expect(tasks.map(\.startWords) == ["", "next Monday", "June"])
    }

    @Test func listsTheSameTaskOnce() {
        let tasks = vet(
            SpottedItem(quote: "Someone needs to update the FAQ.", kind: .need, title: "Update the FAQ"),
            SpottedItem(quote: "Someone needs to update the FAQ.", kind: .request, title: "Update FAQ")
        )
        #expect(tasks.count == 1)
    }

    // MARK: Titles

    @Test(arguments: [
        ("Chase legal on the pricing sign-off", "Chase legal for pricing sign-off"),
        ("Update the FAQ", "update FAQ."),
        ("Call the dentist", "Call the dentist to reschedule the appointment"),
        ("Put together the launch email draft", "Put together launch email"),
        ("Send the report", "Send the weekly report"),
    ])
    func titlesThatMeanTheSame(first: String, second: String) {
        #expect(TaskTitles.match(first, second))
        #expect(TaskTitles.match(second, first))
    }

    @Test(arguments: [
        ("Send the report to John", "Send the report to finance"),
        ("Book the room", "Book the flights"),
        ("Email Sarah the deck", "Email Sarah the contract"),
        ("Call Raj", "Email Raj"),
        ("Update the FAQ", ""),
        // A fuller title that names someone or something new is a different task.
        ("Send the invoice", "Send the invoice to Globex"),
        ("Email the team", "Email the team about Acme"),
    ])
    func titlesThatDoNot(first: String, second: String) {
        #expect(!TaskTitles.match(first, second))
    }
}
