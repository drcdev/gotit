import AVFAudio
import Foundation
import Testing
@testable import GotIt

/// Two minutes of a made-up meeting, as text and as a recording of a synthetic voice reading that text.
///
/// It has things to do with people and dates attached, and also what should be left alone:
/// small talk, an idea that gets parked, and something already done.
nonisolated enum MeetingSample {
    static let text = """
        All right, let's get started. Thanks everyone for joining. The main thing today is the conference in May. \
        We've got the booth confirmed, which is great, and the banner artwork came back from the printer last week \
        and it looks really good.

        The thing we haven't sorted out is travel. Elena, could you get quotes for flights and the hotel block by \
        next Wednesday? We need about eight rooms. Sure, I'll start on that this afternoon. Perfect.

        On the demo, the build is still crashing on the older tablets. Raj thinks it's a memory issue. Yeah, I \
        looked at it yesterday, and it's definitely the image cache. Raj will have a fix ready by the end of the \
        week, and then we should test it on the actual hardware. Okay, good. I'll order two of the older tablets \
        today so we have them for testing.

        Now, the brochure. Marketing sent the copy over, and honestly I think it's too long. I'm going to cut it \
        down and send it back to them on Monday. We also talked about doing a giveaway at the booth, maybe T-shirts \
        or something, but we don't have a budget for that yet, so let's park it.

        Did anyone watch the game last night? I couldn't believe that last quarter. Anyway, the weather is supposed \
        to be awful this weekend, so I guess we're staying in.

        Back to business. For the migration, let's have Priya start on the database schema next Monday, and it \
        needs to be finished by the end of the month. Tom will handle the changes to the billing service, but he \
        can't start until the fifteenth because he's on vacation. I need to book the staging environment for the \
        week of the twentieth.

        One more thing. The registration deadline for speakers is March thirty-first, so Kim, please submit your \
        talk proposal before then. And remind me to call the venue tomorrow about the power outlets.

        I think that's everything. I already sent the contract over to the caterer yesterday, and they signed it, \
        so that's done. Thanks, everyone. Let's meet again in two weeks.
        """

    /// The recording, cut into buffers the size the microphone delivers.
    static func chunks() throws -> [AudioChunk] {
        let url = try #require(Bundle(for: BundleToken.self).url(forResource: "meeting-sample", withExtension: "m4a"))
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        var chunks: [AudioChunk] = []
        while file.framePosition < file.length {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(format.sampleRate / 10)))
            try file.read(into: buffer)
            chunks.append(AudioChunk(buffer: buffer))
        }
        return chunks
    }

    /// Delivers `chunks` all at once, or `paced` at the speed they were spoken.
    static func stream(_ chunks: [AudioChunk], paced: Bool) -> AsyncStream<AudioChunk> {
        let (stream, continuation) = AsyncStream.makeStream(of: AudioChunk.self)
        guard paced else {
            chunks.forEach { continuation.yield($0) }
            continuation.finish()
            return stream
        }
        let feeding = Task.detached {
            let clock = ContinuousClock()
            let start = clock.now
            var fed: TimeInterval = 0
            for chunk in chunks where !Task.isCancelled {
                continuation.yield(chunk)
                fed += chunk.duration
                try? await clock.sleep(until: start + .seconds(fed))
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in feeding.cancel() }
        return stream
    }
}

private final class BundleToken {}
