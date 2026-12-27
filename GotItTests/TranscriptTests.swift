import Testing
@testable import GotIt

struct TranscriptTests {
    @Test func volatileTextIsReplacedNotAppended() {
        var transcript = Transcript()
        transcript.apply(.init(volatile: "I scream"))
        transcript.apply(.init(volatile: "Ice cream is"))

        #expect(transcript.paragraphs.isEmpty)
        #expect(transcript.volatileText == "Ice cream is")
        #expect(transcript.plainText == "Ice cream is")
    }

    @Test func finalizedTextSettlesAndKeepsTheRemainingGuess() {
        var transcript = Transcript()
        transcript.apply(.init(volatile: "Hello there how"))
        transcript.apply(.init(finalized: " Hello there. ", volatile: " how are"))

        #expect(transcript.paragraphs.map(\.text) == ["Hello there."])
        #expect(transcript.volatileText == "how are")
        #expect(transcript.volatileContinuesLastParagraph)
        #expect(transcript.plainText == "Hello there. how are")
    }

    @Test func finalizedPiecesJoinWithOneSpaceWhateverTheirOwnSpacing() {
        var transcript = Transcript()
        for piece in ["Well,", "  that works ", "\n— mostly."] {
            transcript.apply(.init(finalized: piece))
        }

        #expect(transcript.plainText == "Well, that works — mostly.")
    }

    @Test func longParagraphBreaksAtTheNextSentenceEnd() {
        var transcript = Transcript()
        let sentence = String(repeating: "word ", count: 30) + "end."
        while transcript.paragraphs.count < 2 {
            transcript.apply(.init(finalized: sentence))
        }

        let first = transcript.paragraphs[0].text
        #expect(first.utf8.count >= Transcript.softParagraphLimit)
        #expect(first.hasSuffix("end."))
        #expect(transcript.paragraphs.map(\.id) == [0, 1])
    }

    @Test func longParagraphWaitsForASentenceEndBeforeBreaking() {
        var transcript = Transcript()
        for _ in 0..<40 {
            transcript.apply(.init(finalized: "no punctuation here at all"))
        }

        #expect(transcript.paragraphs.count == 1)
    }

    @Test func startingANewParagraphSeparatesWhatFollows() {
        var transcript = Transcript()
        transcript.startNewParagraph()
        transcript.apply(.init(finalized: "Before the break."))
        transcript.startNewParagraph()
        transcript.apply(.init(volatile: "after"))

        #expect(!transcript.volatileContinuesLastParagraph)
        #expect(transcript.plainText == "Before the break.\n\nafter")

        transcript.apply(.init(finalized: "After the break."))
        transcript.apply(.init(finalized: "Still after."))
        #expect(transcript.paragraphs.map(\.text) == ["Before the break.", "After the break. Still after."])
    }

    @Test func committingKeepsTheUnsettledGuess() {
        var transcript = Transcript()
        transcript.apply(.init(finalized: "Settled.", volatile: "not yet settled"))
        transcript.commitVolatile()

        #expect(transcript.volatileText.isEmpty)
        #expect(transcript.plainText == "Settled. not yet settled")
    }

    @Test func emptyUpdatesAndClearLeaveNothingBehind() {
        var transcript = Transcript()
        transcript.apply(.init(finalized: "  ", volatile: "\n"))
        #expect(transcript.isEmpty)

        transcript.apply(.init(finalized: "Something.", volatile: "more"))
        transcript.clear()
        #expect(transcript.isEmpty)
        #expect(transcript == Transcript())
    }

    @Test func aNoteStandsApartFromWhatWasSaid() {
        var transcript = Transcript()
        transcript.apply(.init(finalized: "Before."))
        transcript.addNote("[A gap]")
        transcript.apply(.init(finalized: "After.", volatile: "and"))

        #expect(transcript.paragraphs.map(\.text) == ["Before.", "[A gap]", "After."])
        #expect(transcript.paragraphs.map(\.isNote) == [false, true, false])
        #expect(transcript.plainText == "Before.\n\n[A gap]\n\nAfter. and")
    }

    @Test func textComingAfterANoteDoesNotJoinIt() {
        var transcript = Transcript()
        transcript.addNote("[A gap]")
        #expect(!transcript.volatileContinuesLastParagraph)

        transcript.apply(.init(volatile: "hello"))
        #expect(transcript.plainText == "[A gap]\n\nhello")
    }
}
