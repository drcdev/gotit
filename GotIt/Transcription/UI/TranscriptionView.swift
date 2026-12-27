import SwiftUI

struct TranscriptionView: View {
    @Environment(TranscriptionSession.self) private var session
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var session = session

        TranscriptScrollView(transcript: session.transcript)
            .overlay {
                if session.transcript.isEmpty {
                    ContentUnavailableView(
                        "Nothing transcribed yet",
                        systemImage: "waveform",
                        description: Text("Turn transcription on and start talking.")
                    )
                }
            }
            .safeAreaBar(edge: .bottom) {
                TranscriptionControls(session: session)
            }
            .navigationTitle("Transcribe")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    // Nothing is lost: the transcript so far is already saved.
                    Button("New Transcript", systemImage: "square.and.pencil", action: session.startNewTranscript)
                        .disabled(session.transcript.isEmpty)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    EnginePicker(session: session)
                }
            }
            .task { await session.refreshAvailability() }
            .onChange(of: session.isOn, initial: true) { _, isOn in
                // Auto-lock would suspend the app and end a long session.
                UIApplication.shared.isIdleTimerDisabled = isOn
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { session.resumeIfPaused() }
            }
    }
}

// MARK: - Transcript

private struct TranscriptScrollView: View {
    let transcript: Transcript

    @State private var position = ScrollPosition(edge: .bottom)
    /// Whether new text should keep the view scrolled to the end.
    @State private var following = true

    /// How close to the end still counts as being at the end.
    private static let followThreshold: CGFloat = 80

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                let paragraphs = transcript.paragraphs
                let attached = transcript.volatileContinuesLastParagraph
                ForEach(paragraphs) { paragraph in
                    let isLast = paragraph.id == paragraphs.last?.id
                    if paragraph.isNote {
                        ParagraphText(settled: "", volatile: paragraph.text)
                            .italic()
                    } else {
                        ParagraphText(settled: paragraph.text, volatile: isLast && attached ? transcript.volatileText : "")
                    }
                }
                if !attached, !transcript.volatileText.isEmpty {
                    ParagraphText(settled: "", volatile: transcript.volatileText)
                }
            }
            .transcriptBody()
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("transcription.text")
        }
        .scrollPosition($position)
        .onScrollPhaseChange { _, phase, context in
            // Only a scroll that has come to rest says where the reader wants to be.
            guard phase == .idle else { return }
            let geometry = context.geometry
            let distanceFromEnd = geometry.contentSize.height + geometry.contentInsets.bottom
                - geometry.contentOffset.y - geometry.containerSize.height
            following = distanceFromEnd <= Self.followThreshold
        }
        .onChange(of: transcript) {
            if following { position.scrollTo(edge: .bottom) }
        }
        .overlay(alignment: .bottom) {
            if !following {
                Button("Jump to Latest", systemImage: "arrow.down") {
                    following = true
                    withAnimation { position.scrollTo(edge: .bottom) }
                }
                .buttonStyle(.glass)
                .padding(.bottom, 12)
                .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
        }
        .animation(.default, value: following)
    }
}

extension View {
    /// The type and column width that transcripts are read in.
    func transcriptBody() -> some View {
        font(.title3)
            .lineSpacing(5)
            .textSelection(.enabled)
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding()
    }
}

/// A paragraph whose settled text is followed by the model's still-changing guess.
private struct ParagraphText: View {
    let settled: String
    let volatile: String

    var body: some View {
        Text(attributed)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var attributed: AttributedString {
        var result = AttributedString(settled)
        guard !volatile.isEmpty else { return result }
        var tail = AttributedString(settled.isEmpty ? volatile : " " + volatile)
        tail.foregroundColor = .secondary
        result.append(tail)
        return result
    }
}

// MARK: - Controls

private struct TranscriptionControls: View {
    let session: TranscriptionSession

    var body: some View {
        VStack(spacing: 12) {
            VStack(spacing: 4) {
                TranscriptionStatus(phase: session.phase)
                if session.missedAudio >= 1 {
                    Label(
                        "Missed \(TranscriptionSession.describe(session.missedAudio)) of audio",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("transcription.missed")
                }
                if let failure = session.saveFailure {
                    Label("Not saved: \(failure)", systemImage: "externaldrive.badge.exclamationmark")
                        .foregroundStyle(.red)
                }
            }
            .font(.subheadline)
            .multilineTextAlignment(.center)
            Button(action: session.toggle) {
                Label(
                    session.isOn ? "Stop Transcribing" : "Start Transcribing",
                    systemImage: session.isOn ? "stop.fill" : "mic.fill"
                )
                .font(.headline)
                .frame(maxWidth: 420)
                .padding(.vertical, 6)
            }
            .buttonStyle(.glassProminent)
            .tint(session.isOn ? .red : .accentColor)
            .accessibilityIdentifier("transcription.toggle")
            .accessibilityValue(session.isOn ? "On" : "Off")
        }
        .padding()
        .frame(maxWidth: .infinity)
    }
}

private struct TranscriptionStatus: View {
    let phase: TranscriptionSession.Phase

    var body: some View {
        Group {
            switch phase {
            case .idle:
                Label("Off", systemImage: "mic.slash")
            case .preparing(let progress?):
                ProgressView(value: progress) {
                    Text("Downloading speech model… \(progress, format: .percent.precision(.fractionLength(0)))")
                }
                .frame(maxWidth: 420)
            case .preparing(nil):
                Label("Preparing speech model…", systemImage: "hourglass")
            case .listening:
                Label("Listening", systemImage: "waveform")
                    .symbolEffect(.variableColor.iterative)
                    .foregroundStyle(.tint)
            case .paused:
                Label("Paused while something else is using the microphone", systemImage: "pause.circle")
            case .recovering(let message):
                Label("Reconnecting… \(message)", systemImage: "arrow.clockwise")
            case .finishing:
                Label("Finishing…", systemImage: "hourglass")
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .accessibilityIdentifier("transcription.status")
    }
}

private struct EnginePicker: View {
    @Bindable var session: TranscriptionSession

    var body: some View {
        Menu("Speech Model", systemImage: "slider.horizontal.3") {
            Picker("Speech Model", selection: $session.engineID) {
                ForEach(TranscriptionEngineID.allCases) { engine in
                    let unavailable = session.unavailableEngines.contains(engine)
                    Button {} label: {
                        Text(engine.title)
                        Text(unavailable ? "Not supported on this device" : engine.summary)
                    }
                    .tag(engine)
                    .disabled(unavailable)
                }
            }
        }
        .disabled(!session.canChangeEngine)
    }
}

#if DEBUG
#Preview {
    NavigationStack {
        TranscriptionView()
    }
    .environment(TranscriptionSession.scripted(store: .temporary()))
}
#endif
