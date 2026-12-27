# GotIt

An almost-always on action item and delegation scribe with audio transcription, action item processing, and task manager MCP integrations.

Universal SwiftUI app for iPhone and iPad. Requires iOS/iPadOS 27.3+.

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


