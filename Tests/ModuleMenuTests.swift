import XCTest

final class ModuleMenuTests: XCTestCase {
    @MainActor
    func testToolsBeforeConnection() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        let errors = app.buttons["Ошибки"].firstMatch
        XCTAssertTrue(errors.waitForExistence(timeout: 20))
        errors.tap()

        for module in ["engine", "transmission"] {
            let card = app.buttons["module." + module]
            XCTAssertTrue(card.waitForExistence(timeout: 10))
            card.tap()
            for code in ["02", "07", "08", "10"] {
                let button = app.buttons["function." + code]
                XCTAssertTrue(button.waitForExistence(timeout: 5))
                XCTAssertTrue(button.isHittable)
            }

            app.buttons["function.07"].tap()
            XCTAssertTrue(app.staticTexts["Короткая кодировка"].waitForExistence(timeout: 4))
            app.buttons["function.08"].tap()
            XCTAssertTrue(app.buttons["Прочитать группу"].waitForExistence(timeout: 4))
            app.buttons["function.10"].tap()
            if module == "engine" {
                XCTAssertTrue(app.buttons["Прочитать коррекции"].waitForExistence(timeout: 4))
                XCTAssertFalse(app.buttons["Прочитать коррекции"].isEnabled)
            } else {
                XCTAssertFalse(app.buttons["Прочитать коррекции"].exists)
                XCTAssertTrue(app.staticTexts["Адаптация · АКПП · Tiptronic"].waitForExistence(timeout: 4))
            }
            app.navigationBars.buttons.firstMatch.tap()
        }
    }
}
