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

    private func launch(id: UUID) {
        app = XCUIApplication()
        app.launchEnvironment["RIFFLOOP_WORKSPACE_UI_TEST_CASE"] = id.uuidString
        app.launch()
        XCTAssertTrue(app.navigationBars["识别与编辑"].waitForExistence(timeout: 20))
    }

    func testDeleteMaterialDoesNotNavigateAndOnlyRemovesConfirmedCopy() {
        let id = UUID()
        let first = "UI删除A-\(id.uuidString.prefix(8)).png"
        let second = "UI删除B-\(id.uuidString.prefix(8)).png"
        launch(id: id)
        let remove = app.buttons["workspace.delete.\(first)"]
        XCTAssertTrue(remove.waitForExistence(timeout: 10))
        remove.tap()
        let confirm = app.buttons["workspace.confirmDelete"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Delete must open confirmation, not the material editor")
        XCTAssertFalse(app.buttons["region.delete"].exists, "A delete tap must never activate the row's NavigationLink")
        XCTAssertTrue(confirm.label.contains(first))

        // iPad confirmation dialogs cancel when their outside region is tapped.
        let dismiss = app.otherElements["PopoverDismissRegion"]
        if dismiss.exists {
            dismiss.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.98)).tap()
        } else { app.buttons["取消"].tap() }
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
