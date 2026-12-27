import XCTest

/// These paths work with just the public, offline catalog. No paired game or saves.
@MainActor final class WikiTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
    }

    private func openCard(_ label: String) {
        let card = app.buttons[label].firstMatch
        XCTAssertTrue(app.buttons["素材反查"].firstMatch.waitForExistence(timeout: 25), app.debugDescription)
        for _ in 0..<5 {
            if card.exists && card.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(card.exists && card.isHittable, app.debugDescription)
        card.tap()
    }

    private func recordScreen(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testQuestDirectory() {
        openCard("支线任务")
        let row = app.buttons["side-quest-row-q001"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
        row.tap()
        let npc = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "神秘的女人")).firstMatch
        XCTAssertTrue(npc.waitForExistence(timeout: 10), app.debugDescription)
        recordScreen("quest")
    }

    func testOfflineMap() {
        openCard("地图与采集")
        let row = app.buttons["row-area:ETV"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 12), app.debugDescription)
        row.tap()
        XCTAssertTrue(app.staticTexts["article-title"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        let submap = app.buttons["link-map:ETV_0101"].firstMatch
        XCTAssertTrue(submap.waitForExistence(timeout: 8), app.debugDescription)
        submap.tap()
        // The point picker is shared by the grid and user-provided map backgrounds.
        let picker = app.buttons["map-point-picker"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 8), app.debugDescription)
        recordScreen("map")
    }

    private func firstRow() -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'row-'")).firstMatch
    }

    func testOfflineMonster() {
        openCard("怪物图鉴")
        let first = firstRow()
        XCTAssertTrue(first.waitForExistence(timeout: 12), app.debugDescription)
        first.tap()
        XCTAssertTrue(app.staticTexts["article-title"].firstMatch.waitForExistence(timeout: 8))
        let initial = bookmarkButton()
        let label = initial.label
        initial.tap()
        let toggled = bookmarkButton()
        XCTAssertNotEqual(toggled.label, label)
        toggled.tap()
        XCTAssertEqual(bookmarkButton().label, label)
    }

    // A compact vertical toolbar moves the bookmark into the system overflow menu.
    private func bookmarkButton() -> XCUIElement {
        let direct = app.buttons["monster-bookmark"].firstMatch
        if direct.exists && direct.isHittable { return direct }
        let overflow = app.buttons.matching(NSPredicate(format:
            "identifier CONTAINS 'OverflowBarButtonItem' OR label IN %@", ["更多", "More"])).firstMatch
        XCTAssertTrue(overflow.waitForExistence(timeout: 5), app.debugDescription)
        overflow.tap()
        let action = app.buttons.matching(NSPredicate(format:
            "identifier == 'monster-bookmark' OR label IN %@", ["收藏", "取消收藏"])).firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 5), app.debugDescription)
        return action
    }

    func testOfflineMaterial() {
        XCTAssertTrue(app.buttons["素材反查"].firstMatch.waitForExistence(timeout: 25))
        recordScreen("home")
        openCard("素材反查")
        let row = firstRow()
        XCTAssertTrue(row.waitForExistence(timeout: 12), app.debugDescription)
        row.tap()
        XCTAssertTrue(app.staticTexts["article-title"].firstMatch.waitForExistence(timeout: 8))
    }
}
