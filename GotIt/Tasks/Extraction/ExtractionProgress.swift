import Foundation
import SwiftData

/// How far into one saved transcript the search for tasks has got.
///
/// This is the bookmark that makes the search safe to interrupt. It only moves
/// forward in the same save that stores the tasks found up to that point, so
/// whatever happens to a request, the text it covered is either done or still
/// waiting to be read. The transcript itself is never touched.
@Model
final class ExtractionProgress {
    /// The transcript's file name, which is what identifies it between launches.
    @Attribute(.unique) var transcriptName: String
    /// How many bytes from the start of the file have been read for tasks.
    var checkedBytes: Int
    /// When the text not yet read was written, oldest first.
    var marks: [TimeMark]
    /// Passages that were given up on because the model would not read them.
    var skippedPassages: Int

    init(transcriptName: String, checkedBytes: Int = 0, marks: [TimeMark] = [], skippedPassages: Int = 0) {
        self.transcriptName = transcriptName
        self.checkedBytes = checkedBytes
        self.marks = marks
        self.skippedPassages = skippedPassages
    }
}

/// A note that a transcript's file had grown to `bytes` by `date`.
///
/// "Tomorrow" means the day after the words were said, which may be long before
/// they are read: the model can be unavailable for hours. These notes keep the
/// time alongside the text until it has been read.
nonisolated struct TimeMark: Codable, Equatable, Sendable {
    var bytes: Int
    var date: Date
}

extension [TimeMark] {
    /// Records that the file has reached `bytes`. Notes closer together than `spacing` are merged,
    /// so hours of unread text cost a few hundred notes rather than one per sentence.
    nonisolated mutating func note(bytes: Int, at date: Date, spacing: TimeInterval) {
        if let last, bytes <= last.bytes { return }
        if let last, date.timeIntervalSince(last.date) < spacing {
            self[count - 1].bytes = bytes
        } else {
            append(TimeMark(bytes: bytes, date: date))
        }
    }

    /// When the text at `offset` was written, if that was noted.
    nonisolated func date(forByte offset: Int) -> Date? {
        first { $0.bytes > offset }?.date
    }

    /// Forgets the notes for text that has now been read.
    nonisolated mutating func drop(through offset: Int) {
        removeAll { $0.bytes <= offset }
    }
}
