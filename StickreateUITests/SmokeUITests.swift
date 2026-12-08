import Foundation
import XCTest

/// Walks every top-level screen and attaches a named screenshot at each stop.
///
/// Elements are addressed by accessibility identifier (spec section 10), never by
/// English label, so the suite also runs in other languages. Light/dark is not
/// controlled here, because XCTest cannot change the simulator appearance; CI
/// sets it with `simctl ui` and passes a prefix through
/// `TEST_RUNNER_SCREENSHOT_MODE`, which xcodebuild forwards to this process as
/// `SCREENSHOT_MODE`.
final class SmokeUITests: XCTestCase {
    private var app: XCUIApplication!

    /// `light` / `dark` when CI sets it, `unknown` when run from Xcode.
    private let mode = ProcessInfo.processInfo.environment["SCREENSHOT_MODE"] ?? "unknown"

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launch()
    }

    func testSmokeEveryTopLevelScreen() throws {
        XCTAssertTrue(element("tab.packs").waitForExistence(timeout: 30), "tab bar never appeared")
        dismissOnboarding()
        XCTAssertTrue(element("library.emptyState").waitForExistence(timeout: 15), "empty library never appeared")
        snap("01-library-empty")

        openNewPack()
        snap("02-pack-detail-empty")

        backToLibrary()
        XCTAssertTrue(element("library.list").waitForExistence(timeout: 15), "library with a pack never appeared")
        snap("03-library-with-pack")

        element("tab.create").tap()
        XCTAssertTrue(element("create.emptyState").waitForExistence(timeout: 20), "create tab did not open")
        snap("04-create-empty")

        element("tab.settings").tap()
        XCTAssertTrue(element("settings.list").waitForExistence(timeout: 20), "settings did not open")
        snap("05-settings")

        let diagnostics = element("settings.diagnostics")
        for _ in 0..<6 where !(diagnostics.exists && diagnostics.isHittable) {
            app.swipeUp()
        }
        diagnostics.tap()
        XCTAssertTrue(app.navigationBars.element(boundBy: 0).waitForExistence(timeout: 10), "diagnostics did not open")
        snap("06-diagnostics")
    }

    // MARK: - Navigation helpers

    /// Looks an element up by identifier regardless of its accessibility type.
    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func dismissOnboarding() {
        let notNow = element("onboarding.notNow")
        if notNow.waitForExistence(timeout: 8) {
            notNow.tap()
            XCTAssertTrue(notNow.waitForNonExistence(timeout: 10), "welcome sheet did not close")
        }
    }

    /// Prefers the empty-state action and falls back to the New menu when the
    /// library already has packs.
    private func openNewPack() {
        let emptyAction = element("library.emptyState.primaryAction")
        if emptyAction.exists && emptyAction.isHittable {
            emptyAction.tap()
        } else {
            let menu = element("library.newMenu")
            XCTAssertTrue(menu.waitForExistence(timeout: 15), "library toolbar has no New menu")
            menu.tap()
            let newPack = element("library.newPack")
            XCTAssertTrue(newPack.waitForExistence(timeout: 10), "New Pack menu item missing")
            newPack.tap()
        }
        XCTAssertTrue(element("pack.emptyState").waitForExistence(timeout: 20), "pack detail did not open")
    }

    /// The system back button is the first button in the navigation bar.
    private func backToLibrary() {
        let back = app.navigationBars.buttons.element(boundBy: 0)
        XCTAssertTrue(back.waitForExistence(timeout: 10), "pack detail has no back button")
        back.tap()
        XCTAssertTrue(element("library.newMenu").waitForExistence(timeout: 15), "did not return to the library")
    }

    // MARK: - Attachments

    private func snap(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "\(mode)-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
