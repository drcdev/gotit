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

## Requirements

- Xcode 27.3
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)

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
them (`AppleSpeechEngineTests`) are skipped there. Run the tests on a physical
device to include them. In the Simulator the Transcribe tab can be driven with a
canned script instead of the microphone by launching with `-scriptedTranscription`,
which also keeps its transcripts in a temporary folder.
