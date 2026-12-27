import XCTest

final class GotItUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testTranscriptionTurnsOnShowsTextAndTurnsOff() {
        let app = XCUIApplication()
        // Plays a canned script instead of listening to the microphone.
        app.launchArguments = ["-scriptedTranscription"]
        app.launch()

        let toggle = app.buttons["transcription.toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        XCTAssertEqual(toggle.value as? String, "Off")
        XCTAssertTrue(app.staticTexts["Nothing transcribed yet"].exists)

        toggle.tap()
        XCTAssertEqual(toggle.value as? String, "On")
        let spoken = NSPredicate(format: "label CONTAINS %@", "quick brown fox jumps over the lazy dog")
        XCTAssertTrue(app.descendants(matching: .any).matching(spoken).firstMatch.waitForExistence(timeout: 10))

        toggle.tap()
        XCTAssertEqual(toggle.value as? String, "Off")
        XCTAssertTrue(app.staticTexts["Off"].waitForExistence(timeout: 10))
        // Switching off keeps what was transcribed.
        XCTAssertTrue(app.descendants(matching: .any).matching(spoken).firstMatch.exists)
    }
}
