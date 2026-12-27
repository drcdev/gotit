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

    @MainActor
    func testATranscriptIsSavedAndCanBeOpenedAndDeleted() {
        let app = XCUIApplication()
        app.launchArguments = ["-scriptedTranscription"]
        app.launch()

        app.tabBars.buttons["Transcripts"].tap()
        XCTAssertTrue(app.staticTexts["No saved transcripts"].waitForExistence(timeout: 10))

        app.tabBars.buttons["Transcribe"].tap()
        let toggle = app.buttons["transcription.toggle"]
        toggle.tap()
        let spoken = NSPredicate(format: "label CONTAINS %@", "quick brown fox jumps over the lazy dog.")
        XCTAssertTrue(app.descendants(matching: .any).matching(spoken).firstMatch.waitForExistence(timeout: 10))
        toggle.tap()
        XCTAssertTrue(app.staticTexts["Off"].waitForExistence(timeout: 10))

        // The list shows the transcript by its opening words.
        app.tabBars.buttons["Transcripts"].tap()
        let row = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "The quick brown fox")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))

        row.tap()
        XCTAssertTrue(app.buttons["Delete"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts.matching(spoken).firstMatch.exists)

        app.buttons["Delete"].tap()
        app.buttons["Delete Transcript"].tap()
        XCTAssertTrue(app.staticTexts["No saved transcripts"].waitForExistence(timeout: 10))

        // Deleting the transcript that was on screen clears the screen too.
        app.tabBars.buttons["Transcribe"].tap()
        XCTAssertTrue(app.staticTexts["Nothing transcribed yet"].waitForExistence(timeout: 10))
    }
}
