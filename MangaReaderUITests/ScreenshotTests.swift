import XCTest

/// 仅用于生成 README 展示截图（`scripts/capture-screenshots.sh`），不参与 CI。
/// 全程只使用内置原创示例漫画《星穹回响》，不接触任何版权素材。
///
/// 截图由外部脚本用 `simctl io screenshot` 完成（XCUITest 在 iPad 横屏下截图方向会错乱）：
/// 测试在 /tmp/mr-snap/<name>.request 写标记并等待脚本生成 <name>.done。
final class ScreenshotTests: XCTestCase {
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    private let syncDir = "/tmp/mr-snap"

    override func setUpWithError() throws {
        continueAfterFailure = false
        try? FileManager.default.createDirectory(atPath: syncDir, withIntermediateDirectories: true)
    }

    /// 请求脚本截图并等待完成（最长 30 秒）。
    private func snap(_ name: String) {
        let request = "\(syncDir)/\(name).request"
        let done = "\(syncDir)/\(name).done"
        try? FileManager.default.removeItem(atPath: done)
        FileManager.default.createFile(atPath: request, contents: nil)
        let deadline = Date().addingTimeInterval(30)
        while !FileManager.default.fileExists(atPath: done), Date() < deadline {
            Thread.sleep(forTimeInterval: 0.2)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: done), "截图脚本未响应：\(name)")
    }

    @MainActor
    func testCaptureShowcaseScreens() throws {
        let prefix = isPad ? "ipad" : "iphone"
        if isPad { XCUIDevice.shared.orientation = .landscapeLeft }

        // 1) 首次启动：打开内置示例漫画进入阅读器（导入在主线程同步执行，需耐心等待）
        let app = XCUIApplication()
        app.launch()
        let demo = app.buttons["先体验 1 本内置示例漫画"]
        XCTAssertTrue(demo.waitForExistence(timeout: 20), "未找到内置示例漫画入口")
        demo.tap()

        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: demo)
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 60), .completed, "示例漫画导入超时")

        // 2) 纯净阅读画面
        sleep(6)
        snap("\(prefix)-reader")

        // 3) 轻点中央唤出 HUD
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        sleep(2)
        snap("\(prefix)-reader-hud")

        // 4) 重启后书架已包含示例漫画
        app.terminate()
        app.launch()
        sleep(5)
        snap("\(prefix)-bookshelf")
    }
}
