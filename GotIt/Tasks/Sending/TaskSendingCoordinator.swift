import Foundation
import Network
import Observation
import SwiftData
import Synchronization

/// Sends reviewed tasks to the connected task manager, one at a time, and keeps track of what became of each.
///
/// Nothing leaves the device until a person has marked it reviewed. After that:
///
/// - **A task is not lost.** It stays on the list, marked as waiting, until the task manager has
///   answered that it has it. No network, a server that is down, a locked device: all of them mean
///   later, not never.
/// - **A task is not sent twice.** That it is about to be sent is saved before the request goes out.
///   If no answer comes back, because the connection dropped or the app was closed, the task manager
///   is asked whether it arrived before it is sent again. Where a task manager cannot be asked, the
///   task waits for the person to say.
/// - **One problem does not hold up the rest.** A task the task manager will not take is set aside
///   with the reason, and the others go on.
@Observable
final class TaskSendingCoordinator {
    enum Status: Equatable {
        /// Nothing is being sent, and nothing is in the way.
        case idle
        case sending
        /// Something went wrong that may put itself right. It will be tried again without being asked.
        case waiting(String)
        /// Nothing will be sent until something changes.
        case stopped(Stop)
    }

    enum Stop: Equatable {
        /// The task manager turned the access token away.
        case unauthorized
        /// The address, the server's settings or the choice of tool is wrong.
        case setup(String)
        /// The access token cannot be read while the device is locked.
        case locked
    }

    nonisolated struct Timing: Sendable {
        /// How long to wait after a try that could not get through. Doubles each time, up to `longestRetry`.
        var firstRetry: TimeInterval = 10
        var longestRetry: TimeInterval = 900
        /// How often to look again while the device is locked or the list cannot be saved.
        var recheck: TimeInterval = 30
    }

    private(set) var status = Status.idle
    /// The task being sent at the moment.
    private(set) var sendingID: PersistentIdentifier?

    @ObservationIgnored private let settings: TaskManagerSettings
    @ObservationIgnored private let context: ModelContext
    @ObservationIgnored private let sender: any TaskSender
    @ObservationIgnored private let timing: Timing
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private let locale: Locale
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let wakes: AsyncStream<Void>
    @ObservationIgnored private let wakeContinuation: AsyncStream<Void>.Continuation

    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var watcher: Task<Void, Never>?
    @ObservationIgnored private var network: NWPathMonitor?
    @ObservationIgnored private var stop: Stop?
    /// No request starts before this.
    @ObservationIgnored private var notBefore: (date: Date, why: String)?
    @ObservationIgnored private var retryDelay: TimeInterval
    /// Tasks that were sent without an answer and cannot be checked on. They wait for the person.
    @ObservationIgnored private var undecided: Set<PersistentIdentifier> = []
    /// Set by `sendNow`, for a connection that does not send by itself: everything waiting goes, once.
    @ObservationIgnored private var isSendingOnRequest = false

    /// - Parameter container: Where tasks are kept. The coordinator works in the same context as the list
    ///   on screen, so that a task marked reviewed there is the same task, in the same state, here.
    init(
        settings: TaskManagerSettings,
        container: ModelContainer,
        sender: any TaskSender,
        timing: Timing = Timing(),
        calendar: Calendar = .current,
        locale: Locale = .current,
        now: @escaping () -> Date = { .now }
    ) {
        self.settings = settings
        self.context = container.mainContext
        self.sender = sender
        self.timing = timing
        self.calendar = calendar
        self.locale = locale
        self.now = now
        retryDelay = timing.firstRetry
        (wakes, wakeContinuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    isolated deinit {
        loop?.cancel()
        watcher?.cancel()
        network?.cancel()
    }

    /// Starts sending whatever is waiting, including anything left over from the last time the app ran.
    func start() {
        guard loop == nil else { return }
        let (settings, wakes, wake) = (settings, wakes, wakeContinuation)
        watcher = Task { [weak self] in
            // A different task manager, a new token, or none at all starts everything afresh.
            for await _ in Observations({ settings.changes }) {
                self?.forgetTrouble()
                wake.yield()
            }
        }
        watchNetwork()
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

    // MARK: - What the person does

    /// Call when a task has been reviewed, changed or deleted.
    func tasksChanged() {
        wakeContinuation.yield()
    }

    /// Call when the app comes forward. Whatever was in the way may have been put right in the meantime,
    /// except a token the server turned away, which is not tried again until it has been replaced.
    func appBecameActive() {
        if stop != .unauthorized { stop = nil }
        notBefore = nil
        wakeContinuation.yield()
    }

    /// Tries again now, whatever stopped it.
    func retry() {
        forgetTrouble()
        wakeContinuation.yield()
    }

    /// Sends everything that is waiting, for a connection that is set not to send by itself.
    func sendNow() {
        isSendingOnRequest = true
        retry()
    }

    /// Sends a task again, on the person's say-so: one the task manager would not take,
    /// or one that may or may not have arrived.
    func sendAgain(_ task: TaskItem) {
        task.sendStartedAt = nil
        task.sendProblem = nil
        undecided.remove(task.persistentModelID)
        try? context.save()
        retry()
    }

    /// Records that a task did arrive, on the person's say-so, so that it is not sent again.
    func markSent(_ task: TaskItem) {
        task.sentAt = now()
        task.sentTo = settings.connection?.name
        task.sendStartedAt = nil
        task.sendProblem = nil
        undecided.remove(task.persistentModelID)
        try? context.save()
        wakeContinuation.yield()
    }

    /// Whether a task was sent with no answer and is waiting for the person to say what to do.
    func isUndecided(_ task: TaskItem) -> Bool {
        undecided.contains(task.persistentModelID)
    }

    // MARK: - Loop

    private enum Pause {
        case none
        /// Until something changes, or for this long at most.
        case until(TimeInterval?)
    }

    private func forgetTrouble() {
        stop = nil
        notBefore = nil
        retryDelay = timing.firstRetry
        undecided.removeAll()
    }

    private func work() async -> Pause {
        // Something from the last pass that could not be saved is saved before anything else is sent.
        guard save() else {
            status = .waiting("The task list couldn't be saved.")
            return .until(timing.recheck)
        }
        guard let connection = settings.connection else {
            status = .idle
            return .until(nil)
        }
        let ready = waitingTasks().filter { $0.sendProblem == nil && !undecided.contains($0.persistentModelID) }
        guard let task = ready.first, connection.sendsWhenReviewed || isSendingOnRequest else {
            if ready.isEmpty { isSendingOnRequest = false }
            status = stop.map(Status.stopped) ?? .idle
            return .until(nil)
        }
        if let stop {
            status = .stopped(stop)
            return .until(stop == .locked ? timing.recheck : nil)
        }
        if let pause = notBefore, now() < pause.date {
            status = .waiting(pause.why)
            return .until(pause.date.timeIntervalSince(now()))
        }
        notBefore = nil

        let token: String?
        do {
            token = try settings.token()
        } catch {
            stop = switch error {
            case .locked: .locked
            case .failed(let why): .setup(why)
            }
            return .none
        }

        // Saved first: if the app is closed before the answer comes, the task is known to be in doubt.
        let earlier = task.sendStartedAt
        let key = task.sendKey ?? UUID().uuidString
        let outgoing = OutgoingTask(
            task, key: key, includesQuote: connection.includesQuote, calendar: calendar, locale: locale
        )
        task.sendKey = key
        task.sendStartedAt = earlier ?? now()
        guard save() else {
            task.sendStartedAt = earlier
            status = .waiting("The task list couldn't be saved.")
            return .until(timing.recheck)
        }

        status = .sending
        sendingID = task.persistentModelID
        let result = await sender.send(outgoing, to: connection, token: token, unansweredSince: earlier)
        sendingID = nil
        // It may have been deleted while it was on its way. There is nothing left to record it on.
        guard !task.isDeleted, task.modelContext != nil else { return .none }

        switch result {
        case .sent(let remoteID):
            task.sentAt = now()
            task.sentTo = connection.name
            task.remoteID = remoteID
            task.sendStartedAt = nil
            task.sendProblem = nil
            retryDelay = timing.firstRetry
        case .rejected(let why):
            task.sendProblem = why
            task.sendStartedAt = earlier
        case .blocked(let block):
            task.sendStartedAt = earlier
            stop = switch block {
            case .unauthorized: .unauthorized
            case .setup(let why): .setup(why)
            }
        case .later(let why, let retryAfter):
            task.sendStartedAt = earlier
            wait(why, for: retryAfter)
        case .unanswered(let why):
            // The mark stays, so that the next try asks the task manager before sending again.
            wait(why, for: nil)
        case .unconfirmed:
            undecided.insert(task.persistentModelID)
        }
        _ = save()
        return .none
    }

    private func wait(_ why: String, for retryAfter: TimeInterval?) {
        notBefore = (now() + max(retryAfter ?? 0, retryDelay), why)
        retryDelay = min(retryDelay * 2, timing.longestRetry)
    }

    /// Reviewed tasks the task manager is not yet known to have, in the order they were reviewed.
    private func waitingTasks() -> [TaskItem] {
        let descriptor = FetchDescriptor<TaskItem>(
            predicate: #Predicate { $0.reviewedAt != nil && $0.sentAt == nil && !$0.isDone },
            sortBy: [SortDescriptor(\.reviewedAt), SortDescriptor(\.createdAt)]
        )
        return (try? context.fetch(descriptor)) ?? []
    }

    private func save() -> Bool {
        guard context.hasChanges else { return true }
        return (try? context.save()) != nil
    }

    /// Sleeps until something changes or `delay` passes, whichever is first.
    private nonisolated static func sleep(
        for delay: TimeInterval?, wokenBy wakes: AsyncStream<Void>, waking wake: AsyncStream<Void>.Continuation
    ) async {
        let timer = delay.map { delay in
            Task {
                try? await Task.sleep(for: .seconds(max(delay, 0)))
                if !Task.isCancelled { wake.yield() }
            }
        }
        for await _ in wakes { break }
        timer?.cancel()
    }

    /// Tries again as soon as the network comes back, without waiting out the rest of a delay.
    private func watchNetwork() {
        let monitor = NWPathMonitor()
        let wasOnline = Mutex<Bool?>(nil)
        monitor.pathUpdateHandler = { [weak self] path in
            let isOnline = path.status == .satisfied
            let cameBack = wasOnline.withLock { was in
                defer { was = isOnline }
                return was == false && isOnline
            }
            guard cameBack else { return }
            Task { @MainActor in self?.networkCameBack() }
        }
        monitor.start(queue: .global(qos: .utility))
        network = monitor
    }

    private func networkCameBack() {
        notBefore = nil
        retryDelay = timing.firstRetry
        wakeContinuation.yield()
    }
}
