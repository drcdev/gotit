import Foundation

/// The on-device speech models the user can choose between.
nonisolated enum TranscriptionEngineID: String, CaseIterable, Identifiable, Sendable {
    case appleSpeech
    case appleSpeechAccurate
    case appleDictation
    case parakeet

    var id: Self { self }

    var title: String {
        switch self {
        case .appleSpeech: "Apple Speech"
        case .appleSpeechAccurate: "Apple Speech (Unhurried)"
        case .appleDictation: "Apple Dictation"
        case .parakeet: "Parakeet"
        }
    }

    var summary: String {
        switch self {
        case .appleSpeech: "Updates about once a second and corrects itself."
        case .appleSpeechAccurate: "Updates every few seconds, with more context."
        case .appleDictation: "Word by word. Less accurate. Works on older devices."
        case .parakeet: "About a second behind. No corrections. 1.1 GB download."
        }
    }

    func makeEngine() -> any TranscriptionEngine {
        switch self {
        case .appleSpeech: AppleSpeechEngine(model: .speech(fast: true))
        case .appleSpeechAccurate: AppleSpeechEngine(model: .speech(fast: false))
        case .appleDictation: AppleSpeechEngine(model: .dictation)
        case .parakeet: ParakeetEngine()
        }
    }
}
