import Foundation

/// What the language model is asked to look at.
nonisolated struct ExtractionRequest: Equatable, Sendable {
    /// The stretch of transcript to find tasks in.
    var passage: String
    /// What was said just before it. It helps make sense of the passage and is not searched for tasks.
    var context = ""
    /// Tasks already found in this transcript, so that a recap does not list them again.
    var knownTitles: [String] = []
}

/// Something in a passage that sounded like a thing to do, as the model reported it.
///
/// The model labels each one rather than deciding what to leave out, because it is
/// better at saying "that already happened" than at staying silent about it.
nonisolated struct SpottedItem: Equatable, Sendable {
    enum Kind: String, CaseIterable, Sendable {
        /// Someone said they will do it.
        case commitment
        /// Someone was asked or told to do it.
        case request
        /// It has to be done, and nobody took it.
        case need
        case alreadyDone
        /// A wish, a maybe, or something nobody decided on.
        case idea
        case notATask

        var isSomethingToDo: Bool {
            self == .commitment || self == .request || self == .need
        }
    }

    /// The words from the passage that state it.
    var quote: String
    var kind: Kind
    var assignee = ""
    var title: String
    /// The words that say when it is due, as they were spoken.
    var dueWords = ""
    /// The words that say when work starts, as they were spoken.
    var startWords = ""
}

nonisolated enum ExtractorReadiness: Equatable, Sendable {
    case ready
    /// It cannot be used at the moment, for the reason given, but may be later.
    case notReady(String)
    /// This device cannot run it at all.
    case unsupported(String)
}

nonisolated enum ExtractionError: Error, Equatable {
    /// The model cannot take a request right now. `retryAfter` is when it expects to, if it said.
    case busy(retryAfter: Date?)
    /// The passage and the instructions do not fit in what the model can read at once.
    case tooLong
    /// The model would not read the passage, or its answer could not be used.
    /// Asking again with the same passage gives the same result.
    case rejected(String)
    /// The model took too long over the request and gave up on it.
    case timedOut
}

/// Finds things to do in a passage of transcript.
nonisolated protocol TaskExtractor: Sendable {
    func readiness() -> ExtractorReadiness

    /// Everything in the passage that sounds like something to do, each labelled with what kind of thing it is.
    func spot(_ request: ExtractionRequest) async throws -> [SpottedItem]
}

nonisolated enum Assignee {
    /// Who a task is for when the speaker took it on. Without telling voices apart, that is whoever was talking.
    static let me = "Me"
}

// MARK: - Checking the model's answer

/// A task that has been checked against the passage it came from.
nonisolated struct FoundTask: Equatable, Sendable {
    var title: String
    var assignee = ""
    var dueWords = ""
    var startWords = ""
    var quote = ""
}

/// Keeps what the model reported only where the passage backs it up.
///
/// A small model sometimes attaches a person or a date that nobody said. Every
/// fact it reports is looked up in the passage, and dropped if it is not there.
nonisolated enum TaskVetting {
    static func tasks(from items: [SpottedItem], in passage: String, context: String = "") -> [FoundTask] {
        let said = words(in: passage)
        let background = words(in: context)
        var tasks: [FoundTask] = []

        for item in items where item.kind.isSomethingToDo {
            let title = tidied(item.title)
            let quote = item.quote.trimmingCharacters(in: .whitespacesAndNewlines)
            // An item whose quote is not in the passage was not found there.
            guard !title.isEmpty, isQuoted(quote, in: said) else { continue }
            guard !tasks.contains(where: { TaskTitles.match($0.title, title) }) else { continue }

            var task = FoundTask(title: title, quote: quote)
            task.assignee = assignee(item.assignee, mentionedIn: said + background)
            // The words for a date can sit in the sentence before the one that was quoted.
            if contains(said, words(in: item.dueWords)) { task.dueWords = item.dueWords }
            if contains(said, words(in: item.startWords)), item.startWords != item.dueWords {
                // The model files "I'll do it tomorrow" under either heading. It is a start only
                // when someone spoke of starting; otherwise it is when the thing will be done.
                if speaksOfStarting(quote) || speaksOfStarting(item.startWords) {
                    task.startWords = item.startWords
                } else if task.dueWords.isEmpty {
                    task.dueWords = item.startWords
                }
            }
            tasks.append(task)
        }
        return tasks
    }

    /// Whether the model's quote is in the passage, allowing for it having dropped or mended a word or two.
    private static func isQuoted(_ quote: String, in said: [Substring]) -> Bool {
        let quoted = words(in: quote)
        guard !quoted.isEmpty else { return false }
        if contains(said, quoted) { return true }
        // Otherwise most of its words have to be there in the same order and in one place.
        // Common words scattered about the passage do not make a quote.
        guard quoted.count >= 4 else { return false }
        let needed = Int((Double(quoted.count) * 0.8).rounded(.up))
        let openers = Set(quoted.prefix(quoted.count - needed + 1))
        // Where the model left words out, what it quoted was spread over more of the passage than its own length.
        let reach = quoted.count * 2
        return said.indices.contains { start in
            openers.contains(said[start])
                && wordsInOrder(quoted, said[start..<min(start + reach, said.count)]) >= needed
        }
    }

    /// How many words of `phrase` appear in `text` in the same order: the longest common subsequence.
    private static func wordsInOrder(_ phrase: [Substring], _ text: ArraySlice<Substring>) -> Int {
        var best = [Int](repeating: 0, count: phrase.count + 1)
        for word in text {
            var diagonal = 0
            for index in phrase.indices {
                let above = best[index + 1]
                best[index + 1] = phrase[index] == word ? diagonal + 1 : max(above, best[index])
                diagonal = above
            }
        }
        return best[phrase.count]
    }

    private static func assignee(_ raw: String, mentionedIn said: [Substring]) -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let spoken = words(in: name)
        guard !spoken.isEmpty else { return "" }
        if spoken.allSatisfy(firstPerson.contains) { return Assignee.me }
        if spoken.contains(where: nobodyInParticular.contains) { return "" }
        return contains(said, spoken) ? name : ""
    }

    private static func speaksOfStarting(_ text: String) -> Bool {
        words(in: text).contains { word in startingWords.contains { word.hasPrefix($0) } }
    }

    /// A title as it should appear in the list: capitalised, and without a full stop.
    private static func tidied(_ title: String) -> String {
        var title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = title.last, ".;,".contains(last) { title.removeLast() }
        return title.prefix(1).uppercased() + title.dropFirst()
    }

    static func words(in text: String) -> [Substring] {
        text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
    }

    /// Whether `phrase` appears in `text`, word for word and in order. An empty phrase does not.
    private static func contains(_ text: [Substring], _ phrase: [Substring]) -> Bool {
        guard !phrase.isEmpty, text.count >= phrase.count else { return false }
        return (0...(text.count - phrase.count)).contains { text[$0...].starts(with: phrase) }
    }

    /// The beginnings of words that mean work getting under way: "start", "starting", "begins", "kick off".
    private static let startingWords = ["start", "begin", "kick", "commenc"]
    private static let firstPerson: Set<Substring> = ["me", "i", "myself", "my", "mine"]
    private static let nobodyInParticular: Set<Substring> = [
        "someone", "somebody", "anyone", "anybody", "everyone", "everybody", "nobody", "none", "unknown",
        "we", "us", "they", "them", "you", "team", "speaker", "unassigned", "unspecified",
    ]
}

/// Tells whether two task titles describe the same thing.
nonisolated enum TaskTitles {
    /// True when the titles share nearly all of their meaningful words, as "Chase legal on the pricing
    /// sign-off" and "Chase legal for pricing sign-off" do.
    static func match(_ first: String, _ second: String) -> Bool {
        let (a, b) = (meaningfulWords(in: first), meaningfulWords(in: second))
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a == b { return true }
        let shared = a.intersection(b).count
        // One title may be a fuller version of the other, as long as there is enough to go on and the
        // fuller one does not name anyone or anything new. "Send the invoice to Globex" is not "Send the invoice".
        if shared == min(a.count, b.count), shared >= 2 {
            let (fuller, added) = a.count > b.count ? (first, a.subtracting(b)) : (second, b.subtracting(a))
            return added.isDisjoint(with: names(in: fuller))
        }
        return Double(shared) / Double(a.union(b).count) >= 0.75
    }

    /// The words of a title that are written as names: capitalised, and not just for starting it.
    private static func names(in title: String) -> Set<Substring> {
        let words = title.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).dropFirst()
        return Set(words.filter { $0.first?.isUppercase == true }.map { Substring($0.lowercased()) })
    }

    private static func meaningfulWords(in title: String) -> Set<Substring> {
        Set(TaskVetting.words(in: title)).subtracting(fillers)
    }

    private static let fillers: Set<Substring> = [
        "a", "an", "the", "to", "of", "for", "on", "in", "at", "with", "and", "or", "up", "out", "about",
        "from", "by", "it", "that", "this", "their", "his", "her", "my", "our", "your",
    ]
}
