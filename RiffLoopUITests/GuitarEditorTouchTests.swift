import XCTest

final class GuitarEditorTouchTests: XCTestCase {
    func testOriginalPageGesturesKeepScoreEditableAndSavedProgressReopens() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication(), id = UUID()
        app.launchEnvironment["RIFFLOOP_WORKSPACE_UI_TEST_CASE"] = id.uuidString
        app.launchEnvironment["RIFFLOOP_SOURCE_GESTURE_TEST"] = "1"
        app.launch()
        let material = app.buttons["workspace.open.UI删除A-照片-\(id.uuidString).png"]
        XCTAssertTrue(material.waitForExistence(timeout: 20))
        material.tap()
        let web = app.webViews
        let fret = web.staticTexts["17"].firstMatch
        XCTAssertTrue(fret.waitForExistence(timeout: 25))
        let original = web.descendants(matching: .any).matching(identifier: "原图").firstMatch
        original.tap()
        XCTAssertTrue(web.staticTexts["第 1 页 · 识别框 1"].firstMatch.waitForExistence(timeout: 10))
        let baseline = fret.frame
        let keypad = web.buttons["5"].firstMatch
        let keypadY = keypad.frame.midY
        func assertEditingLayout(_ action: String, file: StaticString = #filePath, line: UInt = #line) {
            let current = fret.frame
            XCTAssertEqual(current.midX, baseline.midX, accuracy: 2, action, file: file, line: line)
            XCTAssertEqual(current.midY, baseline.midY, accuracy: 2, action, file: file, line: line)
            XCTAssertEqual(keypad.frame.midY, keypadY, accuracy: 2, action, file: file, line: line)
        }
        web.descendants(matching: .any).matching(identifier: "查看整页原谱").firstMatch.tap()
        let page = app.descendants(matching: .any).matching(identifier: "score.original.page").firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 10))
        let fit = web.buttons["放大原谱至适宽"].firstMatch
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: fit)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed)
        XCTAssertTrue(fret.exists)
        assertEditingLayout("Switching from the crop to the full original must keep the score and controls in place")
        XCTAssertLessThan(page.frame.maxY, baseline.minY, "Only the reference strip should receive original-page gestures")
        func pixels() throws -> Data {
            let bitmap = try XCTUnwrap(page.screenshot().image.cgImage)
            return try XCTUnwrap(bitmap.dataProvider?.data) as Data
        }
        page.pinch(withScale: 2.5, velocity: 1.5)
        XCTAssertTrue(web.buttons["整页适配"].firstMatch.waitForExistence(timeout: 5), "PDFKit must report the user's pinch")
        assertEditingLayout("Pinching the original must not move the score or controls")
        let zoomed = try pixels()
        let center = CGVector(dx: 0.5, dy: 0.5)
        page.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)).press(forDuration: 0.08,
            thenDragTo: page.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)))
        XCTAssertFalse(zoomed == (try pixels()), "Dragging the enlarged reference must move its content")
        assertEditingLayout("Panning the original must not move the score or controls")
        web.descendants(matching: .any).matching(identifier: "查看当前识别框").firstMatch.tap()
        XCTAssertTrue(page.waitForNonExistence(timeout: 5))
        assertEditingLayout("Returning to the reference crop must preserve the editing layout")
        web.descendants(matching: .any).matching(identifier: "查看整页原谱").firstMatch.tap()
        XCTAssertTrue(page.waitForExistence(timeout: 5))
        fret.coordinate(withNormalizedOffset: center).tap()
        let position = web.staticTexts["第 2 拍位 · 第 2 弦"].firstMatch
        XCTAssertTrue(position.waitForExistence(timeout: 5))
        let snapshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        snapshot.name = "Inline-original-selected-note-mini"
        snapshot.lifetime = .keepAlways
        add(snapshot)
        web.buttons["2"].firstMatch.tap()
        web.buttons["5"].firstMatch.tap()
        XCTAssertTrue(page.exists, "An edit on the same page must keep the original open")
        web.buttons["保存进度"].firstMatch.tap()
        XCTAssertTrue(web.buttons["已保存"].firstMatch.waitForExistence(timeout: 10))
        web.buttons["返回"].firstMatch.tap()
        XCTAssertTrue(material.waitForExistence(timeout: 10))
        XCTAssertFalse(app.alerts.firstMatch.exists)
        material.tap()
        XCTAssertTrue(position.waitForExistence(timeout: 25))
        XCTAssertTrue(web.staticTexts["25"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(fret.exists)
    }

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
        let symbolWidth = palmMute.frame.width
        palmMute.doubleTap()
        let name = web.staticTexts["掌根闷音 P.M."].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertEqual(palmMute.frame.width, symbolWidth, accuracy: 1, "Showing a technique name must not zoom the editor")
        XCTAssertTrue(web.buttons["返回"].firstMatch.isHittable, "The header stays inside the visible page")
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
