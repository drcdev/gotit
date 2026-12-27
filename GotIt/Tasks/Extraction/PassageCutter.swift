import Foundation

/// Decides where the next passage for the language model ends.
///
/// It works on the transcript file's bytes rather than on a string, so that the
/// count it returns is exactly how far to move the bookmark in the file,
/// whatever the text contains.
nonisolated enum PassageCutter {
    /// How many bytes from the start of `text` make up the next passage, or 0 to wait for more text.
    ///
    /// A passage ends after a whole sentence wherever it can, so that a task is not split across two requests.
    ///
    /// - Parameters:
    ///   - limit: The most bytes a passage may have.
    ///   - complete: Whether `text` is everything there is for now. When it is not, words after the last
    ///     whole sentence are left for next time.
    static func cut(_ text: [UInt8], limit: Int, complete: Bool) -> Int {
        guard !text.isEmpty, limit > 0 else { return 0 }
        if text.count <= limit, complete { return text.count }

        let window = text.prefix(limit)
        if let end = lastSentenceEnd(in: window) { return end }
        // Text that fits can wait for its sentence to finish. Text that is too long has to be cut somewhere.
        guard text.count > limit else { return 0 }
        if let space = window.lastIndex(where: isSpace), space > 0 { return space + 1 }

        // One enormous word. Step back so that a character is not cut in half,
        // or forward if stepping back would leave nothing.
        var end = limit
        while end > 0, isContinuation(text[end]) { end -= 1 }
        if end > 0 { return end }
        end = limit
        while end < text.count, isContinuation(text[end]) { end += 1 }
        return end
    }

    /// Whether a byte is the second or later byte of a character in UTF-8.
    private static func isContinuation(_ byte: UInt8) -> Bool {
        byte & 0xC0 == 0x80
    }

    static func wordCount(_ text: some Sequence<UInt8>) -> Int {
        var count = 0
        var inWord = false
        for byte in text {
            let space = isSpace(byte)
            if !space, !inWord { count += 1 }
            inWord = !space
        }
        return count
    }

    /// The position just past the last space that follows the end of a sentence or a paragraph.
    private static func lastSentenceEnd(in window: ArraySlice<UInt8>) -> Int? {
        var index = window.endIndex - 1
        while index > window.startIndex {
            defer { index -= 1 }
            guard isSpace(window[index]) else { continue }
            let isParagraphBreak = window[index] == newline && window[index - 1] == newline
            if isParagraphBreak || endsSentence(window, at: index) { return index + 1 }
        }
        return nil
    }

    /// The position just past the first space that follows the end of a sentence or a paragraph.
    static func firstSentenceEnd(in window: ArraySlice<UInt8>) -> Int? {
        window.indices.dropFirst().first { index in
            guard isSpace(window[index]) else { return false }
            let isParagraphBreak = window[index] == newline && window[index - 1] == newline
            return isParagraphBreak || endsSentence(window, at: index)
        }.map { $0 + 1 }
    }

    /// Whether the text before the space at `space` finishes a sentence.
    private static func endsSentence(_ window: ArraySlice<UInt8>, at space: Int) -> Bool {
        let text = window[..<space]
        // Closing quotes and brackets may follow the full stop.
        var end = text.endIndex
        while end > text.startIndex {
            if closers.contains(text[end - 1]) {
                end -= 1
            } else if end - text.startIndex >= 3, curlyClosers.contains(where: text[(end - 3)..<end].elementsEqual) {
                end -= 3
            } else {
                break
            }
        }
        guard end > text.startIndex else { return false }
        let last = end - 1
        // An ellipsis is three bytes in UTF-8.
        if last - text.startIndex >= 2, text[(last - 2)...last].elementsEqual([0xE2, 0x80, 0xA6]) { return true }
        guard terminators.contains(text[last]) else { return false }
        guard text[last] == fullStop else { return true }

        // A full stop also ends an abbreviation. "Dr. Patel" and "3 p.m. tomorrow" are not two sentences.
        let wordStart = text[..<last].lastIndex(where: isSpace).map { $0 + 1 } ?? text.startIndex
        if titles.contains(text[wordStart..<last].map { $0 | 0x20 }) { return false }
        if let next = window[space...].first(where: { !isSpace($0) }), (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(next) {
            return false
        }
        return true
    }

    static func isSpace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == newline || byte == 0x0D || byte == 0x09
    }

    private static let newline: UInt8 = 0x0A
    private static let fullStop = UInt8(ascii: ".")
    private static let terminators: Set<UInt8> = [fullStop, UInt8(ascii: "!"), UInt8(ascii: "?")]
    private static let closers: Set<UInt8> = [UInt8(ascii: "\""), UInt8(ascii: "'"), UInt8(ascii: ")"), UInt8(ascii: "]")]
    /// The curly closing quotes, double and single, as UTF-8.
    private static let curlyClosers: [[UInt8]] = [[0xE2, 0x80, 0x9D], [0xE2, 0x80, 0x99]]
    /// Words that a full stop follows without ending the sentence, in lower case.
    private static let titles: Set<[UInt8]> = Set(["dr", "mr", "mrs", "ms", "prof", "st", "vs"].map { Array($0.utf8) })
}

/// The part of a saved transcript that has not been read for tasks yet, with a little of what came before it.
nonisolated struct TranscriptWindow: Sendable {
    /// How long the whole file is, in bytes.
    var fileSize: Int
    /// The last sentence or two before the bookmark, to make sense of words like "that" and "it".
    var context: String
    /// The file's bytes from the bookmark on, up to the limit that was asked for.
    var unread: [UInt8]
    var modified: Date

    /// Reads up to `limit` bytes of `file` from `offset`, and up to `contextLimit` bytes before it.
    static func read(_ file: URL, from offset: Int, limit: Int, contextLimit: Int) throws -> TranscriptWindow {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let fileSize = Int(try handle.seekToEnd())
        let modified = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .now
        // A bookmark past the end means the file was replaced. There is nothing to read from there.
        guard offset >= 0, offset < fileSize, limit > 0 else {
            return TranscriptWindow(fileSize: fileSize, context: "", unread: [], modified: modified)
        }

        let contextStart = max(0, offset - max(contextLimit, 0))
        try handle.seek(toOffset: UInt64(contextStart))
        let before = try handle.read(upToCount: offset - contextStart) ?? Data()
        let unread = try handle.read(upToCount: limit) ?? Data()
        return TranscriptWindow(
            fileSize: fileSize,
            context: context(from: Array(before), startsAtFileStart: contextStart == 0),
            unread: Array(unread),
            modified: modified
        )
    }

    /// The text in `bytes`, which may begin mid-word or even mid-character, from its first whole sentence on.
    static func context(from bytes: [UInt8], startsAtFileStart: Bool) -> String {
        var text = bytes[...]
        if !startsAtFileStart {
            if let sentence = PassageCutter.firstSentenceEnd(in: text), sentence < text.endIndex {
                text = text[sentence...]
            } else if let space = text.firstIndex(where: PassageCutter.isSpace) {
                // No sentence starts in here, so settle for the first whole word.
                text = text[(space + 1)...]
            } else {
                return ""
            }
        }
        return String(decoding: text, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
