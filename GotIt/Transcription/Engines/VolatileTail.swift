import CoreMedia

/// Tracks the unconfirmed results of a `SpeechAnalyzer` module by audio time range.
///
/// A module may revise only part of what it has guessed so far, so each
/// volatile result replaces just the earlier guesses its range overlaps.
nonisolated struct VolatileTail {
    private var entries: [(range: CMTimeRange, text: String)] = []

    var text: String {
        entries.map(\.text).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Records a volatile result, replacing earlier guesses for the same audio.
    mutating func revise(_ range: CMTimeRange, with text: String) {
        entries.removeAll { Self.overlap($0.range, range) }
        let index = entries.firstIndex { $0.range.start > range.start } ?? entries.endIndex
        entries.insert((range, text), at: index)
    }

    /// Drops guesses for audio that a final result now covers.
    mutating func finalize(_ range: CMTimeRange) {
        entries.removeAll { $0.range.start < range.end }
    }

    private static func overlap(_ a: CMTimeRange, _ b: CMTimeRange) -> Bool {
        // Zero-length ranges at the same instant still describe the same audio.
        a.start == b.start || (a.start < b.end && b.start < a.end)
    }
}
