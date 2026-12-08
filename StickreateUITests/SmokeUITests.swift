import Foundation
import XCTest

/// Walks every top-level screen and attaches a named screenshot at each stop.
///
/// No launch arguments are needed: the suite uses the accessibility labels the
/// app already ships. Light/dark is not controlled here, because XCTest cannot
/// change the simulator appearance; CI sets it with `simctl ui` and passes a
/// prefix through `TEST_RUNNER_SCREENSHOT_MODE`, which xcodebuild forwards to
/// this process as `SCREENSHOT_MODE`.
final class SmokeUITests: XCTestCase {
    private var app: XCUIApplication!

    /// `light` / `dark` when CI sets it, `unknown` when run from Xcode.
    private let mode = ProcessInfo.processInfo.environment["SCREENSHOT_MODE"] ?? "unknown"

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launch()
        dismissOnboarding()
    }

    func testSmokeEveryTopLevelScreen() throws {
        XCTAssertTrue(tabButton("Packs").waitForExistence(timeout: 30), "tab bar never appeared")
        snap("01-library-empty")

        openPackEditor()
        snap("02-pack-editor-empty")

        let addSticker = app.buttons["Add Sticker"].firstMatch
        XCTAssertTrue(addSticker.waitForExistence(timeout: 15), "empty pack has no Add Sticker action")
        addSticker.tap()

        let addSheet = app.navigationBars["Add Stickers"]
        XCTAssertTrue(addSheet.waitForExistence(timeout: 20), "add-sticker sheet did not appear")
        snap("03-add-sticker-sheet")

        addSheet.buttons["Cancel"].tap()
        XCTAssertTrue(addSheet.waitForNonExistence(withTimeout: 15), "cancelling the sheet did not close it")

        backToLibrary()
        snap("04-library-with-pack")

        tabButton("Settings").tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 20), "settings did not open")
        snap("05-settings")
    }

    // MARK: - Navigation helpers

    private func dismissOnboarding() {
        let gotIt = app.buttons["Dismiss the welcome card"]
        if gotIt.waitForExistence(timeout: 8) {
            gotIt.tap()
        }
    }

    /// Prefers the empty-state CTA (unambiguous) and falls back to the toolbar
    /// menu when the library already has packs.
    private func openPackEditor() {
        let emptyCTA = app.buttons["New Pack"].firstMatch
        if emptyCTA.exists && emptyCTA.isHittable {
            emptyCTA.tap()
        } else {
            let addMenu = app.buttons["Add packs or media"]
            XCTAssertTrue(addMenu.waitForExistence(timeout: 15), "library toolbar has no Add menu")
            addMenu.tap()
            let newPack = app.buttons["New Pack"].firstMatch
            XCTAssertTrue(newPack.waitForExistence(timeout: 10), "New Pack menu item missing")
            newPack.tap()
        }
        XCTAssertTrue(app.navigationBars["Untitled Pack"].waitForExistence(timeout: 20), "pack editor did not open")
    }

    private func backToLibrary() {
        let bar = app.navigationBars["Untitled Pack"]
        let labeledBack = bar.buttons["Sticker Packs"]
        if labeledBack.exists {
            labeledBack.tap()
        } else {
            bar.buttons.element(boundBy: 0).tap()
        }
        XCTAssertTrue(app.navigationBars["Sticker Packs"].waitForExistence(timeout: 15), "did not return to the library")
    }

    private func tabButton(_ name: String) -> XCUIElement {
        let inBar = app.tabBars.buttons[name]
        return inBar.exists ? inBar : app.buttons[name].firstMatch
    }

    // MARK: - Attachments

    private func snap(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "\(mode)-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
