import Foundation

/// A transcript that has been saved to a file.
nonisolated struct SavedTranscript: Identifiable, Hashable, Sendable {
    let url: URL
    /// When the first words were transcribed.
    let started: Date
    /// The opening words, for telling transcripts apart in a list.
    let preview: String

    var id: URL { url }
}

/// Keeps transcripts on the device as plain text files, one file per transcript.
nonisolated struct TranscriptStore: Sendable {
    let directory: URL

    /// The app's own transcripts, in its Documents folder.
    static let standard = TranscriptStore(
        directory: URL.documentsDirectory.appending(path: "Transcripts", directoryHint: .isDirectory)
    )

    private static let fileExtension = "txt"
    /// How much of each file is read to make its preview.
    private static let previewBytes = 400
    private static let previewLength = 140

    /// Every saved transcript, newest first.
    func all() throws -> [SavedTranscript] {
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.creationDateKey],
                options: .skipsHiddenFiles
            )
        } catch CocoaError.fileReadNoSuchFile {
            // Nothing has been saved yet.
            return []
        }
        return try files
            .filter { $0.pathExtension == Self.fileExtension }
            .map { url in
                let started = try url.resourceValues(forKeys: [.creationDateKey]).creationDate ?? .distantPast
                return SavedTranscript(url: url, started: started, preview: try preview(of: url))
            }
            .sorted { ($0.started, $0.url.lastPathComponent) > ($1.started, $1.url.lastPathComponent) }
    }

    /// How long each saved transcript is in bytes, by file name.
    func fileSizes() throws -> [String: Int] {
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.fileSizeKey],
                options: .skipsHiddenFiles
            )
        } catch CocoaError.fileReadNoSuchFile {
            return [:]
        }
        var sizes: [String: Int] = [:]
        for url in files where url.pathExtension == Self.fileExtension {
            sizes[url.lastPathComponent] = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        }
        return sizes
    }

    func text(of transcript: SavedTranscript) throws -> String {
        try String(contentsOf: transcript.url, encoding: .utf8)
    }

    func delete(_ transcript: SavedTranscript) throws {
        try FileManager.default.removeItem(at: transcript.url)
    }

    /// Creates an empty file for a transcript that starts at `started`.
    func createFile(started: Date = .now) throws -> URL {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)

        let name = "Transcript " + Self.fileNameDate.string(from: started)
        var url = directory.appending(path: name).appendingPathExtension(Self.fileExtension)
        var attempt = 2
        while manager.fileExists(atPath: url.path) {
            url = directory.appending(path: "\(name) \(attempt)").appendingPathExtension(Self.fileExtension)
            attempt += 1
        }
        // The default file protection is kept on purpose: it allows writing while
        // the device is locked, which a long session with the screen off needs.
        guard manager.createFile(atPath: url.path, contents: nil, attributes: [.creationDate: started]) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSURLErrorKey: url])
        }
        return url
    }

    private func preview(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: Self.previewBytes) ?? Data()
        // Reading a fixed number of bytes can cut the last character in half.
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: ["\u{FFFD}"])
        let words = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return String(words.prefix(Self.previewLength))
    }

    private static var fileNameDate: DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return formatter
    }
}

/// Appends a growing transcript to its file, writing only what is new each time.
///
/// Settled text never changes once it is in a `Transcript`, so the file can be
/// extended in place. That keeps the cost of saving constant however long the
/// session runs, and leaves everything already written safe if the app is killed.
nonisolated struct TranscriptFileWriter {
    let url: URL

    /// How many bytes this writer has put in the file, which is the file's length.
    private(set) var savedBytes = 0
    private var savedParagraphs = 0
    /// How many UTF-8 bytes of the last saved paragraph are in the file.
    private var savedBytesOfLast = 0

    init(url: URL) {
        self.url = url
    }

    /// Appends the settled text that `transcript` has gained since the last successful save.
    mutating func save(_ transcript: Transcript) throws {
        let paragraphs = transcript.paragraphs
        guard savedParagraphs <= paragraphs.count else { return }

        var addition = ""
        if savedParagraphs > 0 {
            let growing = paragraphs[savedParagraphs - 1].text.utf8.dropFirst(savedBytesOfLast)
            addition += String(decoding: growing, as: UTF8.self)
        }
        for (index, paragraph) in paragraphs.enumerated().dropFirst(savedParagraphs) {
            addition += (index == 0 ? "" : "\n\n") + paragraph.text
        }
        guard !addition.isEmpty else { return }

        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(addition.utf8))

        savedBytes += addition.utf8.count
        savedParagraphs = paragraphs.count
        savedBytesOfLast = paragraphs.last?.text.utf8.count ?? 0
    }
}
