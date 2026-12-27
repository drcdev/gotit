#if DEBUG
import Foundation
import UIKit

/// Keeps a record of what happens to every request to the language model, for finding out how the
/// system treats the app in different states: in front, in the background, with the screen locked.
///
/// Used when the app is launched with `-backgroundProbe`. See docs/task-extraction.md.
nonisolated struct JournalingExtractor: TaskExtractor {
    let base: any TaskExtractor
    /// A text file that gets one line for each request.
    let journal: URL

    static let standardJournal = URL.documentsDirectory.appending(path: "extraction-journal.txt")

    func readiness() -> ExtractorReadiness {
        base.readiness()
    }

    func spot(_ request: ExtractionRequest) async throws -> [SpottedItem] {
        let before = await Self.conditions()
        let start = Date.now
        do {
            let items = try await base.spot(request)
            await note(start, before, "found \(items.count)")
            return items
        } catch {
            await note(start, before, "failed: \(error)")
            throw error
        }
    }

    private func note(_ start: Date, _ before: String, _ outcome: String) async {
        let seconds = String(format: "%.1f", Date.now.timeIntervalSince(start))
        let line = "\(start.formatted(.iso8601))\t\(seconds) s\tbefore: \(before)\tafter: \(await Self.conditions())\t\(outcome)\n"
        guard let data = line.data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: journal) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: journal)
        }
    }

    /// Where the app is and what state the device is in, in a few words.
    @MainActor private static func conditions() -> String {
        let app = switch UIApplication.shared.applicationState {
        case .active: "active"
        case .inactive: "inactive"
        case .background: "background"
        @unknown default: "unknown"
        }
        UIDevice.current.isBatteryMonitoringEnabled = true
        let power = switch UIDevice.current.batteryState {
        case .unplugged: "on battery"
        case .charging, .full: "plugged in"
        default: "power unknown"
        }
        let locked = UIApplication.shared.isProtectedDataAvailable ? "unlocked" : "locked"
        return "\(app), \(locked), \(power), thermal \(ProcessInfo.processInfo.thermalState.rawValue)"
    }
}
#endif
