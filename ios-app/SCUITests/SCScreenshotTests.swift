//
//  SCScreenshotTests.swift
//  上架前逐屏验收：用 XCUITest 真点真滑，把每一屏截成 PNG 存到 SC_SHOT_DIR。
//
//  为什么必须用 UI 测试而不是 simctl：
//  模拟器收不到脚本合成的鼠标事件（macOS 没给脚本进程辅助访问），
//  只有跑在模拟器里的 XCUITest 能真正注入触摸，也只有它能点系统弹窗
//  （相册授权、PhotoKit 删除确认）。
//

import XCTest

final class SCScreenshotTests: XCTestCase {

    /// 截图落盘目录（模拟器与宿主共用文件系统，直接写 Mac 路径）
    private lazy var outDir: String =
        ProcessInfo.processInfo.environment["SC_SHOT_DIR"] ?? NSTemporaryDirectory() + "scshots"

    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = true
        try? FileManager.default.createDirectory(atPath: outDir,
                                                 withIntermediateDirectories: true)
        app = XCUIApplication()
    }

    // MARK: 工具

    private func shot(_ name: String) {
        let img = XCUIScreen.main.screenshot()
        let url = URL(fileURLWithPath: outDir).appendingPathComponent("\(name).png")
        try? img.pngRepresentation.write(to: url)
        let att = XCTAttachment(screenshot: img)
        att.name = name
        att.lifetime = .keepAlways
        add(att)
        print("SHOT \(url.path)")
    }

    private func dump(_ name: String) {
        let url = URL(fileURLWithPath: outDir).appendingPathComponent("\(name).txt")
        try? app.debugDescription.write(to: url, atomically: true, encoding: .utf8)
        print("DUMP \(url.path)")
    }

    private func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
        app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
    }

    private var springboard: XCUIApplication {
        XCUIApplication(bundleIdentifier: "com.apple.springboard")
    }

    /// 上一轮跑挂了会把系统弹窗留在屏幕上，下一轮所有点击都会被它吃掉。
    /// 每个用例开头先按「否定键」清场（否定键在中英文两种语言下都要认）。
    private func dismissStrayAlerts() {
        for _ in 0..<3 {
            guard springboard.alerts.firstMatch.exists else { return }
            let alert = springboard.alerts.firstMatch
            print("STRAY alert = \(alert.buttons.allElementsBoundByIndex.map { $0.label })")
            if !tapAlertButton(named: negativeKeys) {
                alert.buttons.allElementsBoundByIndex.first?.tap()
            }
            usleep(600_000)
        }
    }

    /// 否定/取消键在系统弹窗上的所有写法（模拟器语言可能是英文，撇号还是 U+2019）
    private let negativeKeys = ["取消", "不允许", "Cancel", "Don’t Allow", "Don't Allow"]

    /// 在系统弹窗上按名字点一个键，点到了返回 true
    @discardableResult
    private func tapAlertButton(named keys: [String]) -> Bool {
        let alert = springboard.alerts.firstMatch
        guard alert.exists else { return false }
        for k in keys where alert.buttons[k].exists {
            alert.buttons[k].tap()
            return true
        }
        return false
    }

    /// 相册权限系统弹窗：打印按钮标题并选「允许完全访问」
    private func passPhotoAlertIfNeeded() {
        let sb = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        guard sb.alerts.firstMatch.waitForExistence(timeout: 6) else { return }
        let alert = sb.alerts.firstMatch
        print("ALERT buttons = \(alert.buttons.allElementsBoundByIndex.map { $0.label })")
        for k in ["允许完全访问", "允许访问所有照片", "Allow Full Access"] where alert.buttons[k].exists {
            alert.buttons[k].tap()
            return
        }
        alert.buttons.allElementsBoundByIndex.last?.tap()
    }

    /// 启动到主界面（必要时过授权）
    private func launchToDeck() {
        dismissStrayAlerts()
        app.launch()
        let grant = app.buttons["允许访问相册"]
        if grant.waitForExistence(timeout: 8) {
            grant.tap()
            passPhotoAlertIfNeeded()
        }
        if !app.buttons["trash"].waitForExistence(timeout: 15) {
            // 没进主界面就把现场拍下来，别让人对着一句断言失败瞎猜
            shot("launch-stuck")
            dump("launch-stuck")
        }
        XCTAssertTrue(app.buttons["trash"].exists, "没能进到主界面")
        sleep(3)   // 等第一张图解出来
    }

    /// 从卡片中心往左甩一张（滑动只是先标记，不会立刻删）
    private func swipeCard() {
        point(0.55, 0.5).press(forDuration: 0.05,
                               thenDragTo: point(0.03, 0.5),
                               withVelocity: .default,
                               thenHoldForDuration: 0.0)
        usleep(900_000)
    }

    // MARK: 01 权限 → 主界面

    func test01_LaunchAndGrant() {
        dismissStrayAlerts()
        app.launch()
        shot("01-permission")
        let grant = app.buttons["允许访问相册"]
        if grant.waitForExistence(timeout: 4) {
            grant.tap()
            passPhotoAlertIfNeeded()
        }
        XCTAssertTrue(app.buttons["trash"].waitForExistence(timeout: 10))
        sleep(3)
        shot("02-deck")
        dump("02-deck")
    }

    // MARK: 02 设置面板（含"背后能看见"和"点遮罩关闭"）

    func test02_Settings() {
        launchToDeck()
        app.buttons["slider.horizontal.3"].tap()
        sleep(1)
        shot("03-settings-top")
        dump("03-settings-top")

        // 面板内部滚到底，看「重置浏览进度」那一段。
        // x 必须贴左边缘（0.08）：面板中间有「强度」「每组张数」两条滑杆，
        // 从 x=0.5 往上拖会被滑杆吃掉，把「每组张数」直接拽到 1，
        // 后面的用例就只能拿到一张照片（第一次跑就是这么翻车的）。
        point(0.08, 0.85).press(forDuration: 0.05,
                               thenDragTo: point(0.08, 0.42),
                               withVelocity: .default,
                               thenHoldForDuration: 0.0)
        sleep(1)
        shot("04-settings-bottom")

        // 点面板上方的遮罩 —— 应该关掉面板回到主界面
        point(0.5, 0.06).tap()
        sleep(1)
        shot("05-settings-closed")
        XCTAssertTrue(app.buttons["trash"].exists, "点遮罩之后没回到主界面")
    }

    // MARK: 03 待删清单（含单张恢复）

    func test03_Trash() {
        launchToDeck()
        for _ in 0..<3 { swipeCard() }
        app.buttons["trash"].tap()
        sleep(2)
        shot("06-trash")
        dump("06-trash")

        // 单张恢复：点第一格底部的「恢复」条。
        // 判据用「恢复」条的个数，不用摘要文案 —— 文案改了断言就假失败。
        let restoreBars = app.staticTexts.matching(identifier: "恢复")
        let before = app.buttons.allElementsBoundByIndex.filter { $0.frame.height > 60 && $0.frame.width < 140 }.count
        print("TRASH cells before = \(before), bars = \(restoreBars.count)")
        XCTAssertGreaterThan(before, 0, "待删清单里一格都没有，说明没进到清单页")
        app.buttons.allElementsBoundByIndex
            .filter { $0.frame.height > 60 && $0.frame.width < 140 }
            .first?.tap()
        sleep(1)
        let after = app.buttons.allElementsBoundByIndex.filter { $0.frame.height > 60 && $0.frame.width < 140 }.count
        print("TRASH cells after = \(after)")
        shot("07-trash-after-restore")
        dump("07-trash-after-restore")
        XCTAssertEqual(after, before - 1, "点「恢复」之后待删清单没少一格")
    }

    // MARK: 04 组末确认页 + 系统删除弹窗「取消」

    func test04_GateAndDeleteCancel() {
        launchToDeck()
        // 一组 10 张，滑满自动升起确认页
        for _ in 0..<12 {
            if app.staticTexts["确认要删除的照片"].exists { break }
            swipeCard()
        }
        XCTAssertTrue(app.staticTexts["确认要删除的照片"].waitForExistence(timeout: 8), "组末确认页没升起")
        sleep(2)
        shot("08-gate")
        dump("08-gate")

        // 提交删除 → 系统会弹 PhotoKit 的确认框
        let commit = app.buttons.allElementsBoundByIndex.first { $0.label.hasPrefix("删除这") }
        XCTAssertNotNil(commit, "找不到删除按钮")
        commit?.tap()
        let sb = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        XCTAssertTrue(sb.alerts.firstMatch.waitForExistence(timeout: 8), "系统删除确认框没出现")
        print("DELETE alert buttons = \(sb.alerts.firstMatch.buttons.allElementsBoundByIndex.map { $0.label })")
        shot("09-delete-alert")

        // 点「取消」：应该原样退回确认页，一张都不能少
        XCTAssertTrue(tapAlertButton(named: negativeKeys), "系统弹窗上没找到取消键")
        sleep(2)
        XCTAssertFalse(sb.alerts.firstMatch.exists, "系统弹窗没关掉")
        shot("10-after-cancel")
        dump("10-after-cancel")
        XCTAssertTrue(app.staticTexts["确认要删除的照片"].exists, "取消之后没留在确认页")
    }

    // MARK: 05 设置页底部的「隐私政策」入口 + 政策全文

    func test05_Privacy() {
        launchToDeck()
        app.buttons["slider.horizontal.3"].tap()
        sleep(1)
        // 滚到面板最底（贴左边缘拖，绕开滑杆），拖两次才够到「关于」
        for _ in 0..<3 {
            point(0.08, 0.85).press(forDuration: 0.05,
                                    thenDragTo: point(0.08, 0.35),
                                    withVelocity: .default,
                                    thenHoldForDuration: 0.0)
            usleep(400_000)
        }
        sleep(1)
        shot("11-privacy-entry")
        dump("11-privacy-entry")

        let entry = app.buttons["隐私政策"]
        XCTAssertTrue(entry.waitForExistence(timeout: 4), "设置页底部没有「隐私政策」入口")
        entry.tap()
        sleep(2)
        shot("12-privacy-top")
        dump("12-privacy-top")
        XCTAssertTrue(app.staticTexts["我们收集什么"].exists, "隐私政策正文没出来")

        // 长文滚到底，确认最后一段也在
        for _ in 0..<4 {
            point(0.5, 0.8).press(forDuration: 0.05,
                                  thenDragTo: point(0.5, 0.25),
                                  withVelocity: .default,
                                  thenHoldForDuration: 0.0)
            usleep(400_000)
        }
        sleep(1)
        shot("13-privacy-bottom")
    }

    // MARK: 06 只授权部分照片（limited）——提示条 + 「选更多」入口
    //
    // 跑之前要先把权限重置成"没问过"：
    //   xcrun simctl privacy <udid> reset all com.swipeclean.m1

    func test06_LimitedAccess() {
        dismissStrayAlerts()
        app.launch()
        let grant = app.buttons["允许访问相册"]
        XCTAssertTrue(grant.waitForExistence(timeout: 6), "没停在权限页，说明权限没重置")
        grant.tap()

        // 系统弹窗选「限制访问…」
        let sb = springboard
        XCTAssertTrue(sb.alerts.firstMatch.waitForExistence(timeout: 6), "系统授权弹窗没出现")
        print("ALERT buttons = \(sb.alerts.firstMatch.buttons.allElementsBoundByIndex.map { $0.label })")
        var picked = false
        for k in ["限制访问…", "Limit Access…", "Select Photos…"] where sb.alerts.firstMatch.buttons[k].exists {
            sb.alerts.firstMatch.buttons[k].tap()
            picked = true
            break
        }
        XCTAssertTrue(picked, "没找到「限制访问…」")
        sleep(3)
        shot("14-limited-picker")

        // 选择器里点两张，再按确认（中英两套写法都试）
        let cells = app.descendants(matching: .any).matching(identifier: "PhotosGridCellItemIdentifier").allElementsBoundByIndex
        print("PICKER cells = \(cells.count)")
        if cells.count >= 2 {
            cells[0].tap(); cells[1].tap()
        } else {
            // 兜底：按坐标点网格前两格
            point(0.18, 0.30).tap()
            point(0.44, 0.30).tap()
        }
        usleep(600_000)
        for k in ["完成", "Done", "添加", "Add"] {
            let b = app.buttons[k]
            if b.exists { print("PICKER confirm = \(k)"); b.tap(); break }
            let sbb = sb.buttons[k]
            if sbb.exists { print("PICKER confirm(sb) = \(k)"); sbb.tap(); break }
        }
        sleep(4)
        shot("15-limited-bar")
        dump("15-limited-bar")

        // 提示条必须在，而且说清"只授权了几张"
        let bar = app.staticTexts.allElementsBoundByIndex.map { $0.label }
            .first { $0.hasPrefix("只授权了") }
        print("LIMITED bar = \(bar ?? "-")")
        XCTAssertNotNil(bar, "limited 授权下没看到「只授权了 N 张照片」提示条")
        XCTAssertTrue(app.buttons["选更多"].exists, "提示条上没有「选更多」入口")
    }

    // MARK: 07 `.missing`：待删的照片在相册里已经不存在了
    //
    // 先说清楚为什么不是"去「照片」App 里删掉"：那条路试过（截图在 handoff 里），
    // 在「照片」里删只是把照片移进「最近删除」，PhotoKit 用 localIdentifier 照样
    // fetch 得回来 —— 这时候提交删除，系统弹的还是"要删 3 张吗"的确认框，
    // 根本走不到 `.missing`；而「最近删除」从 iOS 16 起是锁着的（"输入密码查看此相簿"），
    // 自动化清不掉。
    //
    // 所以这里用 Debug 构建里的注入点 `SC_FORCE_ASSETS_MISSING=1`：
    // 它不是伪造 `Outcome`，而是拿一批"真的不存在的 localIdentifier"去**真查** PhotoKit，
    // fetch 真返回空 → `TrashService` 里那条 `assets.isEmpty` 的判定真跑一遍 → `.missing(ids:)`。

    func test07_MissingBranchInjected() {
        dismissStrayAlerts()
        app.launchEnvironment["SC_FORCE_ASSETS_MISSING"] = "1"
        launchToDeck()
        markSomePending()
        app.buttons["trash"].tap()
        sleep(2)
        shot("16-missing-before")
        dump("16-missing-before")
        let before = trashCellCount()
        print("MISSING cells before = \(before)")
        XCTAssertGreaterThan(before, 0, "待删清单是空的，后面没得测")

        let commit = app.buttons.allElementsBoundByIndex.first { $0.label.hasPrefix("删除 ") }
        XCTAssertNotNil(commit, "待删清单底部没找到「删除 N 张」按钮")
        commit?.tap()
        // Toast 只停几秒：先用谓词等它出现（等到了再截图），
        // 不要拿 `allElementsBoundByIndex` 去遍历——遍历过程中 toast 消失会报
        // "Failed to get matching snapshot"，那是测试写法的问题，不是 App 的问题。
        let toast = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "已经不在相册里")).firstMatch
        let seen = toast.waitForExistence(timeout: 8)
        shot("17-missing-toast")
        dump("17-missing-toast")
        print("MISSING toast = \(seen ? toast.label : "-")")
        XCTAssertTrue(seen, "没看到「有 N 张已经不在相册里了」的提示")
        sleep(4)
        shot("18-missing-after")
        XCTAssertEqual(trashCellCount(), 0, "已经没了的照片还赖在待删清单里")
        // 清单被清空后半层清单会自动收起，回到主界面继续刷（不是停在空态页）
        XCTAssertFalse(app.staticTexts["待删清单"].exists, "清单清空后半层面板没自动收起")
    }

    // MARK: 08 `.failed`：未知原因删除失败（DEBUG 注入）
    //
    // `.failed` 是"其余未知情况"的兜底，真机上没法稳定造出来，
    // 所以用 Debug 构建里的注入点 `SC_FORCE_DELETE_FAILURE=1` 让它真跑一次：
    // 错误照样走 `TrashService.classify` 那条判定路径，UI 侧是完全真实的。

    func test08_FailedBranchInjected() {
        dismissStrayAlerts()
        app.launchEnvironment["SC_FORCE_DELETE_FAILURE"] = "1"
        app.launch()
        let grant = app.buttons["允许访问相册"]
        if grant.waitForExistence(timeout: 4) {
            grant.tap()
            passPhotoAlertIfNeeded()
        }
        XCTAssertTrue(app.buttons["trash"].waitForExistence(timeout: 10), "没能进到主界面")
        sleep(3)
        markSomePending()
        app.buttons["trash"].tap()
        sleep(2)
        let before = trashCellCount()
        shot("19-failed-before")
        print("FAILED cells before = \(before)")
        XCTAssertGreaterThan(before, 0, "待删清单是空的，后面没得测")

        let commit = app.buttons.allElementsBoundByIndex.first { $0.label.hasPrefix("删除 ") }
        XCTAssertNotNil(commit, "待删清单底部没找到「删除 N 张」按钮")
        commit?.tap()
        let toast = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "没删成功")).firstMatch
        let seen = toast.waitForExistence(timeout: 8)
        shot("20-failed-toast")
        dump("20-failed-toast")
        print("FAILED toast = \(seen ? toast.label : "-")")
        XCTAssertTrue(seen, "没看到「这次没删成功…」的提示")
        sleep(4)
        XCTAssertEqual(trashCellCount(), before, "删除失败后待删清单被动过了（应该原样留着）")
    }

    // MARK: 真机三张证据（桌面图标 / 半层 sheet 背后能看见 / 删除按钮纯红）

    func test09_DeviceLook() {
        launchToDeck()
        markSomePending()
        app.buttons["trash"].tap()
        sleep(2)
        shot("d2-sheet-see-through")   // 半层 sheet：背后主界面 + 纯红「删除 N 张」
        dump("d2-sheet-see-through")
        let commit = app.buttons.allElementsBoundByIndex.first { $0.label.hasPrefix("删除 ") }
        XCTAssertNotNil(commit, "待删清单底部没找到「删除 N 张」按钮")

        // 回桌面拍图标 + 名字
        XCUIDevice.shared.press(.home)
        sleep(3)
        let sb = springboard
        var found = sb.icons["大狗吃图"].exists
        for _ in 0..<3 where !found {
            sb.swipeLeft()
            usleep(800_000)
            found = sb.icons["大狗吃图"].exists
        }
        shot("d1-home-icon")
        print("HOME icon found = \(found)")
        XCTAssertTrue(found, "桌面上没找到「大狗吃图」图标")
    }

    // MARK: 10 v10 取图清晰度：首次显示 + 卡片被复用后重新显示

    /// 相册里灌的是同一张"截图类"测试图（满屏细字 + 1px 线栅），改前 / 改后各跑一次，
    /// 拿同一处文字区域做像素对比。第二张（revisit）专门验 `LocalImagePool` 那条路：
    /// 先竖滑走 4 张让第一张的卡片被摘掉，再滑回来 —— 这次取图必然走池子。
    func test10_CardSharpness() {
        launchToDeck()
        sleep(3)
        shot("v10-card-first")
        dump("v10-card-first")

        for _ in 0..<4 {                       // 上滑 = 跳过前进（不标删除）
            point(0.5, 0.62).press(forDuration: 0.04,
                                   thenDragTo: point(0.5, 0.06),
                                   withVelocity: .default,
                                   thenHoldForDuration: 0.0)
            usleep(700_000)
        }
        for _ in 0..<4 {                       // 下滑 = 回看上一张
            point(0.5, 0.30).press(forDuration: 0.04,
                                   thenDragTo: point(0.5, 0.92),
                                   withVelocity: .default,
                                   thenHoldForDuration: 0.0)
            usleep(700_000)
        }
        sleep(3)
        shot("v10-card-revisit")
    }

    // MARK: 11 v10 Live Photo：角标 / 滑到自动播一次（静音）/ 单击播放（有声）

    /// 前置：模拟器相册里要有真的 Live Photo（`tools`/handoff 里记了怎么合成一对
    /// 带同一个 ContentIdentifier 的 JPEG+MOV，再 `simctl addmedia` 一起灌进去）。
    /// 判据分两路：截图（播放中画面变成视频帧 = 洋红色）+ App 落在容器里的 `sc-trace.log`
    /// （里面记着每次播放的 `muted` 真值，这是"自动播静音 / 点一下有声"唯一可信的证据）。
    func test11_LivePhoto() {
        launchToDeck()

        // 一路上滑跳过，直到当前那张是 Live（角标在卡片左上角靠顶部）
        var found = false
        for _ in 0..<10 {
            let badge = app.staticTexts["LIVE"].firstMatch
            if badge.exists, badge.frame.minY > 40, badge.frame.minY < 300 { found = true; break }
            point(0.5, 0.62).press(forDuration: 0.04,
                                   thenDragTo: point(0.5, 0.06),
                                   withVelocity: .default,
                                   thenHoldForDuration: 0.0)
            sleep(1)
        }
        shot("v10-live-badge")
        dump("v10-live-badge")
        XCTAssertTrue(found, "相册里没找到 Live Photo 卡片（角标没出现在卡片顶部）")

        // 单击卡片中间 → 完整播一遍（有声）。点完立刻连拍，抓播放中的画面。
        point(0.5, 0.45).tap()
        for i in 0..<6 {
            shot("v10-live-tap-\(i)")
            usleep(220_000)
        }

        // 播完之后卡片还在原地（单击不能被误判成滑动 / 不能把这张标成待删）
        XCTAssertTrue(app.staticTexts["LIVE"].firstMatch.exists, "单击之后当前卡片被换掉了")
        shot("v10-live-after")
    }

    // MARK: 12/13/14 v11 三条验收用例

    /// 打一个带**墙钟时间**的标记，好和录屏（simctl recordVideo）、App 的 sc-trace.log 对齐
    private func mark(_ name: String) {
        print(String(format: "MARK %@ %.3f", name, Date().timeIntervalSince1970))
    }

    /// 一路上滑，直到当前那张是 Live（LIVE 角标在卡片顶部）。返回是否找到。
    @discardableResult
    private func findLiveCard(_ tries: Int = 12) -> Bool {
        for _ in 0..<tries {
            let badge = app.staticTexts["LIVE"].firstMatch
            if badge.exists, badge.frame.minY > 40, badge.frame.minY < 300 { return true }
            skipCard()
            sleep(1)
        }
        let badge = app.staticTexts["LIVE"].firstMatch
        return badge.exists && badge.frame.minY > 40 && badge.frame.minY < 300
    }

    /// 上滑跳过一张（不标删除）
    private func skipCard() {
        point(0.5, 0.62).press(forDuration: 0.04,
                               thenDragTo: point(0.5, 0.06),
                               withVelocity: .default,
                               thenHoldForDuration: 0.0)
    }

    /// 12 v11 Live Photo「真的动了」：录屏在外面开着，这里只负责把时间轴切干净。
    ///
    /// 时间轴（每段之间都留 ≥2s 的静止空窗，好让帧差把"播放"和"滑动"分开）：
    ///   找到 Live 卡 → 静止 3s → 上滑 3 张再下滑 3 张（卡片重建 → 自动播那一次）
    ///   → 静止 5s（AUTO 窗口）→ 单击（TAP1，有声）→ 静止 6s → 再单击（TAP2）→ 静止 6s
    func test12_LiveMotion() {
        launchToDeck()
        XCTAssertTrue(findLiveCard(), "相册里没找到 Live Photo 卡片")
        shot("v11-live-found")
        sleep(3)

        // 让这张卡片被摘掉再回来 —— 自动播那一次只在"卡片成为当前张"时发生
        mark("SWIPE_AWAY_BEGIN")
        for _ in 0..<3 { skipCard(); usleep(700_000) }
        for _ in 0..<3 {
            point(0.5, 0.30).press(forDuration: 0.04,
                                   thenDragTo: point(0.5, 0.92),
                                   withVelocity: .default,
                                   thenHoldForDuration: 0.0)
            usleep(700_000)
        }
        mark("SWIPE_AWAY_END")
        sleep(2)                       // 静止空窗：接下来这一段的任何变化都只能来自自动播
        mark("AUTO_BEGIN")
        sleep(5)
        mark("AUTO_END")
        sleep(2)

        mark("TAP1_BEGIN")
        point(0.5, 0.45).tap()
        sleep(6)
        mark("TAP1_END")
        sleep(2)

        mark("TAP2_BEGIN")
        point(0.5, 0.45).tap()
        sleep(6)
        mark("TAP2_END")
        shot("v11-live-after")
        XCTAssertTrue(app.staticTexts["LIVE"].firstMatch.exists, "两次单击之后当前卡片被换掉了")
    }

    /// 13 v11 视频必须被过滤：连翻 20 张，把每张卡片信息胶囊的文案打出来。
    /// 判据：一行都不许带「视频」。改前（v10）相册里灌了一条真视频，这条会失败。
    func test13_VideoFiltered() {
        launchToDeck()
        var footers: [String] = []
        for i in 0..<20 {
            if app.staticTexts["确认要删除的照片"].exists {
                let keep = app.buttons["先不删，继续"]
                if keep.exists { keep.tap(); usleep(900_000) }
            }
            // 卡片底部的信息胶囊：形如「2026 年 8 月 16 日 · 0.3 MB」（视频会多一段「· 视频」）
            let texts = app.staticTexts.allElementsBoundByIndex
                .map { $0.label }
                .filter { ($0.contains("MB") || $0.contains("GB")) && $0.contains(" · ") }
            if let f = texts.first {
                footers.append(f)
                if f.contains("视频") { shot("v11-video-card-\(i)") }
            }
            skipCard()
            usleep(800_000)
        }
        print("FOOTERS " + footers.joined(separator: " | "))
        shot("v11-video-filtered")
        let videos = footers.filter { $0.contains("视频") }
        XCTAssertTrue(videos.isEmpty, "卡组里出现了视频：\(videos)")
    }

    /// 14 v11 横拍图必须完整显示：把前 8 张卡片各拍一张，事后用 `tools/media_probe.swift bars`
    /// 量卡片内的留空带（横图应该上下留空、左右贴边；竖图左右留空）。
    func test14_AspectFit() {
        launchToDeck()
        for i in 0..<8 {
            if app.staticTexts["确认要删除的照片"].exists {
                let keep = app.buttons["先不删，继续"]
                if keep.exists { keep.tap(); usleep(900_000) }
            }
            sleep(2)
            shot("v11-fit-card-\(i)")
            skipCard()
            usleep(800_000)
        }
    }

    // MARK: 15 v12 真机验收（A 卡片清晰度 / C 待删清单 / D 确认页与长按预览）

    /// 这条用例**只跑真机**（`-destination id=<真机 UDID>`）：v12 的四个问题里，
    /// A（有些图糊）和 B（从第 9 张开始）在模拟器上根本不复现 —— 模拟器相册里
    /// 那几张样图既没有 iCloud 态也没有"只有 120px 本地缩略件"这种状态。
    ///
    /// 它做的事就是**替人手翻一遍**，让 app 自己把量化数据打进 `Documents/sc-trace.log`：
    ///   · 左右交替翻 24 张（左=标记待删 / 右=保留）→ 每张卡片一条 `SC_IMG card`
    ///     （assetPx / needPx / shown / ratio / cloud）；
    ///   · 中途开一次待删清单 → 每格一条 `SC_THUMB trash`（displayPt / needPx / got / ratio）；
    ///   · 组末确认页 + 长按大图预览 → `SC_THUMB gateTile` / `preview` / `previewOrig`。
    ///
    /// **绝不点那颗红色「删除这 N 张」** —— 这是用户自己的手机、自己的相册，
    /// 验收只允许标记与恢复，离开确认页一律走「先不删，继续」。
    func test15_V12Sharpness() {
        launchToDeck()
        sleep(2)
        shot("v12-deck-00")

        var swipes = 0
        while swipes < 24 {
            if app.staticTexts["确认要删除的照片"].exists { break }
            // 左右交替：左滑标记待删（待删清单才有东西看），右滑保留
            if swipes % 2 == 0 { swipeCard() } else { keepCard() }
            swipes += 1
            usleep(700_000)
            if swipes % 6 == 0 { shot("v12-deck-\(String(format: "%02d", swipes))") }

            // C：翻到第 10 张时顺路把待删清单打开看一眼
            if swipes == 10 {
                app.buttons["trash"].tap()
                sleep(3)                      // 等缩略图按新尺寸解完
                shot("v12-trash")
                dump("v12-trash")
                point(0.5, 0.06).tap()        // 点遮罩关掉
                sleep(1)
            }
        }
        print("V12 swipes = \(swipes)")

        // D：组末确认页
        if app.staticTexts["确认要删除的照片"].waitForExistence(timeout: 12) {
            sleep(3)                          // 等 3 列缩略图全部到终版
            shot("v12-gate")
            dump("v12-gate")

            // 长按第一格 → 大图预览。press 会一直阻塞到松手，
            // 所以截图放到另一条队列上、在"按住"的中途拍，拍完的数据回主线程挂成附件。
            let tile = app.buttons.allElementsBoundByIndex
                .first { $0.frame.height > 100 && $0.frame.width < 200 }
            if let tile {
                heldShot = nil
                DispatchQueue.global().asyncAfter(deadline: .now() + 1.6) {
                    self.heldShot = XCUIScreen.main.screenshot().pngRepresentation
                }
                tile.press(forDuration: 3.0)
                if let data = heldShot {
                    let att = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
                    att.name = "v12-gate-preview"
                    att.lifetime = .keepAlways
                    add(att)
                    try? data.write(to: URL(fileURLWithPath: outDir)
                        .appendingPathComponent("v12-gate-preview.png"))
                    print("SHOT held v12-gate-preview \(data.count) bytes")
                } else {
                    XCTFail("长按预览没截到图")
                }
                sleep(1)
                shot("v12-gate-after-preview")
            } else {
                XCTFail("确认页里没找到缩略图格子")
            }

            // 离开确认页：只走「先不删，继续」，一张都不删
            let later = app.buttons["先不删，继续"]
            if later.exists { later.tap() } else { point(0.5, 0.06).tap() }
            sleep(2)
            shot("v12-after-gate")
        } else {
            print("V12 没到组末确认页（swipes=\(swipes)）")
        }
    }

    /// 长按预览那一张截图的中转（后台队列写、主线程读）
    private var heldShot: Data?

    /// 往右甩一张 = 保留
    private func keepCard() {
        point(0.45, 0.5).press(forDuration: 0.05,
                               thenDragTo: point(0.97, 0.5),
                               withVelocity: .default,
                               thenHoldForDuration: 0.0)
        usleep(900_000)
    }

    // MARK: 上面两条用例用到的小工具

    /// 往待删清单里放几张：一直左滑，滑到组末确认页就点「先不删，继续」接着滑。
    /// （上一轮跑完可能把进度停在"本组 10/10"，直接连滑三下会撞到确认页、一张都标不上）
    private func markSomePending(_ target: Int = 3) {
        var marked = 0
        for _ in 0..<12 where marked < target {
            if app.staticTexts["确认要删除的照片"].exists {
                let keep = app.buttons["先不删，继续"]
                if keep.exists { keep.tap(); usleep(900_000) }
                continue
            }
            swipeCard()
            marked += 1
        }
        print("MARKED swipes = \(marked)")
    }

    /// 待删清单里的格子数（比摘要文案稳）
    private func trashCellCount() -> Int {
        app.buttons.allElementsBoundByIndex
            .filter { $0.frame.height > 60 && $0.frame.width < 140 }.count
    }
}
