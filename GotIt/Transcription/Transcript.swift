import Foundation

/// One step of progress from a transcription engine.
///
/// Engines revise their recent guesses as more audio arrives. `volatile` is the
/// engine's complete current guess for everything it has not yet committed to,
/// and replaces the previous guess wholesale. `finalized` is text the engine
/// will not change again.
nonisolated struct TranscriptionUpdate: Equatable, Sendable {
    var finalized: String = ""
    var volatile: String = ""
    /// Seconds of audio the engine never heard, lost since its previous update.
    var missedAudio: TimeInterval = 0
}

/// The text shown on screen: settled paragraphs plus a still-changing tail.
///
/// Settled text is split into paragraphs so that a session lasting hours only
/// ever re-lays-out its last paragraph, not the whole transcript.
nonisolated struct Transcript: Equatable, Sendable {
    struct Paragraph: Identifiable, Equatable, Sendable {
        let id: Int
        var text: String
        /// A remark from the app, such as a gap in the audio, rather than something that was said.
        var isNote = false
    }

    /// A paragraph that has reached this many UTF-8 bytes ends at its next sentence boundary.
    static let softParagraphLimit = 480

    private(set) var paragraphs: [Paragraph] = []
    /// The engine's current unconfirmed guess. Replaced on every update.
    private(set) var volatileText = ""
    private var breakPending = false

    var isEmpty: Bool { paragraphs.isEmpty && volatileText.isEmpty }

    /// Whether the volatile tail belongs after the last paragraph or starts one of its own.
    var volatileContinuesLastParagraph: Bool {
        !paragraphs.isEmpty && !breakPending && !lastParagraphIsFull
    }

    var plainText: String {
        var parts = paragraphs.map(\.text)
        if !volatileText.isEmpty {
            if volatileContinuesLastParagraph, let last = parts.popLast() {
                parts.append(last + " " + volatileText)
            } else {
                parts.append(volatileText)
            }
        }
        return parts.joined(separator: "\n\n")
    }

    mutating func apply(_ update: TranscriptionUpdate) {
        appendFinalized(update.finalized)
        volatileText = Self.normalized(update.volatile)
    }

    /// Makes the next finalized text start a new paragraph, e.g. after a pause in listening.
    mutating func startNewParagraph() {
        breakPending = !paragraphs.isEmpty
    }

    /// Adds a remark from the app as a paragraph of its own.
    mutating func addNote(_ text: String) {
        paragraphs.append(Paragraph(id: nextID, text: text, isNote: true))
        breakPending = true
    }

    /// Keeps whatever the engine was still unsure about when it stopped, rather than dropping it.
    mutating func commitVolatile() {
        let leftover = volatileText
        volatileText = ""
        appendFinalized(leftover)
    }

    mutating func clear() {
        self = Transcript()
    }

    private var lastParagraphIsFull: Bool {
        guard let last = paragraphs.last else { return false }
        return last.text.utf8.count >= Self.softParagraphLimit && Self.endsSentence(last.text)
    }

    private mutating func appendFinalized(_ raw: String) {
        let text = Self.normalized(raw)
        guard !text.isEmpty else { return }
        if volatileContinuesLastParagraph {
            paragraphs[paragraphs.count - 1].text += " " + text
        } else {
            paragraphs.append(Paragraph(id: nextID, text: text))
            breakPending = false
        }
    }

    private var nextID: Int { (paragraphs.last?.id ?? -1) + 1 }

    private static func normalized(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func endsSentence(_ text: String) -> Bool {
        guard let last = text.last(where: { !"\"”’)]".contains($0) }) else { return false }
        return ".!?…".contains(last)
    }
}
