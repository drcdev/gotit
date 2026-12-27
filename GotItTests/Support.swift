import Foundation
import Testing
import UIKit
@testable import GotIt

/// Waits for `condition` to become true, and records a failure if it has not after five seconds.
func eventually(
    _ condition: () -> Bool,
    sourceLocation: SourceLocation = #_sourceLocation
) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while !condition() {
        guard ContinuousClock.now < deadline else {
            Issue.record("Condition was not met in time", sourceLocation: sourceLocation)
            throw CancellationError()
        }
        try await Task.sleep(for: .milliseconds(2))
    }
}

/// Apple's speech models are listed in the Simulator but cannot run there.
nonisolated var isSimulator: Bool {
    #if targetEnvironment(simulator)
    true
    #else
    false
    #endif
}

/// For tests that only read saved transcripts: nothing is being transcribed.
final class NoLiveTranscript: LiveTranscript {
    let savedFile: URL? = nil
    let savedBytes = 0
    let isTranscribing = false
}

/// The state of the device and the app, which decides how the system treats requests to the language model.
enum Conditions {
    static var appIsInFront: Bool {
        UIApplication.shared.applicationState == .active
    }

    /// For tests that run the language model on a device. On battery the system can turn away requests from
    /// an app that is not in front, so the screen is kept on, and a test that would only time out stops here instead.
    static func requireAppInFront(sourceLocation: SourceLocation = #_sourceLocation) throws {
        UIApplication.shared.isIdleTimerDisabled = true
        print("MEASURE conditions: \(summary)")
        try #require(appIsInFront, "Unlock the device and leave the app in front for this test", sourceLocation: sourceLocation)
    }

    static var summary: String {
        let app = switch UIApplication.shared.applicationState {
        case .active: "in front"
        case .inactive: "inactive"
        case .background: "in the background"
        @unknown default: "unknown"
        }
        UIDevice.current.isBatteryMonitoringEnabled = true
        let power = switch UIDevice.current.batteryState {
        case .unplugged: "on battery"
        case .charging: "charging"
        case .full: "plugged in, full"
        default: "power unknown"
        }
        let info = ProcessInfo.processInfo
        return "app \(app), device \(UIApplication.shared.isProtectedDataAvailable ? "unlocked" : "locked"), "
            + "\(power) at \(Int(UIDevice.current.batteryLevel * 100))%, "
            + "low power mode \(info.isLowPowerModeEnabled ? "on" : "off"), thermal state \(info.thermalState.rawValue), "
            + "\(info.operatingSystemVersionString)"
    }
}
