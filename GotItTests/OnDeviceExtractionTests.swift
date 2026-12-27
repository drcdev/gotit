import Foundation
import FoundationModels
import SwiftData
import Synchronization
import Testing
@testable import GotIt

/// Runs the real language model, so these only run where Apple Intelligence is available and switched on.
/// What the model finds varies a little between versions of it, so the checks are on what matters:
/// the clear tasks are found with the right people and dates, and the chatter is left alone.
@Suite(
    .enabled(if: FoundationModelExtractor().readiness() == .ready, "The on-device language model isn't available here"),
    .timeLimit(.minutes(10)),
    .serialized
)
struct OnDeviceExtractionTests {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    /// Monday 2 March 2026, mid-afternoon.
    static let meetingDay = calendar.date(from: DateComponents(year: 2026, month: 3, day: 2, hour: 15))!

    static func day(_ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day))!
    }

    /// Not a check of the app: a record of what the system allows as things stand, for the test log.
    @Test func reportsWhatTheSystemAllows() async {
        let model = SystemLanguageModel.default
        print("MEASURE conditions: \(Conditions.summary)")
        print("MEASURE language model: \(model.variant.displayName), context \(model.contextSize) tokens")
        let start = ContinuousClock.now
        do {
            let session = LanguageModelSession(model: model, instructions: "Answer in one short sentence.")
            let response = try await session.respond(to: "What colour is a clear daytime sky?")
            print("MEASURE a plain request took \(ContinuousClock.now - start): \(response.content)")
        } catch {
            print("MEASURE a plain request failed after \(ContinuousClock.now - start): \(String(reflecting: error))")
        }
    }

    /// Also a record for the test log: everything the model lists for the meeting, before any of it is checked.
    @Test func showsWhatTheModelLists() async throws {
        try Conditions.requireAppInFront()
        var bytes = Array(MeetingSample.text.utf8)
        while !bytes.isEmpty {
            let count = PassageCutter.cut(bytes, limit: TaskExtractionCoordinator.Settings().passageLimit, complete: true)
            let passage = String(decoding: bytes.prefix(count), as: UTF8.self)
            bytes.removeFirst(count)
            let start = ContinuousClock.now
            let items = try await FoundationModelExtractor().spot(ExtractionRequest(passage: passage))
            print("MEASURE \(items.count) items from \(passage.utf8.count) bytes in \(ContinuousClock.now - start):")
            for item in items {
                print("MEASURE   \(item.kind.rawValue) | \(item.title) | who=\(item.assignee) | due=\(item.dueWords) "
                    + "| start=\(item.startWords) | “\(item.quote)”")
            }
        }
    }

    @Test func findsTheTasksInAMeeting() async throws {
        try Conditions.requireAppInFront()
        let tasks = try await Self.tasks(in: MeetingSample.text)
        Self.report(tasks, "from the written meeting")
        Self.check(tasks)
    }

    @Test func findsNothingInSmallTalk() async throws {
        try Conditions.requireAppInFront()
        let tasks = try await Self.tasks(in: """
            Did you see the game last night? I couldn't believe that last quarter. Anyway, the weather's supposed \
            to be awful this weekend. My sister went to Portugal last year and loved it. The food was amazing, \
            apparently. I had the best coffee of my life in Lisbon once.
            """)
        Self.report(tasks, "from small talk")
        #expect(tasks.isEmpty)
    }

    /// Speech recognition often runs two sentences into one, so one sentence can hold two tasks.
    @Test func findsBothTasksInOneSentence() async throws {
        try Conditions.requireAppInFront()
        let tasks = try await Self.tasks(in: """
            So, Kim, please submit your talk proposal before then, and remind me to call the venue tomorrow about \
            the power outlets. Dana is going to update the price list and Omar should send it to the resellers \
            by Thursday.
            """)
        Self.report(tasks, "from sentences with two tasks each")
        #expect(tasks.count == 4)
        #expect(tasks.first { $0.title.localizedCaseInsensitiveContains("proposal") }?.assignee == "Kim")
        let venue = tasks.first { $0.title.localizedCaseInsensitiveContains("venue") }
        #expect(venue?.assignee == Assignee.me)
        #expect(venue?.dueDate == Self.day(3, 3), "tomorrow")
        #expect(tasks.first { $0.title.localizedCaseInsensitiveContains("price list") }?.assignee == "Dana")
        let resellers = tasks.first { $0.title.localizedCaseInsensitiveContains("resellers") }
        #expect(resellers?.assignee == "Omar")
        #expect(resellers?.dueDate == Self.day(3, 5), "by Thursday")
    }

    // MARK: Running the real thing

    /// Reads `transcript` the way the app does: as a saved file, through the coordinator, with the real model.
    static func tasks(
        in transcript: String,
        settings: TaskExtractionCoordinator.Settings = .init()
    ) async throws -> [TaskItem] {
        let transcripts = TranscriptStore.temporary()
        let store = TaskStore.open(inMemoryOnly: true)
        let file = try transcripts.createFile()
        try Data(transcript.utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: meetingDay], ofItemAtPath: file.path)

        let coordinator = TaskExtractionCoordinator(
            live: NoLiveTranscript(),
            transcripts: transcripts,
            container: store.container,
            extractor: FoundationModelExtractor(),
            settings: settings,
            calendar: calendar
        )
        coordinator.start()

        let deadline = ContinuousClock.now + .seconds(300)
        var read = 0
        while read < transcript.utf8.count {
            try #require(ContinuousClock.now < deadline, "the model did not finish reading: \(coordinator.status)")
            try await Task.sleep(for: .milliseconds(200))
            read = (try? ModelContext(store.container).fetch(FetchDescriptor<ExtractionProgress>()))?.first?.checkedBytes ?? 0
        }
        #expect(coordinator.skippedPassages == 0)
        return try ModelContext(store.container).fetch(FetchDescriptor<TaskItem>(sortBy: [SortDescriptor(\.createdAt)]))
    }

    static func check(_ tasks: [TaskItem], sourceLocation: SourceLocation = #_sourceLocation) {
        // By its title first: the sentence a task is quoted from can mention another task as well.
        func task(about word: String) -> TaskItem? {
            tasks.first { $0.title.localizedCaseInsensitiveContains(word) }
                ?? tasks.first { $0.quote.localizedCaseInsensitiveContains(word) }
        }
        // The plainest tasks, with who and when.
        let quotes = task(about: "quotes")
        #expect(quotes?.assignee == "Elena", sourceLocation: sourceLocation)
        #expect(quotes?.dueDate == day(3, 11), "by next Wednesday", sourceLocation: sourceLocation)
        let tablets = task(about: "tablets today")
        #expect(tablets?.assignee == Assignee.me, sourceLocation: sourceLocation)
        #expect(tablets?.dueDate == day(3, 2), "today", sourceLocation: sourceLocation)
        let schema = task(about: "schema")
        #expect(schema?.assignee == "Priya", sourceLocation: sourceLocation)
        let proposal = task(about: "proposal")
        #expect(proposal?.assignee == "Kim", sourceLocation: sourceLocation)
        let venue = task(about: "venue")
        #expect(venue?.dueDate == day(3, 3), "tomorrow", sourceLocation: sourceLocation)

        // Chatter, a parked idea, and something already done are not tasks.
        for word in ["game", "weather", "staying in", "caterer", "giveaway", "T-shirts"] {
            #expect(task(about: word) == nil, "\(word) is not a task", sourceLocation: sourceLocation)
        }
        #expect((6...14).contains(tasks.count), "found \(tasks.count)", sourceLocation: sourceLocation)
    }

    static func report(_ tasks: [TaskItem], _ heading: String) {
        let day = Date.FormatStyle(date: .numeric, time: .omitted, timeZone: .gmt)
        print("MEASURE \(tasks.count) tasks \(heading):")
        for task in tasks {
            let who = task.assignee.isEmpty ? "-" : task.assignee
            let start = task.startDate.map { $0.formatted(day) } ?? "-"
            let due = task.dueDate.map { $0.formatted(day) } ?? "-"
            print("MEASURE   • \(task.title) | who=\(who) | start=\(start) | due=\(due) | “\(task.quote)”")
        }
    }
}

/// Measures what the language model costs live transcription when both run at once, on a real device.
///
/// The speech model and the language model share the device's hardware, and the system offers no way
/// to rank one above the other. These tests are how the app knows the speech model keeps up anyway.
@Suite(
    .disabled(if: isSimulator, "Apple's speech models don't run in the Simulator"),
    .enabled(if: FoundationModelExtractor().readiness() == .ready, "The on-device language model isn't available here"),
    .timeLimit(.minutes(15)),
    .serialized
)
struct SpeechUnderLoadTests {
    private struct Run {
        var seconds: TimeInterval = 0
        var text = ""
        /// When each stretch of text settled: seconds from the start, and how many characters had settled by then.
        var settled: [(at: TimeInterval, characters: Int)] = []

        /// How long it took for this fraction of the final text to settle.
        func time(toSettle fraction: Double) -> TimeInterval {
            let target = Int(Double(text.count) * fraction)
            return settled.first { $0.characters >= target }?.at ?? seconds
        }
    }

    private static func transcribe(_ chunks: [AudioChunk], paced: Bool) async throws -> Run {
        let engine = AppleSpeechEngine(model: .speech(fast: false))
        var transcript = GotIt.Transcript()
        var run = Run()
        let start = ContinuousClock.now
        for try await update in engine.transcribe(MeetingSample.stream(chunks, paced: paced)) {
            transcript.apply(update)
            if !update.finalized.isEmpty {
                let settled = transcript.paragraphs.reduce(0) { $0 + $1.text.count }
                run.settled.append((seconds(since: start), settled))
            }
        }
        run.seconds = seconds(since: start)
        run.text = transcript.plainText
        return run
    }

    private nonisolated static func seconds(since start: ContinuousClock.Instant) -> TimeInterval {
        let elapsed = ContinuousClock.now - start
        return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    }

    /// Keeps the language model working flat out, which is far harder than the app ever drives it.
    private static func hammer(_ durations: Timings) -> Task<Void, Never> {
        Task.detached(priority: .utility) {
            let extractor = FoundationModelExtractor()
            let request = ExtractionRequest(passage: String(MeetingSample.text.prefix(1700)))
            while !Task.isCancelled {
                let start = ContinuousClock.now
                do {
                    _ = try await extractor.spot(request)
                    durations.add(seconds(since: start))
                } catch {
                    if Task.isCancelled { return }
                    print("MEASURE language model error under load: \(error)")
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        }
    }

    /// How long each language model request took.
    private nonisolated final class Timings: Sendable {
        private let seconds = Mutex<[TimeInterval]>([])

        var all: [TimeInterval] { seconds.withLock { $0 } }

        func add(_ duration: TimeInterval) {
            seconds.withLock { $0.append(duration) }
        }
    }

    private static func describeDevice() {
        let model = SystemLanguageModel.default
        print("MEASURE language model \(model.variant.displayName), context \(model.contextSize) tokens")
    }

    @Test func transcriptionKeepsItsHeadroomWhileTheLanguageModelWorks() async throws {
        try Conditions.requireAppInFront()
        Self.describeDevice()
        let engine = AppleSpeechEngine(model: .speech(fast: false))
        try #require(await engine.isAvailable())
        try await engine.prepare { _ in }
        let chunks = try MeetingSample.chunks()
        let audio = chunks.reduce(0) { $0 + $1.duration }

        // The first run of each model includes loading it, so it is not counted.
        _ = try await Self.transcribe(chunks, paced: false)
        let alone = try await Self.transcribe(chunks, paced: false)

        let extractor = FoundationModelExtractor()
        let request = ExtractionRequest(passage: String(MeetingSample.text.prefix(1700)))
        _ = try await extractor.spot(request)
        var modelAlone: [TimeInterval] = []
        for _ in 0..<3 {
            let start = ContinuousClock.now
            _ = try await extractor.spot(request)
            modelAlone.append(Self.seconds(since: start))
        }

        let durations = Timings()
        let load = Self.hammer(durations)
        try await Task.sleep(for: .seconds(2))
        var together: [Run] = []
        for _ in 0..<4 {
            together.append(try await Self.transcribe(chunks, paced: false))
        }
        load.cancel()
        await load.value
        let modelTogether = durations.all

        let worst = try #require(together.map(\.seconds).max())
        func list(_ values: [TimeInterval]) -> String { values.map { String(format: "%.1f", $0) }.joined(separator: " ") }
        print("MEASURE flat out, \(String(format: "%.0f", audio)) s of audio. Speech alone: \(String(format: "%.1f", alone.seconds)) s "
            + "(\(String(format: "%.0f", audio / alone.seconds))x real time). "
            + "Speech with the language model working: \(list(together.map(\.seconds))) s "
            + "(worst \(String(format: "%.0f", audio / worst))x real time).")
        print("MEASURE language model request alone: \(list(modelAlone)) s. While speech ran flat out: \(list(modelTogether)) s.")
        print("MEASURE thermal state afterwards \(ProcessInfo.processInfo.thermalState.rawValue). "
            + "Words: alone \(alone.text.split(separator: " ").count), together \(together.map { $0.text.split(separator: " ").count }).")
        print("MEASURE transcript: \(alone.text.replacing("\n\n", with: " ¶ "))")

        // Even with the language model never resting, speech must stay well ahead of real time.
        #expect(worst < audio / 3)
        #expect(together.allSatisfy { $0.text.split(separator: " ").count == alone.text.split(separator: " ").count })
    }

    @Test func wordsSettleOnTimeWhileTheLanguageModelWorks() async throws {
        try Conditions.requireAppInFront()
        Self.describeDevice()
        let engine = AppleSpeechEngine(model: .speech(fast: false))
        try #require(await engine.isAvailable())
        try await engine.prepare { _ in }
        let chunks = try MeetingSample.chunks()
        _ = try await FoundationModelExtractor().spot(ExtractionRequest(passage: "Please call Raj tomorrow."))

        // The same recording at the speed it was spoken, first on its own and then with the language model flat out.
        let alone = try await Self.transcribe(chunks, paced: true)
        let durations = Timings()
        let load = Self.hammer(durations)
        let together = try await Self.transcribe(chunks, paced: true)
        load.cancel()
        await load.value

        let tenths = (1...10).map { Double($0) / 10 }
        let delays = tenths.map { together.time(toSettle: $0) - alone.time(toSettle: $0) }
        func list(_ values: [TimeInterval]) -> String { values.map { String(format: "%.1f", $0) }.joined(separator: " ") }
        print("MEASURE at spoken speed. Seconds for each tenth of the text to settle, alone: \(list(tenths.map(alone.time)))")
        print("MEASURE with the language model working throughout: \(list(tenths.map(together.time)))")
        print("MEASURE later by: \(list(delays)) s. Language model requests meanwhile: \(list(durations.all)) s.")
        print("MEASURE thermal state afterwards \(ProcessInfo.processInfo.thermalState.rawValue). "
            + "Words: alone \(alone.text.split(separator: " ").count), together \(together.text.split(separator: " ").count).")

        #expect(try #require(delays.max()) < 5, "words settled more than five seconds late")
        #expect(together.text.split(separator: " ").count == alone.text.split(separator: " ").count)
    }

    /// The whole chain on real hardware: a recording goes in, tasks come out.
    @Test func findsTheTasksInARecordedMeeting() async throws {
        try Conditions.requireAppInFront()
        let engine = AppleSpeechEngine(model: .speech(fast: false))
        try #require(await engine.isAvailable())
        try await engine.prepare { _ in }
        let heard = try await Self.transcribe(try MeetingSample.chunks(), paced: false)

        let tasks = try await OnDeviceExtractionTests.tasks(in: heard.text)
        OnDeviceExtractionTests.report(tasks, "from the recorded meeting")
        OnDeviceExtractionTests.check(tasks)
    }
}
