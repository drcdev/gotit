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

    @MainActor
    func testAReviewedTaskIsSentToTheTaskManagerAndAnUnreviewedOneIsNot() {
        let app = XCUIApplication()
        // A stand-in answers as Mindwtr's server does. Nothing touches the network or the keychain.
        app.launchArguments = ["-scriptedTranscription"]
        app.launch()

        // Connect Mindwtr.
        openTab("Tasks", in: app)
        app.buttons["Task Manager"].tap()
        let address = app.textFields["taskManager.address"]
        XCTAssertTrue(address.waitForExistence(timeout: 10))
        address.tap()
        address.typeText("https://tasks.example.com/mcp")
        let token = app.secureTextFields["taskManager.token"]
        token.tap()
        token.typeText("a-token-of-at-least-16-characters")
        app.buttons["taskManager.connect"].tap()
        let connected = app.staticTexts.matching(identifier: "taskManager.connected")
        XCTAssertTrue(connected.matching(NSPredicate(format: "label CONTAINS %@", "Mindwtr")).firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(connected.matching(NSPredicate(format: "label CONTAINS %@", "tasks.example.com")).firstMatch.exists)
        // The token is never shown again once it has been taken.
        XCTAssertFalse(app.secureTextFields["taskManager.token"].exists)
        keep(app, "Task manager connected")
        app.buttons["Done"].tap()

        // Two tasks: one heard, one typed in.
        openTab("Transcribe", in: app)
        let toggle = app.buttons["transcription.toggle"]
        toggle.tap()
        let spoken = NSPredicate(format: "label CONTAINS %@", "send the report to Dana by Friday.")
        XCTAssertTrue(app.descendants(matching: .any).matching(spoken).firstMatch.waitForExistence(timeout: 20))
        toggle.tap()
        openTab("Tasks", in: app)
        app.buttons["Add Task"].tap()
        let title = app.descendants(matching: .any)["task.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        title.tap()
        title.typeText("Water the plants")
        app.buttons["Add"].tap()

        // Neither has been reviewed, so neither has gone anywhere.
        let heard = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Send the report to Dana")).firstMatch
        let typed = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Water the plants")).firstMatch
        XCTAssertTrue(heard.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["To Review"].exists)
        XCTAssertFalse(heard.label.contains("Sent to"))

        // Review the one that was heard. It is sent, and says so. The other stays where it is.
        heard.tap()
        let reviewed = app.switches["task.reviewed"]
        XCTAssertTrue(reviewed.waitForExistence(timeout: 10))
        turnOn(reviewed)
        keep(app, "Reviewing a task")
        app.buttons["Save"].tap()
        let sent = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Sent to Mindwtr")).firstMatch
        XCTAssertTrue(sent.waitForExistence(timeout: 10))
        XCTAssertTrue(sent.label.hasPrefix("Send the report to Dana"))
        XCTAssertTrue(app.staticTexts["Sent"].exists)
        XCTAssertTrue(app.staticTexts["To Review"].exists)
        XCTAssertFalse(typed.label.contains("Sent to"))
        keep(app, "One task sent, one still to review")

        // A sent task says where it went and can no longer be un-reviewed.
        sent.tap()
        XCTAssertTrue(app.descendants(matching: .any)["task.sent"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.switches["task.reviewed"].exists)
        app.buttons["Cancel"].tap()

        // Disconnecting forgets the server. What was sent stays sent.
        app.buttons["Task Manager"].tap()
        app.buttons["Disconnect"].tap()
        app.buttons.matching(identifier: "Disconnect").allElementsBoundByIndex.last?.tap()
        XCTAssertTrue(app.textFields["taskManager.address"].waitForExistence(timeout: 10))
        app.buttons["Done"].tap()
        XCTAssertTrue(sent.waitForExistence(timeout: 10))
    }

    @MainActor
    func testATaskManagerIsOnlyReachedOverAnEncryptedConnectionWithATokenItAccepts() {
        let app = XCUIApplication()
        app.launchArguments = ["-scriptedTranscription"]
        app.launch()

        openTab("Tasks", in: app)
        app.buttons["Task Manager"].tap()
        let address = app.textFields["taskManager.address"]
        XCTAssertTrue(address.waitForExistence(timeout: 10))
        address.tap()
        address.typeText("http://tasks.example.com/mcp")
        let token = app.secureTextFields["taskManager.token"]
        token.tap()
        token.typeText("wrong-token")
        app.buttons["taskManager.connect"].tap()
        let problem = app.staticTexts["taskManager.problem"]
        XCTAssertTrue(problem.waitForExistence(timeout: 10))
        XCTAssertTrue(problem.label.contains("https://"))

        // Encrypted now, and the stand-in turns this token away.
        address.tap(withNumberOfTaps: 3, numberOfTouches: 1)
        address.typeText("https://tasks.example.com/mcp")
        app.buttons["taskManager.connect"].tap()
        let refused = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "didn't accept that access token")).firstMatch
        XCTAssertTrue(refused.waitForExistence(timeout: 10))
        keep(app, "Token refused")
        XCTAssertFalse(app.staticTexts.matching(identifier: "taskManager.connected").firstMatch.exists)
        app.buttons["Done"].tap()
        XCTAssertTrue(app.navigationBars["Task Manager"].waitForNonExistence(timeout: 10))

        // With nothing connected, a task can still be reviewed. It stays on the device, and the list says so.
        let title = app.descendants(matching: .any)["task.title"]
        var taps = 0
        // A tap made while the sheet before is still sliding away lands on that sheet's backdrop.
        while !title.exists, taps < 3 {
            app.buttons["Add Task"].tap()
            taps += 1
            _ = title.waitForExistence(timeout: 4)
        }
        XCTAssertTrue(title.exists, "The new task sheet never opened after \(taps) taps")
        focus(title)
        title.typeText("Water the plants")
        turnOn(app.switches["task.reviewed"])
        app.buttons["Add"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Water the plants")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        XCTAssertTrue(row.label.contains("Reviewed"))
        XCTAssertFalse(row.label.contains("Sent to"))
        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "stay on this device until a task manager is connected")
        ).firstMatch.exists)
        keep(app, "Reviewed with nothing connected")
    }

    /// Taps a field until it is the one being typed into. A tap made while the keyboard of the sheet
    /// before is still on its way out can land without the field taking it.
    @MainActor
    private func focus(_ field: XCUIElement) {
        let isFocused = NSPredicate(format: "hasKeyboardFocus == true")
        for _ in 0..<3 {
            field.tap()
            if XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: isFocused, object: field)], timeout: 2) == .completed {
                return
            }
        }
        XCTFail("The field never took the keyboard")
    }

    /// A switch in a form only answers a tap on the switch itself, which is at the trailing end of its row.
    @MainActor
    private func turnOn(_ toggle: XCUIElement) {
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        if toggle.value as? String == "1" { return }
        let inner = toggle.switches.firstMatch
        if inner.exists { inner.tap() } else { toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap() }
        XCTAssertEqual(toggle.value as? String, "1")
    }

    /// Keeps a picture of the screen with the test's results, for looking at afterwards.
    @MainActor
    private func keep(_ app: XCUIApplication, _ name: String) {
        let picture = XCTAttachment(screenshot: app.screenshot())
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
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
