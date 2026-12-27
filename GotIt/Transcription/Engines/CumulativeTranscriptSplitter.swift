import Foundation

/// Turns an engine's ever-growing running transcript into incremental updates.
///
/// Some models only append to their transcript and never go back to change it.
/// They do emit words in pieces, though, so the last word is held back as
/// volatile until whitespace follows it, and everything before it is final.
nonisolated struct CumulativeTranscriptSplitter {
    /// UTF-8 length of the prefix already reported as final.
    private var settled = 0
    private var lastVolatile = ""

    /// Returns what changed since the previous transcript, or `nil` if nothing did.
    mutating func update(_ cumulative: String) -> TranscriptionUpdate? {
        let pending = unsettled(cumulative)
        let wordStart = pending.lastIndex(where: \.isWhitespace).map(pending.index(after:)) ?? pending.startIndex
        let update = TranscriptionUpdate(
            finalized: String(pending[..<wordStart]),
            volatile: String(pending[wordStart...])
        )
        guard !update.finalized.isEmpty || update.volatile != lastVolatile else { return nil }
        settled += update.finalized.utf8.count
        lastVolatile = update.volatile
        return update
    }

    /// Reports everything left as final, for when the audio has ended.
    mutating func finish(_ cumulative: String) -> TranscriptionUpdate {
        let update = TranscriptionUpdate(finalized: String(unsettled(cumulative)))
        settled += update.finalized.utf8.count
        lastVolatile = ""
        return update
    }

    private func unsettled(_ cumulative: String) -> Substring {
        let utf8 = cumulative.utf8
        let start = utf8.index(utf8.startIndex, offsetBy: settled, limitedBy: utf8.endIndex) ?? utf8.endIndex
        return cumulative[start...]
    }
}
