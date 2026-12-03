import XCTest

final class ScoreWorkspaceInteractionTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDownWithError() throws {
        if (testRun?.failureCount ?? 0) > 0 {
            let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            attachment.name = "Workspace-material-deletion-failure"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        app?.terminate()
    }

    private func launch(id: UUID, withProgress: Bool = false) {
        app = XCUIApplication()
        app.launchEnvironment["RIFFLOOP_WORKSPACE_UI_TEST_CASE"] = id.uuidString
        if withProgress { app.launchEnvironment["RIFFLOOP_PROGRESS_DELETE_TEST"] = "1" }
        app.launch()
        XCTAssertTrue(app.navigationBars["识别与编辑"].waitForExistence(timeout: 20))
    }

    func testSingleMaterialProgressCanBeResumedCancelledAndDeletedWithoutRemovingMaterial() {
        let id = UUID()
        let first = "UI删除A-照片-\(id.uuidString).png"
        let second = "UI删除B-照片-\(id.uuidString).png"
        launch(id: id, withProgress: true)
        let remove = app.buttons["workspace.deleteProgress.\(first)"]
        let open = app.buttons["workspace.open.\(first)"]
        XCTAssertTrue(remove.waitForExistence(timeout: 10))
        XCTAssertGreaterThanOrEqual(remove.frame.height, 44)
        remove.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.5)).tap()
        let confirm = app.alerts.buttons["删除"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        XCTAssertTrue(app.alerts.staticTexts.containing(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
            first, "2 份历史版本")).firstMatch.exists)
        XCTAssertFalse(app.webViews.firstMatch.exists)
        app.alerts.buttons["取消"].tap()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))

        app.buttons["电吉他草稿"].tap()
        let active = app.buttons["progress.open.\(id.uuidString)"]
        XCTAssertTrue(active.waitForExistence(timeout: 10))
        let expand = app.buttons["历史版本（2）"].firstMatch
        XCTAssertTrue(expand.waitForExistence(timeout: 5))
        expand.tap()
        let older = app.buttons.matching(NSPredicate(format: "label == %@", "删除版本")).firstMatch
        XCTAssertTrue(older.waitForExistence(timeout: 5))
        older.tap()
        XCTAssertTrue(app.alerts["删除历史版本？"].waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(app.buttons["历史版本（1）"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(active.exists)
        app.navigationBars["电吉他曲谱"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(open.waitForExistence(timeout: 10))

        open.tap()
        XCTAssertTrue(app.webViews.staticTexts["17"].firstMatch.waitForExistence(timeout: 25),
                      "Opening the material must resume its latest corrections directly")
        app.webViews.buttons["返回"].firstMatch.tap()
        XCTAssertTrue(remove.waitForExistence(timeout: 10))
        remove.tap()
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        XCTAssertTrue(app.alerts.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "1 份历史版本")).firstMatch.exists)
        confirm.tap()
        XCTAssertTrue(remove.waitForNonExistence(timeout: 10))
        XCTAssertTrue(open.exists)
        XCTAssertTrue(app.buttons["workspace.open.\(second)"].exists)

        app.terminate()
        launch(id: id, withProgress: true)
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        XCTAssertFalse(remove.exists)
        open.tap()
        XCTAssertTrue(app.buttons["region.next"].waitForExistence(timeout: 10),
                      "With progress removed the surviving material opens its saved recognition regions")
        XCTAssertFalse(app.webViews.firstMatch.exists)
    }

    func testDeleteMaterialDoesNotNavigateAndOnlyRemovesConfirmedCopy() {
        let id = UUID()
        let first = "UI删除A-照片-\(id.uuidString).png"
        let second = "UI删除B-照片-\(id.uuidString).png"
        launch(id: id)
        let remove = app.buttons["workspace.delete.\(first)"]
        XCTAssertTrue(remove.waitForExistence(timeout: 10))
        XCTAssertGreaterThanOrEqual(remove.frame.height, 44)
        remove.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.5)).tap()
        let confirm = app.alerts.buttons["删除"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Delete must open confirmation, not the material editor")
        XCTAssertFalse(app.buttons["region.delete"].exists, "A delete tap must never activate the row's NavigationLink")
        XCTAssertTrue(app.alerts.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", first)).firstMatch.exists)
        app.alerts.buttons["取消"].tap()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["workspace.open.\(first)"].exists)
        XCTAssertTrue(app.buttons["workspace.open.\(second)"].exists)

        remove.tap()
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(remove.waitForNonExistence(timeout: 10), "Confirmed material must disappear from the list")
        XCTAssertTrue(app.buttons["workspace.open.\(second)"].exists)
        app.terminate()
        launch(id: id)
        XCTAssertFalse(app.buttons["workspace.open.\(first)"].exists, "Deletion must survive reopening the workspace")
        app.buttons["workspace.open.\(second)"].tap()
        XCTAssertTrue(app.buttons["region.next"].waitForExistence(timeout: 10), "Other materials must remain editable")
        app.buttons["region.back"].tap()
        let secondRemove = app.buttons["workspace.delete.\(second)"]
        XCTAssertTrue(secondRemove.waitForExistence(timeout: 5))
        secondRemove.tap()
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(secondRemove.waitForNonExistence(timeout: 10))
    }
}
