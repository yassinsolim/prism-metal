import XCTest

final class StudioUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launch()
        return app
    }

    @MainActor
    private func waitForSamples(_ count: Int, in app: XCUIApplication) {
        let badge = app.descendants(matching: .any)["sample-count"].firstMatch
        XCTAssertTrue(badge.waitForExistence(timeout: 60))
        let reached = NSPredicate { _, _ in Int(badge.value as? String ?? "") ?? 0 >= count }
        wait(for: [XCTNSPredicateExpectation(predicate: reached, object: nil)], timeout: 120)
    }

    @MainActor
    func testRenderConvergesAndContinuesAfterOrbiting() {
        let app = launch()
        waitForSamples(4, in: app)
        let viewport = app.descendants(matching: .any)["viewport"].firstMatch
        let before = viewport.value as? String
        XCTAssertEqual(before, "Azimuth 0 degrees, elevation 0 degrees")

        let middle = viewport.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        middle.press(forDuration: 0.1, thenDragTo: middle.withOffset(CGVector(dx: -60, dy: 40)))
        XCTAssertNotEqual(viewport.value as? String, before)
        waitForSamples(4, in: app)

        app.buttons["Reset Camera"].firstMatch.tap()
        XCTAssertEqual(viewport.value as? String, before)
    }

    @MainActor
    func testEverySceneRenders() {
        let app = launch()
        for title in ["Obsidian & Chrome", "Automotive Studio", "Infinite Spheres", "Cornell Box"] {
            let button = app.buttons[title].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 60))
            button.tap()
            XCTAssertTrue(app.descendants(matching: .any)["\(title) viewport"].firstMatch.waitForExistence(timeout: 10))
            waitForSamples(2, in: app)
        }
    }

    @MainActor
    func testExportOffersToSaveThePicture() {
        let app = launch()
        waitForSamples(2, in: app)
        let export = app.buttons["Export PNG"].firstMatch
        for _ in 0..<4 where !export.isHittable { app.scrollViews.firstMatch.swipeUp() }
        export.tap()
        let save = app.buttons.matching(NSPredicate(format: "label IN {'Save', 'Move', 'Export'}")).firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 60))
    }
}
