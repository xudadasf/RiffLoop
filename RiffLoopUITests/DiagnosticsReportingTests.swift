import XCTest

final class DiagnosticsReportingTests: XCTestCase {
    func testHomeMoreMenuReportsLocallyAndKeepsRecordAccess() {
        let app = XCUIApplication()
        continueAfterFailure = false
        app.launch()
        defer { app.terminate() }
        let more = app.buttons["home.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 15))
        XCTAssertGreaterThanOrEqual(more.frame.width, 44)
        XCTAssertGreaterThanOrEqual(more.frame.height, 44)
        more.tap()
        let report = app.buttons["diagnostics.report"]
        XCTAssertTrue(report.waitForExistence(timeout: 5))
        report.tap()
        let confirmation = app.alerts["异常报告"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 10))
        XCTAssertTrue(confirmation.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "已标记异常")).firstMatch.exists)
        confirmation.buttons["好"].tap()
        more.tap()
        app.buttons["diagnostics.open"].tap()
        XCTAssertTrue(app.navigationBars["异常复现记录"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["diagnostics.mark"].exists)
    }
}
