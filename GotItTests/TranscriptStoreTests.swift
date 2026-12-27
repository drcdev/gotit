import Foundation
import Testing
@testable import GotIt

struct TranscriptStoreTests {
    private let store = TranscriptStore.temporary()

    @Test func anEmptyStoreHasNoTranscripts() throws {
        #expect(try store.all().isEmpty)
    }

    @Test func writesOnlyWhatIsNewAndEndsUpWithTheWholeTranscript() throws {
        let file = try store.createFile()
        var writer = TranscriptFileWriter(url: file)
        var transcript = Transcript()
        let long = String(repeating: "word ", count: 120) + "end."

        let steps: [(inout Transcript) -> Void] = [
            { $0.apply(.init(finalized: "Hello there.", volatile: "how")) },
            { $0.apply(.init(volatile: "how are")) },
            { $0.apply(.init(finalized: "How are you — fine?")) },
            { $0.apply(.init(finalized: long)) },
            { $0.apply(.init(finalized: "A new paragraph.")) },
            { $0.addNote("[A gap]") },
            { $0.startNewParagraph() },
            { $0.apply(.init(finalized: "Après la pause.", volatile: "unsettled")) },
            { $0.commitVolatile() },
        ]
        for step in steps {
            step(&transcript)
            try writer.save(transcript)
            let settled = transcript.paragraphs.map(\.text).joined(separator: "\n\n")
            #expect(try String(contentsOf: file, encoding: .utf8) == settled)
        }
        #expect(transcript.paragraphs.count == 4, "the steps cover growing a paragraph and starting new ones")
        #expect(try String(contentsOf: file, encoding: .utf8) == transcript.plainText)
    }

    @Test func listsNewestFirstWithTheOpeningWords() throws {
        let older = try store.createFile(started: Date(timeIntervalSince1970: 1_000_000))
        let newer = try store.createFile(started: Date(timeIntervalSince1970: 2_000_000))
        try Data("The older one.\n\nSecond paragraph.".utf8).write(to: older)
        try Data(String(repeating: "né ", count: 400).utf8).write(to: newer)
        // Files that are not transcripts are left out.
        try Data().write(to: store.directory.appending(path: "notes.json"))

        let saved = try store.all()

        #expect(saved.map(\.url.lastPathComponent) == [newer.lastPathComponent, older.lastPathComponent])
        #expect(saved.map(\.started) == [Date(timeIntervalSince1970: 2_000_000), Date(timeIntervalSince1970: 1_000_000)])
        #expect(saved[1].preview == "The older one. Second paragraph.")
        #expect(saved[0].preview.count == 140)
        #expect(saved[0].preview.hasPrefix("né né né"))
        #expect(!saved[0].preview.contains("\u{FFFD}"))
    }

    @Test func transcriptsStartedInTheSameSecondGetDifferentFiles() throws {
        let moment = Date(timeIntervalSince1970: 1_000_000)
        let first = try store.createFile(started: moment)
        let second = try store.createFile(started: moment)

        #expect(first != second)
        #expect(try store.all().count == 2)
    }

    @Test func deletingRemovesTheFile() throws {
        let file = try store.createFile()
        try Data("Going.".utf8).write(to: file)
        let saved = try #require(try store.all().first)
        #expect(try store.text(of: saved) == "Going.")

        try store.delete(saved)

        #expect(try store.all().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }
}
