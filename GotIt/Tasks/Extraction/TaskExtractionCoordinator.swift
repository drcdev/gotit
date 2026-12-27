import Foundation
import Observation
import SwiftData

/// A transcript that may still be growing.
protocol LiveTranscript: AnyObject, Sendable {
    /// The file it is being saved to, once it has any text.
    var savedFile: URL? { get }
    /// How much of it is in the file. Changes every time the file grows.
    var savedBytes: Int { get }
    /// Whether more text may still arrive.
    var isTranscribing: Bool { get }
}

/// Reads saved transcripts for things to do and adds them to the task list, alongside transcription.
///
/// Transcription never waits on this and never hears from it. The coordinator
/// watches from outside and reads the transcript's *file*, which the session
/// has already written, from a bookmark it keeps in the task store. If the
/// language model is slow, busy, switched off or wrong, the text stays in the
/// file and the bookmark stays where it was, and the reading picks up from
/// there later: in a minute, or the next time the app is opened.
///
/// It also stays out of the speech model's way. Both models share the same
/// hardware and the system gives no way to rank them, so the coordinator sends
/// one short passage at a time, rests between requests while transcription is
/// on, and stands down when the device gets hot.
@Observable
final class TaskExtractionCoordinator {
    enum Status: Equatable {
        /// Every saved word has been read.
        case upToDate
        /// Some text is waiting for a pause, or for a sentence to finish.
        case waitingForMore
        case reading
        /// Text is waiting to be read and something is in the way.
        case holding(Hold)
    }

    enum Hold: Equatable {
        /// The model is switched off or still downloading.
        case modelUnavailable(String)
        /// This device cannot run the model at all.
        case modelUnsupported(String)
        /// The system turned the request away, as it does when the model is in demand or the app is in the background.
        case modelBusy
        case deviceHot
        case trouble(String)
    }

    nonisolated struct Settings: Sendable {
        /// The most transcript, in bytes, sent to the model at once. About 200 words, or 80 seconds of speech:
        /// enough to follow the conversation, short enough that a request takes seconds. Longer passages were
        /// tried and the model ran tasks together and dropped dates. See docs/task-extraction.md.
        var passageLimit = 1200
        /// A passage the model will not read is halved and tried again, down to this size. Then it is skipped.
        var smallestPassage = 240
        /// How much of what came before a passage goes along with it, in bytes.
        var contextLimit = 400
        /// How many tasks already found in the transcript the model is reminded of.
        var knownTitles = 12
        /// While transcribing, text is read once nothing new has been said for this long.
        var quietPeriod: TimeInterval = 20
        /// While transcribing without a pause, text is read once it has waited this long.
        var longestWait: TimeInterval = 90
        /// While transcribing, anything shorter than this waits to be read with what is said next.
        var fewestWords = 3
        /// While transcribing, each request is followed by a rest this many times as long as it took,
        /// which leaves the device to the speech model for most of the time.
        var restFactor = 2.0
        var shortestRest: TimeInterval = 5
        /// A request still running after this long is abandoned and tried again later.
        var requestTimeout: TimeInterval = 90
        /// How often a running request checks whether it should stand down.
        var watchInterval: TimeInterval = 1
        /// How long to wait after the model turns a request away. Doubles each time, up to `longestRetry`.
        var firstRetry: TimeInterval = 30
        var longestRetry: TimeInterval = 900
        /// How often to look again while the model is unavailable or the device is hot.
        var recheck: TimeInterval = 30
        /// A passage that fails this many times for no reason the model gives, or runs out of time
        /// this often, is treated as one it will not read.
        var attempts = 3
        /// Something any working model can read. Before a passage is passed over, this is sent to check
        /// that it is the passage the model objects to, and not everything.
        var plainPassage = "Sam, please send the invoice to Acme by Friday."
        /// A task is taken to be the same as an earlier one only if they were said within this long of each other.
        var repeatWindow: TimeInterval = 12 * 3600
        /// How far apart the notes of when text was written are kept.
        var markSpacing: TimeInterval = 60
    }

    private(set) var status = Status.upToDate
    /// How much saved transcript has not been read for tasks yet, in bytes.
    private(set) var unreadBytes = 0
    /// Passages that were given up on because the model would not read them, in the transcripts there are now.
    private(set) var skippedPassages = 0

    @ObservationIgnored private let live: any LiveTranscript
    @ObservationIgnored private let transcripts: TranscriptStore
    @ObservationIgnored private let context: ModelContext
    @ObservationIgnored private let extractor: any TaskExtractor
    @ObservationIgnored private let settings: Settings
    @ObservationIgnored private let resolver: SpokenDateResolver
    @ObservationIgnored private let thermalState: () -> ProcessInfo.ThermalState
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let wakes: AsyncStream<Void>
    @ObservationIgnored private let wakeContinuation: AsyncStream<Void>.Continuation

    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var watcher: Task<Void, Never>?
    @ObservationIgnored private var thermalObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var records: [String: ExtractionProgress] = [:]
    /// Saved transcripts, other than the live one, with text still to read. The first is read next.
    @ObservationIgnored private var backlog: [String] = []
    @ObservationIgnored private var backlogBytes: [String: Int] = [:]
    /// The live transcript's file and how long it was when last looked at.
    @ObservationIgnored private var seen: (name: String, bytes: Int)?
    @ObservationIgnored private var unreadSince: Date?
    @ObservationIgnored private var lastGrowth: Date?
    /// Set when the live transcript's unread text is not worth reading until it grows past this length.
    /// Switching transcription off reads it regardless.
    @ObservationIgnored private var waitingToPass: Int?
    /// Set when the live transcript's file cannot give what the session says it holds.
    /// Nothing more is tried, whatever else changes, until the session reports more than this.
    @ObservationIgnored private var unreadableUpTo: Int?
    @ObservationIgnored private var limit: Int
    @ObservationIgnored private var failures = 0
    /// Whether the model has read something since a passage was last passed over.
    @ObservationIgnored private var modelIsAnswering = false
    /// Whether the saved transcripts still have to be looked through for text left unread.
    @ObservationIgnored private var needsCatchUp = true
    @ObservationIgnored private var retryDelay: TimeInterval
    /// No request starts before this. A rest between requests has no `hold` to show.
    @ObservationIgnored private var notBefore: (date: Date, hold: Hold?)?

    /// - Parameter container: Where tasks are kept. The coordinator saves through a context of its own,
    ///   so that undoing a failed save never touches an edit the user is in the middle of.
    init(
        live: any LiveTranscript,
        transcripts: TranscriptStore,
        container: ModelContainer,
        extractor: any TaskExtractor,
        settings: Settings = Settings(),
        calendar: Calendar = .current,
        thermalState: @escaping () -> ProcessInfo.ThermalState = { ProcessInfo.processInfo.thermalState },
        now: @escaping () -> Date = { .now }
    ) {
        self.live = live
        self.transcripts = transcripts
        self.context = ModelContext(container)
        self.extractor = extractor
        self.settings = settings
        self.resolver = SpokenDateResolver(calendar: calendar)
        self.thermalState = thermalState
        self.now = now
        limit = settings.passageLimit
        retryDelay = settings.firstRetry
        (wakes, wakeContinuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    isolated deinit {
        loop?.cancel()
        watcher?.cancel()
        thermalObserver.map(NotificationCenter.default.removeObserver)
    }

    /// Starts reading. Saved transcripts with text left over from earlier are caught up on first.
    func start() {
        guard loop == nil else { return }
        let (live, wakes, wake) = (live, wakes, wakeContinuation)
        watcher = Task {
            for await _ in Observations({ (live.savedFile, live.savedBytes, live.isTranscribing) }) {
                wake.yield()
            }
        }
        thermalObserver = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main
        ) { _ in wake.yield() }
        // At low priority, and holding on to the coordinator only while it works, so that it stops when let go.
        loop = Task(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                guard let pause = await self?.work() else { return }
                switch pause {
                case .none:
                    await Task.yield()
                case .until(let delay):
                    await Self.sleep(for: delay, wokenBy: wakes, waking: wake)
                }
            }
        }
    }

    /// Call when the app comes forward. The system is far readier to run the model
    /// for an app in front, so a request it turned away is worth trying again at once.
    func appBecameActive() {
        if notBefore?.hold == .modelBusy { notBefore = nil }
        // A request still on its way back from the background may yet be refused. It is asked again soon, too.
        retryDelay = settings.firstRetry
        wakeContinuation.yield()
    }

    // MARK: - Loop

    private enum Next {
        case goOn
        case wait(until: Date?)
    }

    private enum Pause {
        case none
        /// Until something changes, or for this long at most.
        case until(TimeInterval?)
    }

    private func work() async -> Pause {
        if needsCatchUp { needsCatchUp = await !findUnreadTranscripts() }
        switch await step() {
        case .goOn:
            return .none
        case .wait(let deadline):
            // If the saved transcripts could not be listed, that is tried again before long.
            let latest = needsCatchUp ? now() + settings.recheck : nil
            let wake = [deadline, latest].compactMap { $0 }.min()
            return .until(wake.map { max($0.timeIntervalSince(now()), 0) })
        }
    }

    /// Sleeps until something changes or `delay` passes, whichever is first.
    private nonisolated static func sleep(
        for delay: TimeInterval?, wokenBy wakes: AsyncStream<Void>, waking wake: AsyncStream<Void>.Continuation
    ) async {
        let timer = delay.map { delay in
            Task {
                try? await Task.sleep(for: .seconds(delay))
                if !Task.isCancelled { wake.yield() }
            }
        }
        for await _ in wakes { break }
        timer?.cancel()
    }

    private struct Job {
        var name: String
        var isLive: Bool
        /// Whether to read everything there is, or to stop at the last whole sentence because more is coming.
        var complete: Bool
    }

    /// Does the next piece of work, if there is one and nothing is in the way.
    private func step() async -> Next {
        let now = self.now()
        noteLiveTranscript(now)

        let (liveJob, deadline) = liveJob(now)
        guard let job = liveJob ?? backlog.first.map({ Job(name: $0, isLive: false, complete: true) }) else {
            refreshUnread()
            status = unreadBytes > 0 ? .waitingForMore : .upToDate
            return .wait(until: deadline)
        }
        refreshUnread()

        switch extractor.readiness() {
        case .ready:
            break
        case .notReady(let reason):
            status = .holding(.modelUnavailable(reason))
            return .wait(until: now + settings.recheck)
        case .unsupported(let reason):
            // That will not change while the app runs, so there is nothing to look again for.
            status = .holding(.modelUnsupported(reason))
            return .wait(until: nil)
        }
        if let hold = heat() {
            status = .holding(hold)
            return .wait(until: now + settings.recheck)
        }
        if let pause = notBefore, now < pause.date, pause.hold != nil || live.isTranscribing {
            status = pause.hold.map(Status.holding) ?? .reading
            return .wait(until: pause.date)
        }
        // A rest with nothing wrong is for the speech model's sake, so it ends when transcription does.
        notBefore = nil

        guard let record = record(for: job.name) else {
            hold(.trouble("The task list couldn't be read."))
            return .goOn
        }
        // Read what is waiting, off the main actor.
        let (offset, limit) = (record.checkedBytes, limit)
        let url = transcripts.directory.appending(path: job.name)
        let contextLimit = settings.contextLimit
        let window: TranscriptWindow
        do {
            window = try await Task.detached(priority: .utility) {
                // One byte more than a passage may hold shows whether there is more to come after it.
                try TranscriptWindow.read(url, from: offset, limit: limit + 1, contextLimit: contextLimit)
            }.value
        } catch {
            if FileManager.default.fileExists(atPath: url.path) {
                // It is there and cannot be read just now. Other transcripts go first, and it is tried again.
                if !job.isLive, backlog.count > 1 {
                    backlog.removeAll { $0 == job.name }
                    backlog.append(job.name)
                }
                hold(.trouble(error.localizedDescription))
            } else {
                forget(job)
            }
            return .goOn
        }
        guard !window.unread.isEmpty else {
            if offset > window.fileSize { move(record, to: window.fileSize) }
            finished(job)
            return .goOn
        }

        let cut = PassageCutter.cut(window.unread, limit: limit, complete: job.complete)
        let passage = String(decoding: window.unread.prefix(cut), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let isOnlyFragment = window.unread.count <= limit
            && PassageCutter.wordCount(window.unread.prefix(cut)) < settings.fewestWords
        if job.isLive, live.isTranscribing, cut == 0 || isOnlyFragment {
            // No whole sentence yet, or barely a word. It will be read along with whatever is said next.
            waitingToPass = seen?.bytes
            status = .waitingForMore
            return .goOn
        }
        guard cut > 0 else {
            // Transcription stopped while the file was being read. Next time round it is read to its end.
            return .goOn
        }
        guard !passage.isEmpty else {
            // Nothing but spacing between paragraphs.
            move(record, to: offset + cut)
            return .goOn
        }

        status = .reading
        let request = ExtractionRequest(
            passage: passage,
            context: window.context,
            knownTitles: Array(tasks(from: job.name).prefix(settings.knownTitles).map(\.title))
        )
        let started = self.now()
        let outcome = await attempt(request)
        if Task.isCancelled { return .goOn }

        switch outcome {
        case .found(let items):
            let found = TaskVetting.tasks(from: items, in: passage, context: window.context)
            // Words like "tomorrow" count from when they were said, which is not always when they are read.
            let spoken = record.marks.date(forByte: offset) ?? (job.isLive ? started : window.modified)
            do {
                try add(found, from: job.name, spoken: spoken, moving: record, to: offset + cut)
            } catch {
                undo()
                hold(.trouble(error.localizedDescription))
                break
            }
            failures = 0
            modelIsAnswering = true
            retryDelay = settings.firstRetry
            self.limit = settings.passageLimit
            if job.isLive {
                let moreArrived = seen.map { $0.name == job.name && $0.bytes > record.checkedBytes } ?? false
                unreadSince = moreArrived ? self.now() : nil
            } else if record.checkedBytes >= window.fileSize {
                finished(job)
            } else {
                backlogBytes[job.name] = window.fileSize - record.checkedBytes
            }
        case .stoodDown(let hold):
            notBefore = (self.now() + settings.recheck, hold)
        case .failed(ExtractionError.busy(let retryAfter)):
            hold(.modelBusy, until: retryAfter)
        case .failed(ExtractionError.tooLong), .failed(ExtractionError.rejected):
            await shrinkOrSkip(record, passageOf: cut, at: offset)
        case .timedOut:
            await failed(record, passageOf: cut, at: offset, holding: .modelBusy)
        case .failed(let error):
            await failed(record, passageOf: cut, at: offset, holding: .trouble(error.localizedDescription))
        }

        if live.isTranscribing {
            // Leave the device to the speech model for a while, however the request ended.
            // A slow request, which is what a loaded device looks like, earns a longer rest.
            let finished = self.now()
            let rested = finished + max(settings.shortestRest, finished.timeIntervalSince(started) * settings.restFactor)
            if (notBefore?.date ?? .distantPast) < rested { notBefore = (rested, notBefore?.hold) }
        }
        return .goOn
    }

    // MARK: - What to read

    /// Lists the saved transcripts that still have text to read, newest first, as at launch.
    /// False if they could not be listed.
    private func findUnreadTranscripts() async -> Bool {
        let store = transcripts
        guard
            let sizes = try? await Task.detached(priority: .utility, operation: { try store.fileSizes() }).value,
            let saved = try? context.fetch(FetchDescriptor<ExtractionProgress>())
        else {
            return false
        }
        for record in saved {
            if sizes[record.transcriptName] == nil, record.transcriptName != seen?.name {
                // Its transcript has been deleted.
                records[record.transcriptName] = nil
                context.delete(record)
            } else {
                records[record.transcriptName] = record
            }
        }
        try? context.save()
        countSkippedPassages()

        for (name, size) in sizes where name != seen?.name {
            let unread = size - (records[name]?.checkedBytes ?? 0)
            if unread > 0 { backlogBytes[name] = unread }
        }
        // File names begin with the date, so this puts the most recent first.
        backlog = backlogBytes.keys.sorted(by: >)
        return true
    }

    /// Keeps track of the transcript being written: which file it is, how long it has got, and when it last grew.
    private func noteLiveTranscript(_ now: Date) {
        let name = live.savedFile?.lastPathComponent
        if seen?.name != name {
            // A new transcript was started. What is left of the old one is read like any other saved transcript.
            if let seen, !backlog.contains(seen.name) {
                backlog.insert(seen.name, at: 0)
                backlogBytes[seen.name] = max(seen.bytes - (record(for: seen.name)?.checkedBytes ?? 0), 0)
            }
            seen = name.map { ($0, 0) }
            (unreadSince, lastGrowth, waitingToPass, unreadableUpTo) = (nil, nil, nil, nil)
            if let name {
                backlog.removeAll { $0 == name }
                backlogBytes[name] = nil
            }
        }
        guard let name, let seen, live.savedBytes > seen.bytes else { return }
        self.seen = (name, live.savedBytes)
        lastGrowth = now
        unreadSince = unreadSince ?? now

        guard let record = record(for: name) else { return }
        let notes = record.marks.count
        record.marks.note(bytes: live.savedBytes, at: now, spacing: settings.markSpacing)
        // A new note, at most one a minute, is saved straight away so that it survives the app being killed.
        if record.marks.count != notes { try? context.save() }
    }

    /// The live transcript as a job, if it has text that is ready to read. Otherwise, when to look again.
    private func liveJob(_ now: Date) -> (Job?, deadline: Date?) {
        guard let seen else { return (nil, nil) }
        if let unreadableUpTo, seen.bytes <= unreadableUpTo { return (nil, nil) }
        unreadableUpTo = nil
        let unread = seen.bytes - (record(for: seen.name)?.checkedBytes ?? 0)
        guard unread > 0 else { return (nil, nil) }
        guard live.isTranscribing else {
            return (Job(name: seen.name, isLive: true, complete: true), nil)
        }
        if let waitingToPass, seen.bytes <= waitingToPass { return (nil, nil) }
        waitingToPass = nil

        if unread >= limit {
            return (Job(name: seen.name, isLive: true, complete: false), nil)
        }
        // A pause in the talking is the natural moment: whatever was being said has been said.
        let quietAt = (lastGrowth ?? now) + settings.quietPeriod
        if now >= quietAt {
            return (Job(name: seen.name, isLive: true, complete: true), nil)
        }
        let waitedAt = (unreadSince ?? now) + settings.longestWait
        if now >= waitedAt {
            return (Job(name: seen.name, isLive: true, complete: false), nil)
        }
        return (nil, min(quietAt, waitedAt))
    }

    private func refreshUnread() {
        let readable = seen.flatMap { seen in unreadableUpTo.map { seen.bytes > $0 } } ?? true
        let liveUnread = readable ? seen.map { max($0.bytes - (record(for: $0.name)?.checkedBytes ?? 0), 0) } ?? 0 : 0
        let total = liveUnread + backlog.reduce(0) { $0 + (backlogBytes[$1] ?? 0) }
        if unreadBytes != total { unreadBytes = total }
    }

    /// Called when a transcript has nothing left to read.
    private func finished(_ job: Job) {
        if job.isLive {
            // The session says there is more than the file holds. Look again only once the session
            // reports more still, or this would go round and round.
            unreadableUpTo = seen?.bytes
            unreadSince = nil
        } else {
            backlog.removeAll { $0 == job.name }
            backlogBytes[job.name] = nil
        }
    }

    /// Called when a transcript's file has gone. Its bookmark goes too.
    private func forget(_ job: Job) {
        finished(job)
        guard let record = records.removeValue(forKey: job.name) else { return }
        context.delete(record)
        try? context.save()
        countSkippedPassages()
    }

    // MARK: - Asking the model

    private enum Outcome {
        case found([SpottedItem])
        /// The request was abandoned to make way for transcription.
        case stoodDown(Hold)
        /// The request was abandoned because it was taking too long.
        case timedOut
        case failed(any Error)
    }

    /// Runs one request away from the main actor, and gives up on it if it takes too long or the device gets hot.
    ///
    /// It does not wait for an abandoned request to wind up. One that never returns would otherwise
    /// stop the search for tasks for as long as the app runs.
    private func attempt(_ request: ExtractionRequest) async -> Outcome {
        let extractor = extractor
        let (outcomes, outcome) = AsyncStream.makeStream(of: Outcome.self, bufferingPolicy: .bufferingOldest(1))
        let work = Task.detached(priority: .utility) {
            do {
                outcome.yield(.found(try await extractor.spot(request)))
            } catch ExtractionError.timedOut {
                outcome.yield(.timedOut)
            } catch {
                outcome.yield(.failed(error))
            }
        }
        let deadline = now() + settings.requestTimeout
        let watch = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(settings.watchInterval))
                if Task.isCancelled { return }
                if let hold = heat() {
                    outcome.yield(.stoodDown(hold))
                } else if now() >= deadline {
                    outcome.yield(.timedOut)
                }
            }
        }
        defer {
            watch.cancel()
            work.cancel()
        }
        // Whichever comes first: the answer, or a reason to stop waiting for it.
        for await first in outcomes { return first }
        return .failed(CancellationError())
    }

    /// Whether the device is too hot to add the language model's work to the speech model's.
    private func heat() -> Hold? {
        switch thermalState() {
        case .critical: .deviceHot
        case .serious: live.isTranscribing ? .deviceHot : nil
        default: nil
        }
    }

    private func hold(_ hold: Hold, until retryAfter: Date? = nil) {
        let now = self.now()
        // The model's own estimate is used when it is believable.
        let suggested = retryAfter.flatMap { $0 > now && $0 < now + settings.longestRetry ? $0 : nil }
        notBefore = (suggested ?? now + retryDelay, hold)
        retryDelay = min(retryDelay * 2, settings.longestRetry)
    }

    /// For a request that failed without the model saying the passage was at fault. It is tried again,
    /// after longer and longer waits, and treated as the passage's fault only if it keeps happening.
    private func failed(_ record: ExtractionProgress, passageOf bytes: Int, at offset: Int, holding hold: Hold) async {
        failures += 1
        if failures >= settings.attempts {
            await shrinkOrSkip(record, passageOf: bytes, at: offset)
        }
        if notBefore?.hold == nil { self.hold(hold) }
    }

    /// For a passage the model will not read: tries half as much next time, and gives up on it once it is small.
    private func shrinkOrSkip(_ record: ExtractionProgress, passageOf bytes: Int, at offset: Int) async {
        failures = 0
        if bytes > settings.smallestPassage {
            limit = max(settings.smallestPassage, bytes / 2)
            return
        }
        // Before passing over anything, make sure it is this passage the model objects to. If it is turning
        // everything away, as it would after a change to the system, nothing is passed over on that account.
        if !modelIsAnswering {
            switch await attempt(ExtractionRequest(passage: settings.plainPassage)) {
            case .found:
                break
            case .stoodDown(let hold):
                notBefore = (now() + settings.recheck, hold)
                return
            case .failed(ExtractionError.busy(let retryAfter)):
                self.hold(.modelBusy, until: retryAfter)
                return
            case .timedOut:
                self.hold(.modelBusy)
                return
            case .failed:
                self.hold(.trouble("The language model isn't reading anything it is given."))
                return
            }
        }
        // The words stay in the transcript. Only the search for tasks passes over them.
        modelIsAnswering = false
        limit = settings.passageLimit
        record.skippedPassages += 1
        move(record, to: offset + bytes)
        countSkippedPassages()
    }

    // MARK: - Keeping what was found

    /// The bookmark for a transcript. Nil only if the store cannot be read, when nothing is assumed about it.
    private func record(for name: String) -> ExtractionProgress? {
        if let record = records[name] { return record }
        var descriptor = FetchDescriptor<ExtractionProgress>(predicate: #Predicate { $0.transcriptName == name })
        descriptor.fetchLimit = 1
        guard let found = try? context.fetch(descriptor) else { return nil }
        let record = found.first ?? {
            let record = ExtractionProgress(transcriptName: name)
            context.insert(record)
            return record
        }()
        records[name] = record
        return record
    }

    private func countSkippedPassages() {
        let total = records.values.reduce(0) { $0 + $1.skippedPassages }
        if skippedPassages != total { skippedPassages = total }
    }

    /// The tasks already found in a transcript, newest first.
    private func tasks(from name: String) -> [TaskItem] {
        var descriptor = FetchDescriptor<TaskItem>(
            predicate: #Predicate { $0.transcriptName == name },
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
        descriptor.fetchLimit = 200
        return (try? context.fetch(descriptor)) ?? []
    }

    /// Stores the tasks and moves the bookmark past the passage they came from, as one save.
    private func add(
        _ found: [FoundTask], from name: String, spoken: Date, moving record: ExtractionProgress, to offset: Int
    ) throws {
        // The same thing said again in the same conversation is one task. Said again another day, it is another.
        var titles = tasks(from: name)
            .filter { abs(($0.spokenAt ?? $0.createdAt).timeIntervalSince(spoken)) <= settings.repeatWindow }
            .map(\.title)
        for task in found where !titles.contains(where: { TaskTitles.match($0, task.title) }) {
            titles.append(task.title)
            context.insert(TaskItem(
                title: task.title,
                assignee: task.assignee,
                startDate: resolver.day(for: task.startWords, spoken: spoken, role: .start),
                dueDate: resolver.day(for: task.dueWords, spoken: spoken, role: .due),
                createdAt: now(),
                spokenAt: spoken,
                quote: task.quote,
                transcriptName: name
            ))
        }
        record.checkedBytes = offset
        record.marks.drop(through: offset)
        try context.save()
    }

    private func move(_ record: ExtractionProgress, to offset: Int) {
        record.checkedBytes = offset
        record.marks.drop(through: offset)
        do {
            try context.save()
        } catch {
            undo()
            hold(.trouble(error.localizedDescription))
        }
    }

    /// Throws away whatever a failed save left behind, so the next try starts from what is in the store.
    private func undo() {
        context.rollback()
        // A bookmark that had not been saved yet is gone with the rest, and is looked up afresh.
        records.removeAll()
        needsCatchUp = true
    }
}
