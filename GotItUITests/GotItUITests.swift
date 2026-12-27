import XCTest

final class GotItUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testLaunchShowsHomePlaceholder() {
        let app = XCUIApplication()
        app.launch()

        XCTAssertTrue(app.staticTexts["Nothing here yet"].waitForExistence(timeout: 10))
    }
}
