# GotIt

An almost-always on action item and delegation scribe with audio transcription, action item processing, and task manager MCP integrations.

Universal SwiftUI app for iPhone and iPad. Requires iOS/iPadOS 27.3+.

## Features

- **Live transcription.** The Transcribe tab turns the microphone into scrolling
  text for as long as it is left on. Speech is recognised entirely on the device
  by a model chosen from the toolbar menu. If any audio is lost along the way,
  the transcript says where and how much. See
  [docs/live-transcription-models.md](docs/live-transcription-models.md) for the
  model comparison behind the choices.
- **Saved transcripts.** Text is saved to a plain text file as it is
  transcribed. The Transcripts tab lists the saved transcripts, opens them to
  read, and deletes them.
- **Tasks.** While transcription runs, Apple's on-device language model reads
  the saved transcript for things to do and adds them to the Tasks tab, with
  who each is for and any start or due date that was said. Tasks can be added,
  changed, ticked off and deleted by hand. Finding tasks never holds up
  transcription: it reads what has already been saved, and anything it has not
  got to yet is read later. It needs a device with Apple Intelligence switched
  on. Without it, transcription and the hand-made task list work as usual. See
  [docs/task-extraction.md](docs/task-extraction.md) for how the two models
  share the device and what was measured.
- **Sending tasks to a task manager.** A task starts under To Review. Once you
  mark it reviewed it is sent to the task manager you have connected, and the
  list says when it has arrived. Mindwtr is supported through its official MCP
  server, and any other server that speaks the Model Context Protocol can be
  set up by choosing which of its tools adds a task. Only reviewed tasks are
  sent, over an encrypted connection, and the access token is kept in the
  keychain. Nothing is sent until you connect a task manager from the Tasks
  tab. See [docs/task-manager-mcp.md](docs/task-manager-mcp.md) for the
  options that were weighed, what is sent, and how it is kept safe.

## Requirements

- Xcode 27.3
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)

The app has one outside dependency, the official
[MCP Swift SDK](https://github.com/modelcontextprotocol/swift-sdk), which Xcode
fetches the first time the project is opened or built. Its version, and the
version of everything it brings with it, is fixed by
`GotIt.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`.
That one file inside the generated project is checked in.

## Getting started

The Xcode project is generated from `project.yml` and is not checked in.

```sh
xcodegen generate
open GotIt.xcodeproj
```

Re-run `xcodegen generate` after adding, removing or moving files.

## Build and test

```sh
xcodebuild -project GotIt.xcodeproj -scheme GotIt \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' test
```

Apple's speech models do not run in the Simulator, so the tests that exercise
them (`AppleSpeechEngineTests`, `SpeechUnderLoadTests`) are skipped there. Run
the tests on a physical device to include them. The tests that run the real
language model (`OnDeviceExtractionTests`, `SpeechUnderLoadTests`) are skipped
wherever Apple Intelligence is unavailable. On a device they need the app to
stay in front with the screen unlocked, because on battery the system can turn
away language model requests from an app in the background.

In the Simulator the Transcribe tab can be driven with a canned script instead
of the microphone by launching with `-scriptedTranscription`, which also keeps
its transcripts and tasks in temporary storage, finds its one scripted task
without the language model, and reaches a stand-in for the task manager's
server instead of the network.

`LiveTaskManagerTests` sends tasks to a real task manager server and is skipped
unless it is given one. See
[docs/task-manager-mcp.md](docs/task-manager-mcp.md#how-to-repeat-the-live-test).
