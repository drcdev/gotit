# Live transcription: on-device model spike

26 December 2026. Scope: English, live microphone, iPhone and iPad on iOS 27.3+,
speech recognised on the device only.

## Summary

- **Default: Apple Speech (Unhurried)** (`SpeechTranscriber` with volatile
  results). It corrects itself, it is built for long-form audio, and the system
  owns the model download, so it adds nothing to the app. It was chosen as the
  default after hands-on use on an iPhone. Its text arrives in blocks every few
  seconds, where the fast setting updates about once a second.
- **Also selectable in the app:** Apple Speech (the fast setting) and Apple
  Dictation.
- **Parakeet was tried and removed.** A third-party open model, NVIDIA Parakeet
  through the FluidAudio package, was built in, measured and used on an iPhone.
  It was accurate but never revises what it has written, needs a 1.1 GB
  download and adds a dependency, so it was dropped. Its engine is in the
  repository history at commit `650175b`.
- **Whisper is not included.** The open-source Swift port is not suited to
  open-ended sessions, the commercial one has a 1,000-licence monthly minimum,
  and the available benchmarks put Apple's model ahead of the Whisper sizes
  that fit on a phone. Details below.
- **Checked on an iPhone 17 Pro, not yet on an iPad.** Apple's speech models do
  not run in the Simulator. See [Not yet verified](#not-yet-verified).

## What the priorities ask for

| Priority | What it means for a model |
|---|---|
| Near real time | Emits partial text while the person is still speaking, not per finished utterance |
| High quality | Low word error rate on English, with punctuation and capitals |
| Self-correction | Revises recent words as more audio arrives, then commits |
| Indefinite sessions | No session cap, memory that does not grow with session length, recoverable errors |
| On-device | Inference on the device. A one-time model download is acceptable |

## Engines in the app

All three sit behind one `TranscriptionEngine` protocol and are chosen from the
toolbar menu on the Transcribe tab.

| Menu name | Model | Corrects itself | Model download | Runs on |
|---|---|---|---|---|
| Apple Speech (Unhurried), the default | `SpeechTranscriber`, `.volatileResults` only | Yes | System-managed | Devices where `SpeechTranscriber.isAvailable` |
| Apple Speech | `SpeechTranscriber`, `.volatileResults` + `.fastResults` | Yes | System-managed | Same |
| Apple Dictation | `DictationTranscriber`, `.progressiveLongDictation` | Yes | System-managed | Also older devices |

Removed after the spike: Parakeet (NVIDIA Parakeet Unified 0.6B via FluidAudio,
1.12 s latency tier, fp16). It did not correct itself and needed a 1.1 GB
download from Hugging Face on first use.

### Measured in this spike

One 12-second clip of a macOS synthetic voice (`say`), fed at real-time pace
through the app's own engine code on a Mac running macOS 27.3. Times are seconds
from the start of the audio. This shows how each engine behaves. It is far too
small and too clean to rank accuracy.

| Engine | First text | Update rhythm | How it finalises | Transcript of the clip |
|---|---|---|---|---|
| Apple Speech | 1.3 s | Bursts of words about every 1 s | Per sentence, about 0.1 s after the sentence ends | Exact |
| Apple Speech (Unhurried) | 4.4 s | Bursts about every 4 s | Per sentence | Exact, identical to the fast setting |
| Apple Dictation | 0.7 s | Word by word, every 0.2–0.5 s | Once, at the end of the 12 s clip | 3 errors ("as long as I leave. It switched on the…", "and mention") |
| Parakeet (since removed) | 1.6 s | A few words every 0.6 s | Each word as the next one starts | Exact |

Observations:

- `.fastResults` is what makes `SpeechTranscriber` near real time. Without it
  the text arrives in four-second blocks. On this clip it cost nothing in
  accuracy, which is not evidence that it never does: Apple documents it as
  "faster but also less accurate".
- Self-correction was visible in both Apple models. `SpeechTranscriber` showed
  "mentionented 17 purple elephant." and finalised "mentions 17 purple
  elephants." Dictation rewrote its punctuation and wording mid-utterance.
- Dictation feels the most immediate but made the only errors, and it held the
  whole 12 seconds as one unconfirmed utterance because the clip has no long
  pause.
- Parakeet's 1.1 GB model loaded in about 2 s on the Mac once downloaded.

## Third-party models surveyed

Figures in this section come from each project's own documentation, source and
model cards, gathered by a research pass on 26 December 2026. They were not
reproduced here, except that the FluidAudio API and behaviour were read from
its source at v0.18.8 and the Parakeet engine was run as described above. The
verdicts are from the spike. Parakeet was later removed from the app.

| Option | Streaming | Revises text | Latency | English accuracy as published | Size | Licence and cost | Verdict |
|---|---|---|---|---|---|---|---|
| **FluidAudio, Parakeet Unified 0.6B** (v0.18.8, Dec 2026) | True streaming | No | Tiers of 0.32 / 0.64 / 1.12 / 2.08 s | Open ASR average WER 6.92 / 6.29 / 6.14 at 0.32 / 1.12 / 2.08 s (NVIDIA model card). LibriSpeech clean 2.21% streaming | 1.1 GB fp16, 565 MB int8 | Apache-2.0 code, NVIDIA Open Model License, free | Adopted in the spike, then removed |
| Moonshine Voice, Medium Streaming (v0.1.6, Nov 2026) | True streaming | Yes, within the current line | Updates every 0.5 s. 174 ms from end of phrase to final on an A16 iPad | Open ASR average 6.65, self-reported | 245M parameters | MIT, free | Best alternative if a third-party model must self-correct |
| FluidAudio, Nemotron Streaming 0.6B | True streaming | No | 0.56 / 1.12 / 2.24 s | Open ASR average 7.07 / 6.93 | About 600 MB | Same as above | Its docs describe an iOS memory limit after about 130 s on the Neural Engine |
| FluidAudio, Parakeet EOU 120M | True streaming | No | 160 / 320 ms | LibriSpeech clean 4.88% at 320 ms | 120M parameters | Same | Fastest and smallest, least accurate |
| FluidAudio, Parakeet TDT sliding window | Re-decodes overlapping windows | Yes | First text after about 13 s with default settings | LibriSpeech clean 2.1% | 480–630 MB | CC-BY-4.0 model | Too slow to first text |
| WhisperKit, open source (v1.2.0, Dec 2026) | Re-decodes the buffer every second or more | Yes | Seconds | Whisper Small 3.74 / 7.95 on LibriSpeech clean / other | 626 MB for large-v3-turbo | MIT, free | Keeps all session audio in memory (see below) |
| Argmax Pro SDK | Streaming Whisper and Parakeet | Yes, hypothesis then confirm | "Almost as spoken" | Parakeet v2 11.7 vs Apple 14.0 WER on an earnings-call subset (Argmax's own test) | 476–626 MB | Proprietary, 1,000-licence monthly minimum | Ruled out on cost |
| sherpa-onnx (v2.0.4) | True streaming | Not documented | Not published for iPhone | English models date from 2023 | ONNX Runtime | Apache-2.0 | No reason to prefer it |
| whisper.cpp (v1.9.6) | Command-line example only | Re-decode only | Not published | Whisper family | 75 MB to 2.9 GB | MIT | No Swift streaming API |

### Why not Whisper

- **Open-ended sessions.** WhisperKit's open-source `AudioStreamTranscriber`
  never discards session audio and copies it on every pass, roughly 230 MB per
  hour by the research pass's arithmetic. Argmax's own comparison page lists
  real-time transcription as unsupported in the open-source SDK.
- **Latency.** Whisper is not a streaming model. Ports imitate streaming by
  decoding the recent buffer again and again, which lags by seconds and costs
  far more compute per second of speech than a streaming model.
- **Accuracy per megabyte.** An independent benchmark (Inscribe, July 2026,
  read through a secondary report) measured Apple's `SpeechAnalyzer` at 2.12% /
  4.56% word error rate on LibriSpeech clean / other, against 3.74% / 7.95% for
  Whisper Small through WhisperKit.
- **Cost.** The Argmax Pro SDK does solve streaming, but its pricing starts at
  1,000 device licences a month.

Parakeet filled the "open model like Whisper" slot during the spike: it is a
true streaming model, it is at least as accurate as the Whisper sizes a phone
can run, and it has no session limit.

### Notes on the FluidAudio dependency

These describe the dependency as it was while Parakeet was in the app. The app
no longer uses the package, and on launch it deletes the model that an earlier
build may have downloaded.

- Added with no package traits, so only speech recognition is compiled in, not
  its text-to-speech or speaker diarization code.
- Swift Package Manager still downloads a 94 MB prebuilt binary
  (`NemoTextProcessing`) that the package declares, even though it is not linked
  with traits off.
- Its only network use is the model download from Hugging Face. The app stores
  the model in Application Support, excluded from device backups.
- FluidAudio's documentation says the smaller int8 encoder fails to load on the
  A16 chip, so the app uses fp16, which doubles the download.

## How the feature keeps going indefinitely

- **Screen and background.** The idle timer is off while transcribing, and the
  app declares the audio background mode so capture can continue when the
  screen locks or another app comes forward.
- **Interruptions.** A phone call or Siri pauses the session. It resumes when
  the system recommends it, or when the app next becomes active.
- **Hardware changes.** Plugging in headphones or connecting Bluetooth rebuilds
  capture on the new input without ending the session.
- **Model errors.** A failed run restarts with a delay that doubles from 1 s up
  to 30 s. Five failures in a row within 10 s of starting, or a permanent error
  such as microphone access being denied, end the session with a message.
- **Memory.** Audio queues are bounded and drop the oldest audio if a model
  falls behind. The transcript is stored as paragraphs so only the last one is
  laid out again as text arrives. An hour of speech is roughly 50 KB of text.
- **Gaps are visible.** Audio can go missing in two ways: a queue overflows
  because the model has fallen behind, or the microphone stops being read
  because the system suspended the app. Both are measured. The first is counted
  from the buffers the queues discard, the second from a jump in the times the
  buffers were recorded. The total shows under the status line, and a note such
  as "[About 12 seconds of audio missed]" goes into the transcript just ahead of
  the next settled words. Time spent paused for a phone call is not counted,
  because the session shows that as a pause.
- **How much can queue.** The queue that matters is the one feeding the model.
  It holds 3,000 converted buffers. That is about five minutes if conversion
  produces one buffer for each 100 ms microphone buffer, which has not been
  measured. A model that stalls for less than the queue holds catches up
  without losing anything. The 60-second queue at the microphone only fills if
  the conversion step itself stops running.
- **Saved as it goes.** Settled text is appended to a plain text file in the
  app's Documents folder, one file per transcript, as soon as it settles. Only
  the new text is written each time. If the app is killed, everything up to the
  model's last few unsettled words is already on disk. Switching off and on
  again continues the same transcript. New Transcript starts another.
- **Nothing is lost on stop.** Switching off ends the audio first so the model
  can finalise its last words. Any text still unconfirmed is kept.

## Not yet verified

All of these need a physical device. Hands-on use on an iPhone 17 Pro has
covered the basics: each model ran for several minutes on live speech, and kept
working through a short spell in the background.

1. **Apple's engines on iPad.** On an iPhone 17 Pro (iOS 27.3.1)
   `AppleSpeechEngineTests` passed for all three against the bundled recording.
   No iPad has been tried. The suite is skipped in the Simulator.
2. **Background transcription beyond 20 seconds, and with the screen locked.**
   On an iPhone 17 Pro with Apple Speech, the app spent 20 seconds on the Home
   Screen while a recording played, and on return the transcript held
   everything spoken in that time. A locked screen and longer stretches are
   untried. The missed-audio note now makes that test conclusive: if audio is
   lost while locked, the transcript says so and how much.
3. **The missed-audio measurement on a device.** Its logic is covered by tests
   with fakes. It has not yet run on a phone, so two things are unconfirmed:
   that it stays silent during normal capture (no false gaps), and that the
   recording times the system reports do jump when the app is suspended.
4. **Dictation during unbroken speech.** It finalised only at the end of the
   test clip. How long it will hold unconfirmed text is unknown. The
   `.frequentFinalization` option is available if it holds too much.
5. **Fast versus unhurried accuracy** on real speech in a real room.
6. **Interruptions and hour-long sessions.** Not yet tried: a session of an
   hour or more, a phone call or Siri mid-session, and a headphone or Bluetooth
   change. In the Simulator on the development Mac the app aborts inside the
   audio service (`AURemoteIO::Initialize`, RPC timeout) as soon as it asks for
   the audio engine's input, so capture can only be tested on a device.

## Sources

Apple, read directly: the iOS 27.3 SDK's Speech and AVFAudio interfaces, and
developer.apple.com documentation for
[SpeechAnalyzer](https://developer.apple.com/documentation/speech/speechanalyzer),
[SpeechTranscriber](https://developer.apple.com/documentation/speech/speechtranscriber),
[DictationTranscriber](https://developer.apple.com/documentation/speech/dictationtranscriber)
and
[Recognizing speech in live audio](https://developer.apple.com/documentation/speech/recognizing-speech-in-live-audio).

Third-party, from the research pass:

- FluidAudio: <https://github.com/FluidInference/FluidAudio> (README,
  `Documentation/Models.md`, `Documentation/Benchmarks.md`, issue 828)
- NVIDIA model cards: <https://huggingface.co/nvidia/parakeet-unified-en-0.6b>,
  <https://huggingface.co/nvidia/nemotron-speech-streaming-en-0.6b>,
  <https://huggingface.co/nvidia/parakeet_realtime_eou_120m-v1>
- Moonshine: <https://github.com/moonshine-ai/moonshine-swift>,
  <https://moonshine-voice.readthedocs.io/en/latest/>
- WhisperKit and Argmax: <https://github.com/argmaxinc/argmax-oss-swift>,
  <https://app.argmaxinc.com/docs/wiki/open-source-vs-pro-sdk>,
  <https://www.argmaxinc.com/pricing>,
  <https://www.argmaxinc.com/blog/apple-and-argmax>
- sherpa-onnx: <https://github.com/k2-fsa/sherpa-onnx>
- whisper.cpp: <https://github.com/ggml-org/whisper.cpp>
- Inscribe benchmark, via Gigazine:
  <http://gigazine.net/gsc_news/en/20260714-apple-speech-analyzer-benchmark/>
