import XCTest
@testable import SnapNoteCore

final class AppearanceTests: XCTestCase {
    func testSystemUsesCreamAndGraphiteWhileExplicitThemesStayFixed() {
        XCTAssertEqual(AppearanceMode.system.theme(systemIsDark: false), .cream)
        XCTAssertEqual(AppearanceMode.system.theme(systemIsDark: true), .graphite)
        for dark in [false, true] {
            XCTAssertEqual(AppearanceMode.light.theme(systemIsDark: dark), .cream)
            XCTAssertEqual(AppearanceMode.fog.theme(systemIsDark: dark), .fog)
            XCTAssertEqual(AppearanceMode.dark.theme(systemIsDark: dark), .graphite)
        }
    }

    @MainActor
    func testPreviousChoicesAndCustomFontSurviveRelaunch() throws {
        let suite = "SnapNoteTests.appearance.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let firstRun = AppSettings(defaults: defaults)
        XCTAssertEqual(firstRun.appearanceMode, .system)
        XCTAssertEqual(firstRun.fontSize, 15)
        firstRun.fontSize = 13

        for (value, mode) in [("light", AppearanceMode.light), ("dark", .dark), ("system", .system)] {
            defaults.set(value, forKey: "snapnote.appearanceMode")
            XCTAssertEqual(AppSettings(defaults: defaults).appearanceMode, mode)
        }
        firstRun.appearanceMode = .fog
        let reopened = AppSettings(defaults: defaults)
        XCTAssertEqual(reopened.appearanceMode, .fog)
        XCTAssertEqual(reopened.fontSize, 13)
        defaults.set("unknown", forKey: "snapnote.appearanceMode")
        XCTAssertEqual(AppSettings(defaults: defaults).appearanceMode, .system)
    }
}
