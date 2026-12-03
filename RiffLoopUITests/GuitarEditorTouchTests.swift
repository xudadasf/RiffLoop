import XCTest

final class GuitarEditorTouchTests: XCTestCase {
    func testTechniqueSearchWithIPadKeyboardAppliesAnUndoableEdit() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchEnvironment["RIFFLOOP_EDITOR_TOUCH_TEST"] = "1"
        app.launch()
        let web = app.webViews
        XCTAssertTrue(web.staticTexts["17"].firstMatch.waitForExistence(timeout: 25))
        // The transparent score target receives touches above the printed fret.
        web.staticTexts["17"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(web.staticTexts["第 2 拍位 · 第 2 弦"].waitForExistence(timeout: 5))
        web.buttons["搜索技巧"].firstMatch.tap()
        let query = web.searchFields["搜索技巧名称或符号"].firstMatch
        XCTAssertTrue(query.waitForExistence(timeout: 5))
        query.tap()
        query.typeText("P")
        let done = web.buttons["完成"].firstMatch
        XCTAssertTrue(done.isHittable)
        let doneTop = done.frame.minY
        query.typeText(".M.")
        let result = web.buttons["掌根闷音 P.M."].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertTrue(result.isEnabled)
        XCTAssertEqual(done.frame.minY, doneTop, accuracy: 1, "Filtering with the keyboard open must not move the sheet")
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = "Technique-search-keyboard-mini"
        image.lifetime = .keepAlways
        add(image)
        result.tap()
        XCTAssertTrue(query.waitForNonExistence(timeout: 5))
        let undo = web.buttons["撤销"].firstMatch
        XCTAssertTrue(undo.isEnabled)
        undo.tap()
        XCTAssertFalse(undo.isEnabled)
    }

    func testDoubleTapTechniqueOnlyShowsNameAndSingleTapEdits() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchEnvironment["RIFFLOOP_EDITOR_TOUCH_TEST"] = "1"
        app.launch()
        let web = app.webViews
        XCTAssertTrue(web.staticTexts["17"].firstMatch.waitForExistence(timeout: 25))
        web.staticTexts["17"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(web.staticTexts["第 2 拍位 · 第 2 弦"].waitForExistence(timeout: 5))
        let undo = web.buttons["撤销"].firstMatch
        XCTAssertFalse(undo.isEnabled)
        web.buttons["效果"].firstMatch.tap()
        // WebKit exposes aria-pressed technique controls as switches.
        let palmMute = web.switches["掌根闷音 P.M."].firstMatch
        XCTAssertTrue(palmMute.waitForExistence(timeout: 5))
        XCTAssertTrue(palmMute.isEnabled)
        palmMute.doubleTap()
        let name = web.staticTexts["掌根闷音 P.M."].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertFalse(undo.isEnabled, "Asking for the symbol name must not edit the score")
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = "Technique-double-tap-mini"
        image.lifetime = .keepAlways
        add(image)
        web.buttons["节奏"].firstMatch.tap()
        XCTAssertTrue(name.waitForNonExistence(timeout: 5))
        web.buttons["效果"].firstMatch.tap()
        palmMute.tap()
        let edited = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: undo)
        XCTAssertEqual(XCTWaiter.wait(for: [edited], timeout: 5), .completed)
        undo.tap()
        XCTAssertFalse(undo.isEnabled, "A single tap must add exactly one undoable edit")
    }

    func testHoldingJoystickMovesAcrossStringsAndStopsAtLastString() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchEnvironment["RIFFLOOP_EDITOR_TOUCH_TEST"] = "1"
        app.launch()
        let web = app.webViews
        let center = web.buttons["定位当前音符"].firstMatch
        let down = web.buttons["下弦"].firstMatch
        XCTAssertTrue(web.staticTexts["17"].firstMatch.waitForExistence(timeout: 25))
        XCTAssertTrue(center.exists && down.exists)
        let middle = CGVector(dx: 0.5, dy: 0.5)
        center.coordinate(withNormalizedOffset: middle).press(forDuration: 0.1,
            thenDragTo: down.coordinate(withNormalizedOffset: middle),
            withVelocity: .default, thenHoldForDuration: 1.8)
        XCTAssertTrue(web.staticTexts["第 1 拍位 · 第 6 弦"].waitForExistence(timeout: 5))
    }

    func testHoldAndDragCopiesOnlyTwoNotesInABar() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchEnvironment["RIFFLOOP_EDITOR_TOUCH_TEST"] = "1"
        app.launch()

        let web = app.webViews
        // Touch the printed frets, as a player would. WebKit exposes these SVG
        // numbers as static text independently of the transparent hit targets.
        let first = web.staticTexts["17"].firstMatch
        let second = web.staticTexts["18"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 25))
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        let middle = CGVector(dx: 0.5, dy: 0.5)
        second.coordinate(withNormalizedOffset: middle).press(forDuration: 0.8, thenDragTo: first.coordinate(withNormalizedOffset: middle))
        XCTAssertTrue(web.staticTexts["已选 2 个音符"].waitForExistence(timeout: 5))
        web.buttons["复制"].tap()
        web.buttons["粘贴"].tap()
        XCTAssertTrue(web.staticTexts["第 5 拍位 · 第 2 弦"].waitForExistence(timeout: 10))
        web.buttons["撤销"].tap()
        XCTAssertTrue(web.staticTexts["已选 2 个音符"].waitForExistence(timeout: 5))
    }
}
