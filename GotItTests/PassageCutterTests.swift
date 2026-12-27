import Foundation
import Testing
@testable import GotIt

struct PassageCutterTests {
    /// The passage that would be cut from `text`, and what is left.
    private func cut(_ text: String, limit: Int, complete: Bool = false) -> (passage: String, rest: String) {
        let bytes = Array(text.utf8)
        let count = PassageCutter.cut(bytes, limit: limit, complete: complete)
        return (String(decoding: bytes[..<count], as: UTF8.self), String(decoding: bytes[count...], as: UTF8.self))
    }

    @Test func takesEverythingWhenNoMoreIsComing() {
        #expect(cut("One. Two and a ha", limit: 100, complete: true).passage == "One. Two and a ha")
    }

    @Test func leavesAnUnfinishedSentenceForNextTime() {
        let (passage, rest) = cut("Call the dentist. Then pick up the", limit: 100)
        #expect(passage == "Call the dentist. ")
        #expect(rest == "Then pick up the")
    }

    @Test func waitsWhenThereIsNoWholeSentenceYet() {
        #expect(cut("Remind me to call the", limit: 100).passage.isEmpty)
        #expect(cut("", limit: 100, complete: true).passage.isEmpty)
        // The last sentence may not be finished: the recogniser can add to it.
        #expect(cut("Is that everything?", limit: 100).passage.isEmpty)
    }

    @Test func endsALongPassageAtTheLastSentenceThatFits() {
        let (passage, rest) = cut("First one. Second one! Third one? Fourth one.", limit: 30, complete: true)
        #expect(passage == "First one. Second one! ")
        #expect(rest == "Third one? Fourth one.")
    }

    @Test func aParagraphBreakEndsAPassageToo() {
        let (passage, rest) = cut("no full stop here\n\n[About 12 seconds of audio missed]\n\nand then", limit: 100)
        #expect(passage == "no full stop here\n\n[About 12 seconds of audio missed]\n\n")
        #expect(rest == "and then")
    }

    @Test func closingQuotesAndEllipsesEndSentences() {
        #expect(cut("She said \"go.\" Then we", limit: 100).passage == "She said \"go.\" ")
        #expect(cut("Well… Anyway we", limit: 100).passage == "Well… ")
        // A decimal point is not the end of a sentence.
        #expect(cut("It costs 3.50 and then", limit: 100).passage.isEmpty)
    }

    @Test func anAbbreviationDoesNotEndASentence() {
        #expect(cut("Send it to Dr. Patel by Friday. And then", limit: 100).passage == "Send it to Dr. Patel by Friday. ")
        #expect(cut("We meet at 3 p.m. tomorrow, okay? I will", limit: 100).passage == "We meet at 3 p.m. tomorrow, okay? ")
        #expect(cut("Send it to Dr. Patel by", limit: 100).passage.isEmpty)
    }

    @Test func curlyQuotesCloseASentenceToo() {
        #expect(cut("She said “go.” Then we", limit: 100).passage == "She said “go.” ")
    }

    @Test func cutsBetweenWordsWhenASentenceIsTooLong() {
        let (passage, rest) = cut("one two three four five six", limit: 15)
        #expect(passage == "one two three ")
        #expect(rest == "four five six")
    }

    @Test func neverCutsACharacterInHalf() {
        let text = String(repeating: "é", count: 20)
        let bytes = Array(text.utf8)
        for limit in 1..<bytes.count {
            let count = PassageCutter.cut(bytes, limit: limit, complete: true)
            #expect(count > 0)
            #expect(String(bytes: bytes[..<count], encoding: .utf8) != nil, "cut at \(limit) splits a character")
        }
    }

    @Test func everyByteEndsUpInExactlyOnePassage() {
        let text = "Elena, could you get quotes by next Wednesday? Sure. "
            + "Then " + String(repeating: "word ", count: 39) + "end.\n\nAprès la pause, Raj will fix it. Okay"
        var bytes = Array(text.utf8)
        var passages: [String] = []
        while !bytes.isEmpty {
            let count = PassageCutter.cut(bytes, limit: 60, complete: true)
            #expect(count > 0 && count <= 60)
            passages.append(String(decoding: bytes.prefix(count), as: UTF8.self))
            bytes.removeFirst(count)
        }
        #expect(passages.joined() == text)
        #expect(passages.first == "Elena, could you get quotes by next Wednesday? Sure. ")
    }

    @Test func countsWords() {
        #expect(PassageCutter.wordCount(Array("  Call  the\n\ndentist. ".utf8)) == 3)
        #expect(PassageCutter.wordCount(Array(" \n".utf8)) == 0)
    }

    // MARK: Reading the file

    @Test func readsFromTheBookmarkWithWhatCameBefore() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let text = "We need flights. And a hotel for eight. Elena, get quotes for that by Wednesday. Sure."
        try Data(text.utf8).write(to: file)
        let offset = text.range(of: "Elena")!.lowerBound.utf16Offset(in: text)

        let window = try TranscriptWindow.read(file, from: offset, limit: 1000, contextLimit: 30)
        #expect(window.fileSize == text.utf8.count)
        #expect(String(decoding: window.unread, as: UTF8.self) == "Elena, get quotes for that by Wednesday. Sure.")
        // Thirty bytes back lands mid-word, so the context starts at the next whole sentence.
        #expect(window.context == "And a hotel for eight.")

        let fromStart = try TranscriptWindow.read(file, from: offset, limit: 10, contextLimit: 1000)
        #expect(fromStart.context == "We need flights. And a hotel for eight.")
        #expect(fromStart.unread.count == 10)

        let atEnd = try TranscriptWindow.read(file, from: text.utf8.count, limit: 1000, contextLimit: 30)
        #expect(atEnd.unread.isEmpty)
        let pastEnd = try TranscriptWindow.read(file, from: 5000, limit: 1000, contextLimit: 30)
        #expect(pastEnd.unread.isEmpty && pastEnd.fileSize == text.utf8.count)
    }

    @Test func aMissingFileIsAnError() {
        let missing = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        #expect(throws: (any Error).self) {
            try TranscriptWindow.read(missing, from: 0, limit: 10, contextLimit: 10)
        }
    }
}
