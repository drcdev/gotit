import Foundation
import Observation
import SwiftData
import Synchronization
import Testing
@testable import GotIt

@Suite(.timeLimit(.minutes(1)))
struct TaskExtractionCoordinatorTests {
    private let transcripts = TranscriptStore.temporary()
    private let store = TaskStore.open(inMemoryOnly: true)
    private let live = FakeLiveTranscript()
    private let extractor = FakeExtractor()
    private let clock = TestClock()
    private let heat = Heat()
    /// A coordinator stops when nothing holds on to it, so the test holds on to the ones it makes.
    private let kept = Kept()

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    /// Timings short enough for a test. Individual tests stretch the one they are about.
    private var settings: TaskExtractionCoordinator.Settings {
        var settings = TaskExtractionCoordinator.Settings()
        settings.quietPeriod = 0.03
        settings.longestWait = 30
        settings.restFactor = 0
        settings.shortestRest = 0.005
        settings.firstRetry = 0.01
        settings.longestRetry = 0.02
        settings.recheck = 0.01
        settings.watchInterval = 0.005
        settings.markSpacing = 0
        return settings
    }

    @discardableResult
    private func makeCoordinator(_ settings: TaskExtractionCoordinator.Settings? = nil) -> TaskExtractionCoordinator {
        let coordinator = TaskExtractionCoordinator(
            live: live,
            transcripts: transcripts,
            container: store.container,
            extractor: extractor,
            settings: settings ?? self.settings,
            calendar: Self.calendar,
            thermalState: { [heat] in heat.state },
            now: { [clock] in clock.now }
        )
        kept.coordinators.append(coordinator)
        return coordinator
    }

    /// The task list as someone else looking at the store sees it, oldest first.
    private var tasks: [TaskItem] {
        let context = ModelContext(store.container)
        return (try? context.fetch(FetchDescriptor<TaskItem>(sortBy: [SortDescriptor(\.createdAt)]))) ?? []
    }

    /// Adds `text` to the live transcript's file, as the session does when words settle.
    private func say(_ text: String) throws {
        let file = try live.savedFile ?? transcripts.createFile()
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
        live.savedFile = file
        live.savedBytes += text.utf8.count
    }

    /// A transcript saved by an earlier run of the app.
    @discardableResult
    private func saved(_ text: String, started: Date = .now) throws -> URL {
        let file = try transcripts.createFile(started: started)
        try Data(text.utf8).write(to: file)
        return file
    }

    // MARK: Reading

    @Test func listsTheTasksInWhatWasSaid() async throws {
        extractor.finds("Dana, please send the report by Friday.", title: "Send the report", assignee: "Dana", due: "by Friday")
        extractor.finds("I'll start on the budget tomorrow.", title: "Start on the budget", assignee: "Me", start: "tomorrow")
        // Monday 2 March 2026.
        clock.set(Self.calendar.date(from: DateComponents(year: 2026, month: 3, day: 2, hour: 9))!)
        let coordinator = makeCoordinator()
        coordinator.start()

        try say("Morning all. Dana, please send the report by Friday. I'll start on the budget tomorrow. Lovely weather.")
        try await eventually { tasks.count == 2 && coordinator.status == .upToDate }

        let report = try #require(tasks.first { $0.title == "Send the report" })
        #expect(report.assignee == "Dana")
        #expect(report.dueDate == Self.calendar.date(from: DateComponents(year: 2026, month: 3, day: 6)))
        #expect(report.startDate == nil)
        #expect(report.quote == "Dana, please send the report by Friday.")
        #expect(report.transcriptName == live.savedFile?.lastPathComponent)
        #expect(!report.isDone)
        let budget = try #require(tasks.first { $0.title == "Start on the budget" })
        #expect(budget.assignee == "Me")
        #expect(budget.startDate == Self.calendar.date(from: DateComponents(year: 2026, month: 3, day: 3)))
        #expect(budget.dueDate == nil)
        #expect(coordinator.unreadBytes == 0)
    }

    @Test func readsEachStretchOfTextOnce() async throws {
        extractor.finds("Please call Raj.", title: "Call Raj")
        let coordinator = makeCoordinator()
        coordinator.start()
        try say("Please call Raj. ")
        try await eventually { tasks.count == 1 && coordinator.status == .upToDate }
        try say("Nothing more to do today.")
        try await eventually { extractor.requests.count == 2 && coordinator.status == .upToDate }

        #expect(extractor.requests.map(\.passage) == ["Please call Raj.", "Nothing more to do today."])
        // The second request is told what came before it and what is already listed.
        #expect(extractor.requests[1].context == "Please call Raj.")
        #expect(extractor.requests[1].knownTitles == ["Call Raj"])

        // The bookmark is kept with the tasks, so another launch does not start again from the top.
        live.savedFile = nil
        let relaunched = makeCoordinator()
        relaunched.start()
        try await Task.sleep(for: .milliseconds(60))
        #expect(relaunched.status == .upToDate)
        #expect(extractor.requests.count == 2)
        #expect(tasks.count == 1)
    }

    @Test func catchesUpOnTranscriptsLeftUnread() async throws {
        extractor.finds("Please call Raj.", title: "Call Raj")
        extractor.finds("Please email Kim.", title: "Email Kim")
        try saved("Please call Raj.", started: Date(timeIntervalSince1970: 1_000_000))
        try saved("Please email Kim.", started: Date(timeIntervalSince1970: 2_000_000))

        let coordinator = makeCoordinator()
        coordinator.start()
        try await eventually { tasks.count == 2 && coordinator.status == .upToDate }

        // The most recent transcript is read first.
        #expect(extractor.requests.map(\.passage) == ["Please email Kim.", "Please call Raj."])
        #expect(coordinator.unreadBytes == 0)
    }

    @Test func splitsALongTranscriptIntoPassagesOfWholeSentences() async throws {
        extractor.finds("Please call Raj.", title: "Call Raj")
        extractor.finds("Please email Kim.", title: "Email Kim")
        let text = "Please call Raj. He has the numbers for the third quarter.\n\n"
            + "The banner artwork came back and it looks good. Please email Kim. That is everything for today."
        try saved(text)
        var settings = settings
        settings.passageLimit = 70
        settings.contextLimit = 45

        let coordinator = makeCoordinator(settings)
        coordinator.start()
        try await eventually { tasks.count == 2 && coordinator.status == .upToDate }

        #expect(extractor.requests.map(\.passage) == [
            "Please call Raj. He has the numbers for the third quarter.",
            "The banner artwork came back and it looks good. Please email Kim.",
            "That is everything for today.",
        ])
        #expect(extractor.requests[2].context == "Please email Kim.")
    }

    // MARK: While transcribing

    @Test func waitsForAPauseWhileTranscribing() async throws {
        extractor.finds("Please call Raj.", title: "Call Raj")
        var settings = settings
        settings.quietPeriod = 0.15
        let coordinator = makeCoordinator(settings)
        coordinator.start()
        live.isTranscribing = true

        try say("Please call Raj. ")
        try await Task.sleep(for: .milliseconds(40))
        #expect(extractor.requests.isEmpty, "someone is still talking")
        #expect(coordinator.status == .waitingForMore)
        #expect(coordinator.unreadBytes == 17)

        try say("He is in on Tuesdays.")
        try await eventually { tasks.count == 1 }
        #expect(extractor.requests.map(\.passage) == ["Please call Raj. He is in on Tuesdays."])
    }

    @Test func readsOnlyWholeSentencesFromSomeoneWhoKeepsTalking() async throws {
        extractor.finds("Please call Raj.", title: "Call Raj")
        var settings = settings
        settings.quietPeriod = 30
        settings.longestWait = 0.05
        let coordinator = makeCoordinator(settings)
        coordinator.start()
        live.isTranscribing = true

        try say("Please call Raj. And then after that we should")
        try await eventually { tasks.count == 1 }
        #expect(extractor.requests.map(\.passage) == ["Please call Raj."])

        // The unfinished sentence is read once it is finished, or when transcription stops.
        live.isTranscribing = false
        try await eventually { extractor.requests.count == 2 && coordinator.status == .upToDate }
        #expect(extractor.requests[1].passage == "And then after that we should")
    }

    @Test func readsStraightAwayOnceThereIsAFullPassage() async throws {
        var settings = settings
        settings.quietPeriod = 30
        settings.passageLimit = 40
        let coordinator = makeCoordinator(settings)
        coordinator.start()
        live.isTranscribing = true

        try say("This sentence is here to fill up a passage. And this one starts the next")
        try await eventually { extractor.requests.count == 1 }
        #expect(extractor.requests[0].passage == "This sentence is here to fill up a")
    }

    @Test func aWordOrTwoWaitsToBeReadWithWhatFollows() async throws {
        extractor.finds("Please call Raj.", title: "Call Raj")
        let coordinator = makeCoordinator()
        coordinator.start()
        live.isTranscribing = true

        try say("Okay. ")
        try await Task.sleep(for: .milliseconds(80))
        #expect(extractor.requests.isEmpty)
        #expect(coordinator.status == .waitingForMore)

        try say("Please call Raj.")
        try await eventually { tasks.count == 1 }
        #expect(extractor.requests.map(\.passage) == ["Okay. Please call Raj."])
    }

    @Test func restsBetweenRequestsWhileTranscribing() async throws {
        var settings = settings
        settings.passageLimit = 20
        settings.shortestRest = 0.2
        let coordinator = makeCoordinator(settings)
        coordinator.start()
        live.isTranscribing = true

        try say("First sentence here. Second sentence here. Third")
        try await eventually { extractor.requests.count == 1 }
        try await Task.sleep(for: .milliseconds(60))
        #expect(extractor.requests.count == 1, "the speech model gets the device back between requests")
        #expect(coordinator.status == .reading)
        try await eventually { extractor.requests.count == 2 }
    }

    @Test func finishesAnOldTranscriptWhenANewOneIsStarted() async throws {
        extractor.finds("Please call Raj.", title: "Call Raj")
        var settings = settings
        settings.quietPeriod = 30
        let coordinator = makeCoordinator(settings)
        coordinator.start()
        live.isTranscribing = true
        try say("Please call Raj. ")
        try await Task.sleep(for: .milliseconds(30))
        #expect(extractor.requests.isEmpty)

        // New Transcript: the session lets go of the file with words in it that have not been read.
        live.savedFile = nil
        live.savedBytes = 0
        try await eventually { tasks.count == 1 && coordinator.status == .upToDate }
    }

    // MARK: When the model cannot help

    @Test func keepsTheTextUntilTheModelIsAvailable() async throws {
        extractor.finds("Please call Raj.", title: "Call Raj")
        extractor.readinessNow = .notReady("Apple Intelligence is turned off in Settings.")
        let coordinator = makeCoordinator()
        coordinator.start()

        try say("Please call Raj.")
        try await eventually {
            coordinator.status == .holding(.modelUnavailable("Apple Intelligence is turned off in Settings."))
        }
        #expect(extractor.requests.isEmpty)
        #expect(coordinator.unreadBytes == 16)

        extractor.readinessNow = .ready
        try await eventually { tasks.count == 1 && coordinator.status == .upToDate }
    }

    @Test func datesCountFromWhenTheWordsWereSaidNotWhenTheyWereRead() async throws {
        extractor.finds("Please call Raj tomorrow.", title: "Call Raj", due: "tomorrow")
        extractor.readinessNow = .notReady("The language model is still downloading.")
        // Said on Monday 2 March.
        clock.set(Self.calendar.date(from: DateComponents(year: 2026, month: 3, day: 2, hour: 22))!)
        let coordinator = makeCoordinator()
        coordinator.start()
        try say("Please call Raj tomorrow.")
        try await eventually { coordinator.unreadBytes > 0 }

        // Read three days later.
        clock.advance(by: 3 * 86_400)
        extractor.readinessNow = .ready
        try await eventually { tasks.count == 1 }
        #expect(tasks.first?.dueDate == Self.calendar.date(from: DateComponents(year: 2026, month: 3, day: 3)))
        // The task also keeps when it was said, which is what the list shows and sorts by.
        let said = Self.calendar.date(from: DateComponents(year: 2026, month: 3, day: 2, hour: 22))!
        let heard = try #require(tasks.first?.spokenAt)
        #expect(abs(heard.timeIntervalSince(said)) < 30)
        #expect(try #require(tasks.first).createdAt > said + 2 * 86_400)
    }

    @Test func aSavedTranscriptIsDatedFromWhenItWasWritten() async throws {
        extractor.finds("Please call Raj tomorrow.", title: "Call Raj", due: "tomorrow")
        let file = try saved("Please call Raj tomorrow.")
        let written = Self.calendar.date(from: DateComponents(year: 2026, month: 3, day: 2, hour: 15))!
        try FileManager.default.setAttributes([.modificationDate: written], ofItemAtPath: file.path)

        makeCoordinator().start()
        try await eventually { tasks.count == 1 }
        #expect(tasks.first?.dueDate == Self.calendar.date(from: DateComponents(year: 2026, month: 3, day: 3)))
    }

    @Test func asksAgainWhenTheModelIsBusy() async throws {
        extractor.finds("Please call Raj.", title: "Call Raj")
        extractor.failNext(ExtractionError.busy(retryAfter: nil), ExtractionError.busy(retryAfter: .now + 0.01))
        let coordinator = makeCoordinator()
        coordinator.start()

        try say("Please call Raj.")
        try await eventually { coordinator.status == .holding(.modelBusy) }
        try await eventually { tasks.count == 1 && coordinator.status == .upToDate }

        #expect(extractor.requests.map(\.passage) == Array(repeating: "Please call Raj.", count: 3))
        #expect(coordinator.skippedPassages == 0)
    }

    @Test func triesABusyModelAgainAsSoonAsTheAppComesForward() async throws {
        extractor.finds("Please call Raj.", title: "Call Raj")
        extractor.failNext(ExtractionError.busy(retryAfter: nil))
        var settings = settings
        settings.firstRetry = 30
        settings.longestRetry = 30
        let coordinator = makeCoordinator(settings)
        coordinator.start()

        try say("Please call Raj.")
        try await eventually { coordinator.status == .holding(.modelBusy) }
        try await Task.sleep(for: .milliseconds(30))
        #expect(tasks.isEmpty)

        coordinator.appBecameActive()
        try await eventually { tasks.count == 1 }
    }

    @Test func halvesAPassageTheModelRefusesAndSkipsOnlyTheWorstOfIt() async throws {
        extractor.finds("Please call Raj.", title: "Call Raj")
        extractor.finds("Please email Kim.", title: "Email Kim")
        extractor.refuses("unspeakable")
        let text = "Please call Raj. He has the numbers. Then came something unspeakable. Please email Kim. All done now."
        try saved(text)
        var settings = settings
        settings.smallestPassage = 30

        let coordinator = makeCoordinator(settings)
        coordinator.start()
        try await eventually { coordinator.skippedPassages > 0 && coordinator.status == .upToDate }

        #expect(Set(tasks.map(\.title)) == ["Call Raj", "Email Kim"])
        #expect(coordinator.skippedPassages == 1)
        #expect(coordinator.unreadBytes == 0)
        // What was skipped is small, and the transcript itself is untouched.
        let read = extractor.requests.map(\.passage).filter { !$0.contains("unspeakable") }.joined(separator: " ")
        #expect(read.contains("Please call Raj. He has the numbers."))
        #expect(read.contains("Please email Kim."))
        #expect(try String(contentsOf: transcripts.all()[0].url, encoding: .utf8) == text)
    }

    @Test func passesOverAPassageThatKeepsFailingRatherThanStoppingForGood() async throws {
        extractor.finds("Please email Kim.", title: "Email Kim")
        extractor.breaksOn("breaks")
        try saved("Something that breaks the model. Please email Kim.")
        var settings = settings
        settings.passageLimit = 40
        settings.smallestPassage = 40

        let coordinator = makeCoordinator(settings)
        coordinator.start()
        try await eventually { coordinator.skippedPassages == 1 && coordinator.status == .upToDate }

        #expect(tasks.map(\.title) == ["Email Kim"])
        // Three tries, and then a check that the model still reads plain text before the passage is passed over.
        let passages = extractor.requests.map(\.passage)
        #expect(passages.filter { $0.contains("breaks") }.count == 3)
        #expect(passages.contains(settings.plainPassage))
    }

    @Test func passesOverNothingWhileTheModelTurnsEverythingAway() async throws {
        extractor.finds("Please email Kim.", title: "Email Kim")
        extractor.refusesEverything = true
        try saved("Please email Kim. Then have a word with Raj about the budget.")
        var settings = settings
        settings.passageLimit = 40
        settings.smallestPassage = 40
        // Long enough between tries for the test to change the model's mind while nothing is being asked.
        settings.firstRetry = 0.4
        settings.longestRetry = 0.4

        let coordinator = makeCoordinator(settings)
        coordinator.start()
        try await eventually { coordinator.status == .holding(.trouble("The language model isn't reading anything it is given.")) }
        #expect(coordinator.skippedPassages == 0, "a model that reads nothing is no reason to pass anything over")
        #expect(coordinator.unreadBytes > 0)

        // When it is itself again, everything is still there to read.
        extractor.refusesEverything = false
        try await eventually { tasks.map(\.title) == ["Email Kim"] && coordinator.status == .upToDate }
        #expect(coordinator.skippedPassages == 0)
    }

    @Test func aPassageThatAlwaysRunsOutOfTimeIsPassedOverInTheEnd() async throws {
        extractor.finds("Please email Kim.", title: "Email Kim")
        extractor.hangsOn("never")
        try saved("This one never comes back. Please email Kim.")
        var settings = settings
        settings.passageLimit = 40
        settings.smallestPassage = 40
        settings.requestTimeout = 0.03

        let coordinator = makeCoordinator(settings)
        coordinator.start()
        try await eventually { coordinator.skippedPassages == 1 && coordinator.status == .upToDate }
        #expect(tasks.map(\.title) == ["Email Kim"])
    }

    @Test func keepsEverythingWhileEveryRequestRunsOutOfTime() async throws {
        extractor.finds("Please email Kim.", title: "Email Kim")
        extractor.hangsEverything = true
        try saved("Please email Kim. Then have a word with Raj about the budget.")
        var settings = settings
        settings.passageLimit = 40
        settings.smallestPassage = 40
        settings.requestTimeout = 0.02
        settings.firstRetry = 0.2
        settings.longestRetry = 0.2

        let coordinator = makeCoordinator(settings)
        coordinator.start()
        try await eventually { extractor.requests.count >= 5 }
        #expect(coordinator.skippedPassages == 0, "a model that answers nothing is no reason to pass anything over")
        #expect(tasks.isEmpty)
        #expect(coordinator.unreadBytes > 0)

        // Wait for a moment when nothing is being asked, so that no request is caught half way.
        try await eventually { coordinator.status == .holding(.modelBusy) }
        extractor.hangsEverything = false
        try await eventually { tasks.map(\.title) == ["Email Kim"] && coordinator.status == .upToDate }
        #expect(coordinator.skippedPassages == 0)
    }

    @Test func restsAfterARequestThatFailedTooWhileTranscribing() async throws {
        extractor.refuses("unspeakable")
        var settings = settings
        settings.shortestRest = 0.2
        let coordinator = makeCoordinator(settings)
        coordinator.start()
        live.isTranscribing = true

        try say(String(repeating: "Something unspeakable was said here. ", count: 12))
        try await eventually { extractor.requests.count == 1 }
        try await Task.sleep(for: .milliseconds(60))
        #expect(extractor.requests.count == 1, "a refusal is not a reason to ask again at once")
        try await eventually { extractor.requests.count >= 2 }
        // The second try is with less text.
        #expect(extractor.requests[1].passage.count < extractor.requests[0].passage.count)
    }

    @Test func comesBackToATranscriptThatCouldNotBeOpened() async throws {
        extractor.finds("Please call Raj.", title: "Call Raj")
        let file = try saved("Please call Raj.")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)

        let coordinator = makeCoordinator()
        coordinator.start()
        try await eventually { if case .holding(.trouble) = coordinator.status { true } else { false } }
        #expect(coordinator.unreadBytes > 0)
        #expect(extractor.requests.isEmpty)

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        try await eventually { tasks.map(\.title) == ["Call Raj"] && coordinator.status == .upToDate }
    }

    @Test func abandonsARequestThatNeverComesBack() async throws {
        extractor.finds("Please call Raj.", title: "Call Raj")
        extractor.hangNext()
        var settings = settings
        settings.requestTimeout = 0.05
        let coordinator = makeCoordinator(settings)
        coordinator.start()

        try say("Please call Raj.")
        try await eventually { coordinator.status == .holding(.modelBusy) }
        try await eventually { tasks.count == 1 && coordinator.status == .upToDate }
    }

    @Test func standsDownWhenTheDeviceIsHotAndTranscribing() async throws {
        extractor.finds("Please call Raj.", title: "Call Raj")
        heat.state = .serious
        let coordinator = makeCoordinator()
        coordinator.start()
        live.isTranscribing = true

        try say("Please call Raj.")
        try await eventually { coordinator.status == .holding(.deviceHot) }
        try await Task.sleep(for: .milliseconds(40))
        #expect(extractor.requests.isEmpty)

        // Off the microphone there is nothing to protect, and a warm device is fine.
        live.isTranscribing = false
        try await eventually { tasks.count == 1 }
    }

    @Test func dropsARequestInFlightWhenTheDeviceGetsHot() async throws {
        extractor.finds("Please call Raj.", title: "Call Raj")
        extractor.hangNext()
        let coordinator = makeCoordinator()
        coordinator.start()
        try say("Please call Raj.")
        try await eventually { extractor.requests.count == 1 }

        heat.state = .critical
        try await eventually { coordinator.status == .holding(.deviceHot) }
        #expect(tasks.isEmpty)

        heat.state = .nominal
        try await eventually { tasks.count == 1 && coordinator.status == .upToDate }
    }

    // MARK: Keeping the list right

    @Test func doesNotListATaskItAlreadyHas() async throws {
        extractor.finds("Please call Raj.", title: "Call Raj")
        extractor.finds("So to recap, Raj needs a call.", title: "Call Raj", assignee: "Me")
        let coordinator = makeCoordinator()
        coordinator.start()

        try say("Please call Raj. ")
        try await eventually { tasks.count == 1 && coordinator.status == .upToDate }
        try say("So to recap, Raj needs a call.")
        try await eventually { extractor.requests.count == 2 && coordinator.status == .upToDate }

        #expect(tasks.count == 1)
    }

    @Test func aChangeMadeToATaskIsLeftAlone() async throws {
        extractor.finds("Please call Raj.", title: "Call Raj")
        extractor.finds("Please email Kim.", title: "Email Kim")
        let coordinator = makeCoordinator()
        coordinator.start()
        try say("Please call Raj. ")
        try await eventually { tasks.count == 1 && coordinator.status == .upToDate }

        // The user edits the task from the list, which has a context of its own.
        let editing = ModelContext(store.container)
        let task = try #require(try editing.fetch(FetchDescriptor<TaskItem>()).first)
        task.title = "Call Raj about the numbers"
        task.isDone = true
        try editing.save()

        try say("Please email Kim.")
        try await eventually { tasks.count == 2 && coordinator.status == .upToDate }
        let edited = try #require(tasks.first { $0.title.hasPrefix("Call Raj") })
        #expect(edited.title == "Call Raj about the numbers")
        #expect(edited.isDone)
    }

    @Test func forgetsATranscriptThatWasDeleted() async throws {
        extractor.finds("Please email Kim.", title: "Email Kim")
        let doomed = try saved("Please call Raj.", started: Date(timeIntervalSince1970: 1_000_000))
        try saved("Please email Kim.", started: Date(timeIntervalSince1970: 2_000_000))
        let first = makeCoordinator()
        first.start()
        try await eventually { first.status == .upToDate && extractor.requests.count == 2 }

        try FileManager.default.removeItem(at: doomed)
        let context = ModelContext(store.container)
        #expect(try context.fetchCount(FetchDescriptor<ExtractionProgress>()) == 2)
        let relaunched = makeCoordinator()
        relaunched.start()
        try await eventually {
            (try? ModelContext(store.container).fetchCount(FetchDescriptor<ExtractionProgress>())) == 1
        }
        // The task that came from it stays.
        #expect(tasks.map(\.title) == ["Email Kim"])
    }

    @Test func carriesOnWhenTheLiveTranscriptIsDeleted() async throws {
        extractor.finds("Please email Kim.", title: "Email Kim")
        var settings = settings
        settings.quietPeriod = 30
        let coordinator = makeCoordinator(settings)
        coordinator.start()
        live.isTranscribing = true
        try say("Please call Raj. ")
        try await Task.sleep(for: .milliseconds(20))

        // Deleting the transcript on screen: the file goes and the session starts another.
        try FileManager.default.removeItem(at: #require(live.savedFile))
        live.savedFile = nil
        live.savedBytes = 0
        try await eventually { coordinator.status == .upToDate && coordinator.unreadBytes == 0 }
        #expect(extractor.requests.isEmpty)

        live.isTranscribing = false
        try say("Please email Kim.")
        try await eventually { tasks.map(\.title) == ["Email Kim"] }
    }

    @Test func doesNotGoRoundInCirclesOverAFileThatHasVanished() async throws {
        extractor.finds("Please email Kim.", title: "Email Kim")
        let coordinator = makeCoordinator()
        coordinator.start()
        // Transcription is off, and the file the session points at is gone without the session knowing.
        try say("Please call Raj.")
        try FileManager.default.removeItem(at: #require(live.savedFile))
        try await Task.sleep(for: .milliseconds(80))

        #expect(extractor.requests.isEmpty)
        #expect(coordinator.status == .upToDate)
        #expect(extractor.readinessChecks < 20, "the coordinator is spinning")

        // A fresh transcript is read as usual.
        live.savedFile = nil
        live.savedBytes = 0
        try say("Please email Kim.")
        try await eventually { tasks.map(\.title) == ["Email Kim"] }
    }

    @Test func waitsQuietlyOnADeviceThatCannotRunTheModel() async throws {
        extractor.readinessNow = .unsupported("This device doesn't support Apple Intelligence.")
        let coordinator = makeCoordinator()
        coordinator.start()
        try say("Please call Raj.")
        try await eventually {
            coordinator.status == .holding(.modelUnsupported("This device doesn't support Apple Intelligence."))
        }
        let checks = extractor.readinessChecks
        try await Task.sleep(for: .milliseconds(80))
        #expect(extractor.readinessChecks == checks, "there is nothing to keep checking for")
        #expect(coordinator.unreadBytes == 16)
    }

    @Test func theSameThingSaidAnotherDayIsAnotherTask() async throws {
        extractor.finds("Please send the weekly report.", title: "Send the weekly report")
        let coordinator = makeCoordinator()
        coordinator.start()
        try say("Please send the weekly report. ")
        try await eventually { tasks.count == 1 && coordinator.status == .upToDate }

        // Said again an hour later, it is the same task.
        clock.advance(by: 3600)
        try say("Please send the weekly report. ")
        try await eventually { extractor.requests.count == 2 && coordinator.status == .upToDate }
        #expect(tasks.count == 1)

        // A week on, in a transcript that was never closed, it is next week's.
        clock.advance(by: 7 * 86_400)
        try say("Please send the weekly report. ")
        try await eventually { tasks.count == 2 }
    }

    @Test func stopsWhenItIsLetGo() async throws {
        extractor.readinessNow = .notReady("The language model is still downloading.")
        var coordinator: TaskExtractionCoordinator? = makeCoordinator()
        coordinator?.start()
        try say("Please call Raj.")
        try await eventually { extractor.readinessChecks > 2 }

        kept.coordinators.removeAll()
        coordinator = nil
        try await Task.sleep(for: .milliseconds(60))
        let checks = extractor.readinessChecks
        try await Task.sleep(for: .milliseconds(80))
        #expect(extractor.readinessChecks == checks)
    }
}

// MARK: - Fakes

private final class Kept {
    var coordinators: [TaskExtractionCoordinator] = []
}

@Observable
private final class FakeLiveTranscript: LiveTranscript {
    var savedFile: URL?
    var savedBytes = 0
    var isTranscribing = false
}

/// Time that moves with the real clock, from wherever a test sets it.
private nonisolated final class TestClock: Sendable {
    private let offset = Mutex<TimeInterval>(0)

    var now: Date { Date.now + offset.withLock { $0 } }

    func set(_ date: Date) {
        offset.withLock { $0 = date.timeIntervalSinceNow }
    }

    func advance(by interval: TimeInterval) {
        offset.withLock { $0 += interval }
    }
}

private nonisolated final class Heat: Sendable {
    private let value = Mutex(ProcessInfo.ThermalState.nominal)

    var state: ProcessInfo.ThermalState {
        get { value.withLock { $0 } }
        set { value.withLock { $0 = newValue } }
    }
}

/// Stands in for the language model. It finds the sentences a test has told it are tasks.
private nonisolated final class FakeExtractor: TaskExtractor {
    private struct State {
        var readiness = ExtractorReadiness.ready
        var findable: [SpottedItem] = []
        var refused: [String] = []
        var failures: [any Error] = []
        var hangs = 0
        var stuck: [String] = []
        var broken: [String] = []
        var refusesEverything = false
        var hangsEverything = false
        var requests: [ExtractionRequest] = []
        var readinessChecks = 0
    }

    struct Broken: Error {}

    private let state = Mutex(State())

    var requests: [ExtractionRequest] { state.withLock { $0.requests } }

    var readinessNow: ExtractorReadiness {
        get { state.withLock { $0.readiness } }
        set { state.withLock { $0.readiness = newValue } }
    }

    /// Makes the sentence `quote` a task, wherever it turns up.
    func finds(_ quote: String, title: String, assignee: String = "", due: String = "", start: String = "") {
        let item = SpottedItem(quote: quote, kind: .request, assignee: assignee, title: title, dueWords: due, startWords: start)
        state.withLock { $0.findable.append(item) }
    }

    /// Makes any passage containing `word` one the model will not read.
    func refuses(_ word: String) {
        state.withLock { $0.refused.append(word) }
    }

    /// Makes the next requests fail with these errors, in order.
    func failNext(_ errors: any Error...) {
        state.withLock { $0.failures.append(contentsOf: errors) }
    }

    /// Makes the next request run until it is cancelled.
    func hangNext() {
        state.withLock { $0.hangs += 1 }
    }

    /// Makes any request for a passage containing `word` run until it is cancelled.
    func hangsOn(_ word: String) {
        state.withLock { $0.stuck.append(word) }
    }

    /// Makes any request for a passage containing `word` fail without saying why.
    func breaksOn(_ word: String) {
        state.withLock { $0.broken.append(word) }
    }

    /// Makes the model turn away whatever it is given, as it might after a change to the system.
    var refusesEverything: Bool {
        get { state.withLock { $0.refusesEverything } }
        set { state.withLock { $0.refusesEverything = newValue } }
    }

    /// Makes every request run until it is cancelled.
    var hangsEverything: Bool {
        get { state.withLock { $0.hangsEverything } }
        set { state.withLock { $0.hangsEverything = newValue } }
    }

    var readinessChecks: Int { state.withLock { $0.readinessChecks } }

    func readiness() -> ExtractorReadiness {
        state.withLock { state in
            state.readinessChecks += 1
            return state.readiness
        }
    }

    func spot(_ request: ExtractionRequest) async throws -> [SpottedItem] {
        let (hangs, failure) = state.withLock { state in
            state.requests.append(request)
            var hangs = state.hangsEverything || state.stuck.contains(where: request.passage.contains)
            if !hangs, state.hangs > 0 {
                hangs = true
                state.hangs -= 1
            }
            return (hangs, hangs || state.failures.isEmpty ? nil : state.failures.removeFirst())
        }
        if hangs { try await Task.sleep(for: .seconds(3600)) }
        if let failure { throw failure }
        return try state.withLock { state in
            if state.refusesEverything { throw ExtractionError.rejected("The model reads nothing.") }
            if state.broken.contains(where: request.passage.contains) { throw Broken() }
            if state.refused.contains(where: request.passage.contains) {
                throw ExtractionError.rejected("The model would not read this.")
            }
            return state.findable.filter { request.passage.contains($0.quote) }
        }
    }
}
