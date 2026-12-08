import XCTest

final class VersoUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func launchApp() -> XCUIApplication {
        let app = XCUIApplication()
        // Isolate projects, history and settings from the developer's real data.
        app.launchEnvironment["XCTestConfigurationFilePath"] = "ui-tests"
        app.launch()
        return app
    }

    func testTemplateDefaultNamesAreValidAndReadable() {
        let app = launchApp()
        defer { app.terminate() }

        let newProject = app.buttons["newProject"].firstMatch
        XCTAssertTrue(newProject.waitForExistence(timeout: 10))
        app.activate()
        newProject.click()

        let blank = app.buttons["template-blank"].firstMatch
        XCTAssertTrue(blank.waitForExistence(timeout: 5))
        blank.tap()
        XCTAssertEqual(app.textFields["projectName"].value as? String, "Untitled Project")
        XCTAssertTrue(app.buttons["createProject"].exists)
    }

    func testSampleProjectCompilesToAPDF() throws {
        let hasTeX = FileManager.default.isExecutableFile(atPath: "/Library/TeX/texbin/latexmk")
            || FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/latexmk")
            || FileManager.default.isExecutableFile(atPath: "/usr/local/bin/latexmk")
        try XCTSkipIf(!hasTeX, "TeX is not installed; the TeX integration job runs this test.")

        let app = launchApp()
        defer { app.terminate() }

        let sample = app.buttons["openSampleProject"].firstMatch
        XCTAssertTrue(sample.waitForExistence(timeout: 10))
        app.activate()
        XCTAssertTrue(sample.isHittable)
        sample.click()

        let compiled = app.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Compiled in")).firstMatch
        if !compiled.waitForExistence(timeout: 30) {
            print("sheets=\(app.sheets.count) dialogs=\(app.dialogs.count) alerts=\(app.alerts.count)")
            print("UI HIERARCHY AFTER COMPILE WAIT:\n\(app.debugDescription)")
            XCTFail("The sample project did not compile")
        }

        let editor = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "LaTeX editor: main.tex")).firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 5), "The editor needs an accessible name")
        let pdf = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "document")).firstMatch
        XCTAssertTrue(pdf.waitForExistence(timeout: 5), "The compiled PDF should be visible")
    }
}