# Task extraction: the language model alongside live transcription

27 December 2026. Scope: finding tasks in the transcript with Apple's on-device
language model while live transcription keeps running, on iPhone and iPad with
iOS 27.3+. Sending tasks on to a task manager is separate, and is described in
[task-manager-mcp.md](task-manager-mcp.md).

## Summary

- **Transcription cannot be interrupted by task extraction, by construction.**
  Transcription does not know extraction exists. Text is saved to the
  transcript file first. Extraction reads that file afterwards, from a bookmark
  it keeps in the task store. Whatever the language model does (slow, refused,
  switched off, wrong) makes tasks late. It cannot cost a word of transcript.
- **Nothing is skipped silently and nothing is read twice.** The bookmark moves
  in the same save that stores the tasks found up to it. If the app is killed
  mid-request, the next launch reads the same passage again and no task has
  been stored for it yet. A passage is passed over only when the model has
  refused it at its smallest size and has just shown that it still reads plain
  text. It is then counted and shown, and its words stay in the transcript.
- **The system offers no way to rank the two models, and no reliable sign that
  speech recognition is falling behind.** Both were looked for and neither
  exists in the public API (details below). So the balance is set in advance
  rather than steered: one short request at a time, a rest after each while
  transcription is on, a stand-down when the device is hot, and a time limit on
  every request.
- **Measured: speech recognition keeps its pace on an iPad and a Mac, and it
  is the language model that gives way.** On an iPad Pro (M4), speech ran about
  70 times faster than real time with or without the language model working
  flat out beside it. Fed at spoken speed, every stretch of text settled within
  a tenth of a second of when it settled alone, and the same 350 words came out
  each time. The language model's requests took a third to a half longer
  (10 to 11 s instead of 7.6 s). On an M1 Pro Mac neither slowed the other.
- **In the background, requests were answered on power and refused on
  battery, though on different devices.** On the iPad, plugged in, every
  request made during five minutes in the background with the microphone on
  was answered. On an iPhone 17 Pro on battery, a run started while the phone
  sat idle had every request refused as rate limited for five minutes, and a
  request made minutes later with the app in front was answered in 1.7
  seconds. That fits what an Apple engineer has said about the limit, but the
  two runs differ in more than power. Not measured yet: the two models together
  on an iPhone, and the background on battery with the microphone on. See
  [Not yet verified](#not-yet-verified).
- **The model is asked to quote and label, not to decide facts.** It copies the
  words for a date as they were said and code works out the day. Code also
  checks every quote, name and date against the transcript and drops what is
  not there.

## What was asked for

Tasks should appear in a list while transcription is running, with who each is
for and any start or due date. The list is editable. Transcription may run for
any length of time, and the failsafe is that it continues uninterrupted and no
data is lost.

## What the system offers for sharing the device

Read from the iOS 27.3 SDK interfaces and Apple's documentation, with forum
posts by Apple engineers as gathered by a research pass (see
[Sources](#sources)).

| Question | Finding |
|---|---|
| Can a request to the language model be given a lower priority than speech? | No. `LanguageModelSession`, `GenerationOptions` and `SystemLanguageModel` have no priority or quality-of-service setting. An Apple engineer: "The OS manages the requests for the on-device LLM automatically, based on the system conditions (like thermals). There's no entitlement or API to influence this." |
| Where do the models run? | Both outside the app's process. Language model requests across the whole system run one at a time. |
| Can speech be given a higher priority? | `SpeechAnalyzer.Options` has a `priority` (a task priority) and, new in iOS 27, `ignoresResourceLimits`. Neither is documented beyond its name, and neither was tried. |
| Does the language model run for an app in the background? | Sometimes. Background requests draw on a budget of undocumented size and are refused with `LanguageModelError.rateLimited` once it is spent. An Apple engineer said this applies "when your device is on battery AND when your process is running in the background". Nothing was found on whether an active audio session changes it. The iPad measurement below agrees with the engineer for a device on power. |
| Is there a signal that speech recognition is falling behind? | No trustworthy one. See the measurements below. |
| How much text fits in a request? | 4,096 tokens on the M1 Pro Mac, and 8,192 on the iPhone 17 Pro and the iPad Pro (M4) (`SystemLanguageModel.contextSize`, measured at about 1.1 tokens a word of transcript). Apple's guidance for long text is a new session for each chunk. |

## What was measured

### On a Mac

M1 Pro, macOS 27.3, model AFM 3 Core with a 4,096-token context. Small command
line programs using the same frameworks as the app, fed a 110-second recording
of a made-up meeting (352 words, synthetic voice, now
`GotItTests/Resources/meeting-sample.m4a`).

| Measurement | Result |
|---|---|
| Speech alone, audio fed as fast as it would take it | 110 s of audio in 2.5 to 2.8 s, about 40 times real time |
| The same with language model requests running back to back | 2.5 to 2.8 s. No difference |
| Speech fed at spoken speed with language model requests back to back | Every word transcribed, the same text as alone |
| The same language model request repeated, alone | 5.5 s on average |
| The same while speech ran at spoken speed | 5.6 s on average |
| Size of a request | About 1,000 tokens of instructions and answer format, plus the passage. Answers arrive at about 30 tokens a second |
| How long a request takes | It depends on the length of the answer. Short passages took 3 to 9 s. A full passage of 1,776 bytes with nine items to list took 18 s, and 170 bytes with two took 5 s (through the app's code in the Simulator, which uses the Mac's model) |

Speech recognition used a fortieth of real time on this machine, so there was
a great deal of headroom and the language model took none of it that could be
measured. A phone has less headroom and a battery, so this result does not
carry over. It does show the two are not serialised behind each other.

**No usable signal for "speech is behind".** Three candidates were tried and
none works:

- *The app's audio queue.* `SpeechAnalyzer` took all 110 seconds of audio
  within 0.4 seconds of being offered it. It reads ahead and holds the audio
  itself, so the queue in front of it stays empty however busy the model is.
- *The volatile range* (`setVolatileRangeChangedHandler`). It jumps ahead with
  the input, not with the work done.
- *How far finalised text trails the audio.* This does follow the work, but it
  also grows whenever nobody speaks. It reached 40 seconds across a 40-second
  silence with nothing wrong.

A consequence for the existing transcription design: the 3,000-buffer queue
feeding the model, described in
[live-transcription-models.md](live-transcription-models.md), probably never
fills, because the analyzer empties it at once. If the speech model did fall
behind, the backlog would build inside the analyzer, where the app cannot see
or bound it. That was true before this feature and is unchanged by it. It has
not been seen to happen.

### On an iPhone 17 Pro

iOS 27.3.1, model AFM 3 Core Advanced with an 8,192-token context.

| Situation | Result |
|---|---|
| App in front, device unlocked, on battery at 30%, cool | A plain one-sentence request answered in 1.7 s |
| A test run started while the phone had been sitting idle | Every task request refused. Five attempts over five minutes, at 0, 30, 90, 210 and about 285 s. The system logged "Client rate limit exceeded, try again later" each time, with advice about "a background request" |

The second run did not record whether the app was in front, so the cause is
inferred from the system's own message and from the request that worked four
minutes later. The retries fell exactly on the app's own schedule of 30, 60 and
120 seconds, so the system gave either no time to retry at or one more than 15
minutes away.

What this means for the app: when GotIt is not in front, expect the search for
tasks to stop while transcription carries on, and to catch up when the app is
opened. That is the designed behaviour, and it is what the Tasks tab says while
it is happening.

Not measured on the phone: how the two models affect each other, and what the
background budget is while the microphone is on. The phone was in use.

### On an iPad Pro 11-inch (M4)

iPadOS 27.3.1, model AFM 3 Core with an 8,192-token context. The iPad was
connected by cable, so it was on power throughout, at 100%. App in front and
device unlocked unless stated. Thermal state nominal before and after every
run. These are `SpeechUnderLoadTests`, run twice, and `testBackgroundProbe`,
with the 110-second recording.

| Measurement | Result |
|---|---|
| Speech alone, audio fed as fast as it would take it | 110 s of audio in 1.5 s, 73 to 74 times real time |
| The same with language model requests running back to back | 1.6 to 1.8 s over eight runs, 62 times real time at worst. The same 350 words every time |
| Speech fed at spoken speed, alone and then with the language model working throughout | Each tenth of the text settled within 0.1 s of when it settled alone. 350 words both times |
| The same language model request repeated, alone | 7.5 to 7.6 s |
| The same while speech ran at spoken speed | 9.7 to 13.5 s over 19 requests. The first of each run was the slowest, and the rest took 10 to 11 s |
| A plain one-sentence request | 1.1 to 2.1 s |
| How long a request for tasks takes | 3.9 s for 1,152 bytes with four items to list, 5.1 s for 794 bytes with five, and 8.3 s for 1,776 bytes with nine |

Speech recognition lost nothing that could be measured, and the language
model took a third to a half longer while speech was running. Nobody arranged
that. It is how the system shared the hardware between them on this device,
and it is the order the app wants. The load in these tests is far heavier than
the app's: requests back to back with no rest, each longer than the app sends.

**In the background, on power.** The app ran the scripted transcript with the
real microphone and the real model: 90 seconds in front, five minutes on the
Home Screen with the device unlocked, then in front again.

| App | Requests | Result |
|---|---|---|
| In front, before | 2 | Answered in 4.5 and 3.3 s |
| In the background, microphone on | 7, one every 42 s | All answered, in 2.9 to 3.1 s |
| In front, after | 3 | Answered in 2.2 to 5.4 s |

So with the iPad on power, nothing was refused in the background. That fits
what the Apple engineer said: the limit applies on battery. It does not say
what happens on battery, which is how the iPhone was when it was refused, or
with the screen locked.

## How the app balances the two

Because nothing can be steered, the rules are fixed in advance and err towards
transcription. They are the `Settings` of `TaskExtractionCoordinator`.

| Rule | Setting | Why |
|---|---|---|
| One request at a time, each a short passage | 1,200 bytes, about 200 words or 80 seconds of speech | A request takes seconds, so the model is never held for long, and the passage fits the smallest context with room to spare. Longer passages were also read less accurately (see [How well it finds them](#how-well-it-finds-them)) |
| Wait for a pause | Read once nothing new has been said for 20 s, or once 1,200 bytes are waiting, or after 90 s regardless | A pause is where a thought ends. Reading mid-sentence finds half-tasks |
| Whole sentences only while more is coming | Cut at the last sentence end | The rest is read with what is said next |
| Rest after each request while transcription is on | Twice as long as the request took, and at least 5 s, whether it succeeded or not | The language model is busy at most a third of the time. A slow request, which is the sign of a loaded device, earns a longer rest |
| Stand down when hot | No requests at thermal state critical, nor at serious while transcribing. A running request is abandoned | Heat is the one system signal there is, and it is what makes the system slow both models |
| Give up on a slow request | Abandoned after 90 s without waiting for it to wind up. Tried again after the same doubling wait as a refusal, and with half the text after three in a row | A stuck request must not hold the queue, and a smaller one is quicker |
| Back off when refused | 30 s, doubling to 15 minutes, or the time the system gives. Tried again at once when the app comes to the front | Refusal is what the system does to background apps. Asking again quickly achieves nothing |
| Low priority | The whole loop runs at `.utility` priority, and requests are made off the main actor | The app's own work on a request is small, and this keeps it out of the way of the interface |

The rest was not shortened after the iPad measurement, although speech lost
nothing there even with no rest at all. An iPhone has less to spare and has
not been measured, and the rest costs little: a passage is only ready every
minute or so of speech, and a request takes a few seconds.

When transcription is off there is no rest between requests, so a backlog is
cleared at the model's full speed. The two-minute sample meeting takes about
12 seconds on the iPad and 20 to 24 on the Mac, so an hour of transcript left
unread takes roughly 7 minutes to catch up on with the iPad's model and 12
with the Mac's. The Tasks tab says how much is waiting.

## What cannot be lost, and why

```
microphone → speech model → TranscriptionSession → transcript file (.txt)
                                                        │  read only, from a bookmark
                                                        ▼
                          TaskExtractionCoordinator → language model
                                                        │
                                                        ▼
                                     task store (tasks + bookmark, one save)
```

- **Transcription has no dependency on extraction.** `TranscriptionSession`
  gained two read-only properties (how many bytes it has saved, and whether
  more may come). It calls nothing in the task code. The coordinator watches
  those properties from outside and opens the transcript file for reading only.
- **Saved first.** The session appends settled text to the file before
  extraction can see it. The file is the source of truth for extraction, not
  the text in memory.
- **A bookmark per transcript.** `ExtractionProgress.checkedBytes` records how
  far into each file tasks have been looked for. It is stored with the tasks.
- **One save.** The tasks from a passage and the bookmark's move past it are
  written together. A failed save undoes both and the passage is read again.
- **Killed or relaunched.** At launch the coordinator compares every saved
  transcript's length with its bookmark and reads whatever is left, newest
  first. This includes transcripts saved before this feature existed, which are
  read for tasks the first time the app runs with it. If the transcripts cannot
  be listed, or one cannot be opened, that is tried again rather than given up
  on for the run.
- **A request that fails** leaves the bookmark where it was. Refusals for being
  busy, and requests that run out of time, are retried for as long as it takes.
- **A passage the model will not read** (the safety filter objects, the model
  refuses, the answer cannot be decoded, or the list of items comes back full
  and may have been cut short) is halved and tried again, down to 240 bytes.
  Before it is passed over, a plain sentence is sent to check that the model
  is still reading anything at all. If that is refused too, the fault is not
  the passage's, and nothing is passed over: the coordinator waits and tries
  again. This is what stops a change to the system, or a language the model
  does not support, from marking a whole transcript as unreadable. A passage
  that is passed over is counted in the store and reported under the task
  list: "1 passage couldn't be read for tasks. The words are still in the
  transcript."
- **When words were said.** "Tomorrow" must count from when it was said, not
  from when it was read, which may be hours later. The coordinator notes the
  time against the file's length about once a minute as the file grows, and
  dates are worked out from the note that covers the passage. For a transcript
  with no notes, the file's modification time is used. Each task keeps that
  time, and it is what the list is ordered by and what the task shows as
  "Heard".
- **The task store cannot stop the app.** It is a separate SwiftData store. If
  it cannot be opened the app runs with a temporary one and says so on the
  Tasks tab. Transcription is unaffected.
- **No Apple Intelligence.** On a device without it, or with it switched off,
  transcription and the hand-edited list work as before, and the Tasks tab says
  why nothing is found automatically. If it is switched on later, the saved
  transcripts are read then.

## How tasks are found

The model reads one passage with a little of what came before it for context,
and the titles already found in the same transcript so that it does not repeat
them. Each passage gets a new session, as Apple recommends for long text, so
the transcript's length never fills the model's memory.

**What the model returns.** A list of items, each with the sentence it came
from, a kind, a short title, who it is for, and the words for any due or start
date exactly as spoken. The kinds are commitment, request, need, already done,
idea, and not a task. Asking for a kind on everything, including what is not a
task, worked much better than asking for tasks only: the model lists small talk
and labels it as such instead of dressing it up as a task. One worked example
in the instructions did more for accuracy than any rule.

**What code does with it** (`TaskVetting`):

- Keeps commitments, requests and needs. Drops the other kinds.
- Drops any item whose quoted sentence is not in the passage. Most of its
  words have to be there in the same order and in one place.
- Keeps a name only if it was said. First person becomes "Me". "Someone", "we"
  and "the team" become nobody.
- Keeps date words only if they were said. Words filed as a start date count
  as one only when starting was spoken of. Otherwise "I'll order it today" is
  a due date.
- Drops a task whose title matches one found in the same transcript within
  the last 12 hours, allowing for rewording. A fuller title that names someone
  or something new is a different task, and so is the same task said on
  another day.

**Dates** (`SpokenDateResolver`). The model was first asked for dates in ISO
form with a calendar in the prompt. It got them wrong and sometimes invented
them. Copying the words and resolving them in code is exact and can be tested.
The resolver reads phrases such as "by Friday", "next Wednesday", "tomorrow",
"in two weeks", "within 48 hours", "the fifteenth", "the 20th of next month",
"March thirty-first", "a week from next Friday", "end of the month" and "end
of day". The rule throughout is that a wrong day is worse than none:

- A day that has gone by is never the answer. "The start of the month", said
  mid-month, is the first of the next one.
- A date that does not exist, such as the 31st of a 30-day month, gives no
  date instead of a nearby one.
- Phrases it does not work out leave the date empty. Among them are "the third
  Friday", "the first week of April", "the second quarter" and "before then".
- A stretch of time is due on its last working day and starts on its first.
  "By next month" is due before the month begins.
- "This week" and "next Friday" follow the device's own idea of where a week
  starts.

Apple's content tagging model was also tried for this and was slower and less
accurate than the general model.

## How well it finds them

One run of the real model over the sample meeting, through the app's own
code. Two texts: the meeting as written, and as the iPad's speech recognition
heard the recording, which runs some sentences together and hears "Raj" as
"Rog". Two models: the iPad Pro's and the M1 Pro Mac's, both AFM 3 Core. They
agreed on every line below. Greedy sampling makes this repeatable for one
version of the model. It is one made-up meeting, so it shows the kind of result
to expect and not a rate.

| In the meeting | Result |
|---|---|
| Elena to get quotes "by next Wednesday" | Found, Elena, due that Wednesday |
| "I'll order two of the older tablets today" | Found, Me, due that day |
| "send it back to them on Monday" | Found, Me, due Monday |
| Priya to "start on the database schema next Monday… finished by the end of the month" | Found, Priya, start and due both right |
| Tom "can't start until the fifteenth" | Found, Tom, starts the 15th |
| "book the staging environment for the week of the twentieth" | Found, Me, due the 20th |
| "remind me to call the venue tomorrow" | Found, Me, due the next day |
| "Kim, please submit your talk proposal before then" (the deadline, March 31st, was named just before) | Found, Kim. Due March 31st from the written text, no date from the heard text |
| "Raj will have a fix ready by the end of the week" | Missed |
| "Sure, I'll start on that this afternoon" (Elena's reply) | Listed as a second task for "Me" |
| The game, the weather, a parked idea, a contract already sent | Correctly left out |

A separate passage of small talk gave no tasks. Two sentences that each held
two tasks for different people gave all four.

**The passage size matters more than expected.** The first setting was 1,800
bytes. On the iPad that read the heard text badly: "Kim, please submit your
talk proposal before then, and remind me to call the venue tomorrow" came back
as one task for Kim, and the call to the venue was lost. The same meeting was
then read at four sizes on both models, which differed only where noted:

| Most bytes in a passage | Written text | Heard text |
|---|---|---|
| 1,800 | 9 tasks. No date for Kim. No start date for Tom on the iPad | 8 tasks. The venue call lost. No date for Kim, no start date for Tom |
| 1,200 | 9 tasks, every date right | 9 tasks. Only Kim's date missing |
| 900 | 9 tasks. No start date for Tom | 9 tasks. Kim's date missing, and Tom's start on the Mac |
| 600 | 8 tasks. Tom's task lost | 10 tasks, one of them testing Raj's fix. Kim's date missing |

So the setting is now 1,200. Shorter passages did not cost time. On the iPad
the meeting took 14 to 21 seconds to read at 1,800 and 11 to 13 at 1,200.

A change to the wording of the instructions was also tried, a rule and a
worked example for two tasks in one sentence. It was dropped. On the iPad it
turned "Did you see the game last night?" into a task, and on the Mac it lost
Tom's start date. What the model lists shifts with the wording and with where
a passage happens to be cut, so either should be changed only with a run of
`OnDeviceExtractionTests` on a device to see the effect.

## Known limits

- **"I" is always Me.** The transcript has no speaker labels, so anything said
  in the first person by anyone in the room is assigned to Me.
- **Dates given by reference** ("before then", "the day after that") are left
  empty.
- **Some tasks are missed and some replies are listed.** The list is meant to
  be corrected by hand, and each task keeps the sentence it came from so that
  it can be checked.
- **Tasks can be late while the app is in the background on battery.** See the
  iPhone result above. They appear after the app is next opened. On power, the
  iPad kept finding them in the background.
- **English only** has been tried.
- **A task that is restated differently later in a long transcript** may be
  listed twice. The model is reminded of the 12 most recent titles, and the
  code compares against those found in the last 12 hours.
- **The first tasks after a long spell in the background arrive over minutes,**
  not at once, because the transcript is read a passage at a time.

## Not yet verified

The iPad runs above settled what could be settled with a device on a cable.
The iPhone was in use and was left alone after its two runs.

1. **How the two models affect each other on an iPhone.** A phone has less to
   spare than an iPad Pro and is the likelier device in a meeting.
   `SpeechUnderLoadTests` measures it, and fails if speech drops below three
   times real time or words settle more than five seconds late.
2. **Extraction on the iPhone's model.** It runs AFM 3 Core Advanced, a
   different model from the iPad's and the Mac's. `OnDeviceExtractionTests`
   has not run there in the foreground.
3. **The background on battery, and with the screen locked.** The iPad was on
   power and unlocked for `testBackgroundProbe`, and every request was
   answered. The same run on battery would show whether an active microphone
   earns any allowance there, how large it is, and whether the system ever
   gives a time to retry at. A device on a cable is on power, so this needs a
   wireless connection to Xcode or a run by hand. The test cannot lock the
   screen.
4. **A request already running when the app leaves the front.** None of the
   requests in the iPad run happened to straddle the change. Whether such a
   request finishes or is cut off is unknown. Either is handled.
5. **Heat over a long session.** The stand-down is covered by tests with a fake
   thermal state. Five minutes of the heaviest load left the iPad at nominal.
   A real hour of transcription with extraction has not been run.
6. **The first launch on a device with many saved transcripts.** They are read
   newest first, one passage at a time. How long a large backlog takes, and
   whether its tasks are wanted, has not been tried.

## How to repeat the measurements

```sh
# The real model, wherever Apple Intelligence is available (including the Simulator on a Mac that has it)
xcodebuild test -project GotIt.xcodeproj -scheme GotIt \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -only-testing:GotItTests/OnDeviceExtractionTests

# Both models together, on a device that is unlocked with the app left in front
xcodebuild test -project GotIt.xcodeproj -scheme GotIt \
  -destination 'platform=iOS,name=<device>' \
  -only-testing:GotItTests/SpeechUnderLoadTests

# The background budget, on a device
TEST_RUNNER_GOTIT_BACKGROUND_PROBE=1 xcodebuild test -project GotIt.xcodeproj -scheme GotIt \
  -destination 'platform=iOS,name=<device>' \
  -only-testing:GotItUITests/GotItUITests/testBackgroundProbe
```

The tests print their figures on lines that begin `MEASURE`. The device tests
stop at once unless the device is unlocked with the app in front.

The background test writes one line for each request to a journal in the
app's documents. To fetch it from a device:

```sh
xcrun devicectl device copy from --device <device> \
  --domain-type appDataContainer --domain-identifier dev.drc.gotit \
  --source Documents/extraction-journal.txt --destination extraction-journal.txt
```

A device that has not run the app before has to be registered in the
developer account first. Running the app on it once from Xcode does that.

## Sources

Apple, read directly: the iOS 27.3 SDK's FoundationModels and Speech
interfaces.

From the research pass of 26 December 2026. Apple's forums refused most
requests during it, so forum posts marked with an asterisk were seen only as
search-engine excerpts and their wording is unconfirmed.

- Foundation Models documentation:
  <https://developer.apple.com/documentation/foundationmodels>, including the
  pages on `LanguageModelError.rateLimited`, detecting available models,
  managing the context window, guided generation, prompting, and improving the
  safety of output
- TN3193, Managing the on-device foundation model's context window:
  <https://developer.apple.com/documentation/technotes/tn3193-managing-the-on-device-foundation-model-s-context-window>
- iOS and iPadOS 27 release notes (background access to the Neural Engine):
  <https://developer.apple.com/documentation/ios-ipados-release-notes/ios-ipados-27-release-notes>
- WWDC25 session 277, on SpeechAnalyzer:
  <https://developer.apple.com/videos/play/wwdc2025/277/>
- WWDC26 group lab on Foundation Models (background use, rate limiting):
  <https://developer.apple.com/videos/play/wwdc2026/8016/>
- Apple engineers on the developer forums: rate limiting on battery and in the
  background, <https://developer.apple.com/forums/thread/789788>. Serial
  inference and a shared model, <https://developer.apple.com/forums/thread/798113>.
  No entitlement or API to influence scheduling,
  <https://developer.apple.com/forums/thread/833666>. A budget for background
  use, <https://developer.apple.com/forums/thread/791086>\*
- Apple machine learning research, on the models:
  <https://machinelearning.apple.com/research/introducing-third-generation-of-apple-foundation-models>,
  <https://machinelearning.apple.com/research/introducing-apple-foundation-models>
- Third-party, crowd-sourced speeds, treated as rough:
  <https://askloci.ai/speed/iphone-17-pro/apple-foundation-ios27/>
