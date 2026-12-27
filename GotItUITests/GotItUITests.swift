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

        openTab("Transcripts", in: app)
        XCTAssertTrue(app.staticTexts["No saved transcripts"].waitForExistence(timeout: 10))

        openTab("Transcribe", in: app)
        let toggle = app.buttons["transcription.toggle"]
        toggle.tap()
        let spoken = NSPredicate(format: "label CONTAINS %@", "quick brown fox jumps over the lazy dog.")
        XCTAssertTrue(app.descendants(matching: .any).matching(spoken).firstMatch.waitForExistence(timeout: 10))
        toggle.tap()
        XCTAssertTrue(app.staticTexts["Off"].waitForExistence(timeout: 10))

        // The list shows the transcript by its opening words.
        openTab("Transcripts", in: app)
        let row = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "The quick brown fox")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))

        row.tap()
        XCTAssertTrue(app.buttons["Delete"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts.matching(spoken).firstMatch.exists)

        app.buttons["Delete"].tap()
        app.buttons["Delete Transcript"].tap()
        XCTAssertTrue(app.staticTexts["No saved transcripts"].waitForExistence(timeout: 10))

        // Deleting the transcript that was on screen clears the screen too.
        openTab("Transcribe", in: app)
        XCTAssertTrue(app.staticTexts["Nothing transcribed yet"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testATaskSaidAloudIsListedAndCanBeChangedCompletedAndDeleted() {
        let app = XCUIApplication()
        // The script includes one thing to do, and a stand-in for the language model finds it.
        app.launchArguments = ["-scriptedTranscription"]
        app.launch()

        openTab("Tasks", in: app)
        XCTAssertTrue(app.staticTexts["No tasks yet"].waitForExistence(timeout: 10))

        openTab("Transcribe", in: app)
        let toggle = app.buttons["transcription.toggle"]
        toggle.tap()
        let spoken = NSPredicate(format: "label CONTAINS %@", "send the report to Dana by Friday.")
        XCTAssertTrue(app.descendants(matching: .any).matching(spoken).firstMatch.waitForExistence(timeout: 20))
        toggle.tap()
        XCTAssertTrue(app.staticTexts["Off"].waitForExistence(timeout: 10))

        // The task turns up on its own, with who it is for and when it is due.
        openTab("Tasks", in: app)
        let task = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Send the report to Dana"))
        XCTAssertTrue(task.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(task.firstMatch.label.contains("Assigned to Me"))
        XCTAssertTrue(task.firstMatch.label.contains("Due "))
        // The script says the same thing again and again, and the task is still listed once.
        XCTAssertEqual(task.count, 1)

        // Change who it is for. What was said is there to check it against.
        task.firstMatch.tap()
        let assignee = app.textFields["task.assignee"]
        XCTAssertTrue(assignee.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["task.quote"].label.contains("Remind me to send the report to Dana by Friday."))
        // Three taps select the name that is there, so that typing replaces it.
        assignee.tap(withNumberOfTaps: 3, numberOfTouches: 1)
        assignee.typeText("Priya")
        XCTAssertEqual(assignee.value as? String, "Priya")
        app.buttons["Save"].tap()
        XCTAssertTrue(task.firstMatch.waitForExistence(timeout: 10))
        let changed = NSPredicate(format: "label CONTAINS %@", "Assigned to Priya,")
        XCTAssertTrue(app.buttons.matching(changed).firstMatch.waitForExistence(timeout: 10))

        // Tick it off, then delete it.
        app.buttons["Mark as done"].tap()
        XCTAssertTrue(app.buttons["Mark as not done"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Done"].exists)
        task.firstMatch.tap()
        XCTAssertTrue(app.buttons["Delete Task"].waitForExistence(timeout: 10))
        app.buttons["Delete Task"].tap()
        app.buttons.matching(identifier: "Delete Task").allElementsBoundByIndex.last?.tap()
        XCTAssertTrue(app.staticTexts["No tasks yet"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testATaskCanBeAddedByHand() {
        let app = XCUIApplication()
        app.launchArguments = ["-scriptedTranscription"]
        app.launch()

        openTab("Tasks", in: app)
        app.buttons["Add Task"].tap()
        let title = app.descendants(matching: .any)["task.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Add"].isEnabled, "a task needs a title")
        title.tap()
        title.typeText("Water the plants")
        app.buttons["Add"].tap()

        XCTAssertTrue(app.buttons["Water the plants"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["No tasks yet"].exists)
    }

    /// The tabs run along the bottom on iPhone. On iPad they float at the top, where XCTest does not call them a tab bar.
    @MainActor
    private func openTab(_ name: String, in app: XCUIApplication) {
        let onPhone = app.tabBars.buttons[name]
        (onPhone.exists ? onPhone : app.buttons[name].firstMatch).tap()
    }

    /// Not a test of the app but a measurement of the system, run on a real device on request:
    ///
    ///     TEST_RUNNER_GOTIT_BACKGROUND_PROBE=1 xcodebuild test ... -only-testing:GotItUITests/GotItUITests/testBackgroundProbe
    ///
    /// It leaves the app transcribing in the background with the microphone on for five minutes, while the
    /// app writes what became of each language model request to `Documents/extraction-journal.txt`.
    @MainActor
    func testBackgroundProbe() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GOTIT_BACKGROUND_PROBE"] != nil, "Run on request only")
        let app = XCUIApplication()
        app.launchArguments = ["-backgroundProbe"]
        app.launch()

        let toggle = app.buttons["transcription.toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        toggle.tap()
        // The first time on a device, the system asks whether the app may use the microphone.
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons["Allow"].firstMatch
        if allow.waitForExistence(timeout: 5) { allow.tap() }
        XCTAssertEqual(toggle.value as? String, "On")

        // In front for a minute and a half, so that there is something to compare the background with.
        sleep(90)
        XCUIDevice.shared.press(.home)
        sleep(300)
        app.activate()
        sleep(75)

        XCTAssertEqual(toggle.value as? String, "On", "transcription should still be running")
        toggle.tap()
    }
}
