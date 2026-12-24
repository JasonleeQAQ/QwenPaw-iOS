import XCTest

/// 针对 Tools/mock_server.py（127.0.0.1:8099，--cut 5）的端到端流程。测试账号只对模拟服务器有效。
@MainActor
final class FlowTests: XCTestCase {
    private var app: XCUIApplication!
    private let server = "http://127.0.0.1:8099"

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        // 每条用例从同一份数据开始，互不影响。
        _ = try await URLSession.shared.data(from: URL(string: server + "/mock/reset")!)
    }

    private func launch(_ extra: [String] = []) {
        app.launchArguments = ["-server", server] + extra
        app.launch()
        let user = app.textFields["必填"]
        let composer = composerField
        let deadline = Date.now.addingTimeInterval(15)
        while Date.now < deadline, !user.exists, !composer.exists { usleep(200_000) }
        if user.exists {
            user.tap(); user.typeText("tester")
            app.secureTextFields.firstMatch.tap()
            app.secureTextFields.firstMatch.typeText("tester-pass")
            app.buttons["登录"].tap()
        }
        XCTAssert(composerField.waitForExistence(timeout: 15))
    }

    private var composerField: XCUIElement { app.descendants(matching: .any)["composer.text"].firstMatch }

    private func send(_ text: String) {
        composerField.tap()
        composerField.typeText(text)
        app.buttons["发送"].tap()
    }

    private func see(_ text: String, _ timeout: TimeInterval = 15, file: StaticString = #filePath, line: UInt = #line) {
        let q = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)).firstMatch
        XCTAssert(q.waitForExistence(timeout: timeout), "没有出现：\(text)", file: file, line: line)
    }

    private func count(_ text: String) -> Int {
        // 收起的抽屉停在屏幕左侧之外，不计入。
        // 正文的文本视图把全文放在 value，每段另有一个带 label 的子元素，按 label 数就不会重复。
        [app.staticTexts, app.textViews].flatMap {
            $0.matching(NSPredicate(format: "label == %@", text)).allElementsBoundByIndex
        }.filter { $0.frame.minX >= 0 }.count
    }

    private func shot(_ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["SHOT_DIR"] else { return }
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appending(path: name + ".png"))
    }

    private func stats() async throws -> [String: Any] {
        let (d, _) = try await URLSession.shared.data(from: URL(string: server + "/mock/stats")!)
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: d) as? [String: Any])
    }

    func testApproveOnceLeavesNoRule() async throws {
        launch()
        let before = try await stats()["rules"] as? [String]
        send("测试审批")
        XCTAssert(app.buttons["仅本次批准"].waitForExistence(timeout: 15))
        shot("approval")
        app.buttons["仅本次批准"].tap()
        see("审批流程结束")
        XCTAssertFalse(app.buttons["仅本次批准"].exists)
        see("execute_shell_command，完成")
        let after = try await stats()["rules"] as? [String]
        XCTAssertEqual(before, after)
    }

    func testDeny() {
        launch()
        send("测试审批")
        XCTAssert(app.buttons["拒绝"].waitForExistence(timeout: 15))
        app.buttons["拒绝"].tap()
        see("审批流程结束")
        see("execute_shell_command，失败")
    }

    func testStopReachesIdle() async throws {
        launch()
        send("很长的停止测试")
        see("第 3 段")
        app.buttons["停止生成"].tap()
        see("已停止")
        XCTAssert(app.buttons["发送"].waitForExistence(timeout: 5))
        let chats = try await stats()["chats"] as? [String] ?? []
        XCTAssert(chats.filter { $0.contains("很长的停止") }.allSatisfy { $0.hasSuffix(":idle") })
    }

    func testFailureIsShown() {
        launch()
        send("失败示例")
        see("模型额度不足")
    }

    func testBackgroundDuringTask() async throws {
        launch()
        let before = try await stats()["user_turns"] as? Int ?? 0
        send("后台长任务")
        see("开始执行长任务")
        XCUIDevice.shared.press(.home)
        try await Task.sleep(for: .seconds(16))
        app.activate()
        see("长任务已完成")
        XCTAssertEqual(count("后台长任务"), 1)
        XCTAssertEqual(count("开始执行长任务。"), 1)
        let after = try await stats()["user_turns"] as? Int ?? 0
        XCTAssertEqual(after, before + 1)
    }

    /// 键盘打开时发送多行消息，列表要贴着底部，不能滚过头留下空白。
    func testSendWithKeyboardStaysAtBottom() async throws {
        launch()
        send("很长的滚动测试")
        XCTAssert(app.buttons["停止生成"].waitForExistence(timeout: 5))
        XCTAssert(app.buttons["发送"].waitForExistence(timeout: 60))
        for round in 1...2 {
            send("长任务，滚动测试第 \(round) 次。" + String(repeating: "这是一段会占好几行的文字，", count: 5))
            let tool = app.buttons.matching(NSPredicate(format: "label == 'execute_shell_command，运行中'")).firstMatch
            XCTAssert(tool.waitForExistence(timeout: 10))
            try await Task.sleep(for: .seconds(2))
            shot("scroll-\(round)")
            let gap = composerField.frame.minY - tool.frame.maxY
            XCTAssert(gap > 0 && gap < 120, "第 \(round) 次：工具卡片离输入框 \(gap)")
            XCTAssert(app.buttons["发送"].waitForExistence(timeout: 30))
        }
    }

    func testSwitchingChatsKeepsStreamsApart() {
        launch()
        send("切换长任务")
        see("开始执行长任务")
        app.navigationBars.buttons["新会话"].tap()
        XCTAssertEqual(count("切换长任务"), 0)
        send("图片")
        see("这是图片")
        XCTAssertEqual(count("开始执行长任务。"), 0)
        see("点按查看大图")
        shot("image")
        openDrawer()
        shot("drawer")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH '标题：切换长任务' OR label BEGINSWITH '切换长任务'")).firstMatch.tap()
        see("长任务已完成", 20)
        shot("switched")
        XCTAssertEqual(count("切换长任务"), 1)
        XCTAssertEqual(count("开始执行长任务。"), 1)
    }

    private func openDrawer() {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH '会话列表'")).firstMatch.tap()
        XCTAssert(app.buttons["设置"].waitForExistence(timeout: 5))
    }

    func testHistoryPagingAndReadOnlyChannel() {
        launch()
        openDrawer()
        app.buttons["示例：历史分页"].firstMatch.tap()
        see("历史回答 12")
        for _ in 0..<12 where !app.buttons["加载更早的消息"].isHittable { app.swipeDown(velocity: .fast) }
        shot("scrolled-up")
        app.buttons["加载更早的消息"].tap()
        see("历史问题 7")
        openDrawer()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH '来自钉钉'")).firstMatch.tap()
        see("只能查看")
    }

    func testRenameAndDelete() {
        launch()
        send("失败改名")
        see("模型额度不足")
        openDrawer()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS '失败改名'")).firstMatch
        XCTAssert(row.waitForExistence(timeout: 5))
        row.press(forDuration: 1)
        app.buttons["重命名"].tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssert(field.waitForExistence(timeout: 5))
        field.typeText("改")
        app.alerts.buttons["保存"].tap()
        let renamed = app.buttons.matching(NSPredicate(format: "label CONTAINS '改名改' OR label BEGINSWITH '改'")).firstMatch
        XCTAssert(renamed.waitForExistence(timeout: 5))
        renamed.press(forDuration: 1)
        app.buttons["删除"].tap()
        shot("delete-confirm")
        app.buttons["删除会话"].tap()
        XCTAssert(renamed.waitForNonExistence(timeout: 5))
    }

    func testRunningConfigOnlyChangesTarget() async throws {
        let beforeStats = try await stats()
        var before = try XCTUnwrap(beforeStats["config"] as? [String: Any])
        launch()
        openDrawer()
        app.buttons["设置"].tap()
        see("2.3.1-mock")
        shot("settings")
        app.buttons["运行参数"].tap()
        let field = app.textFields["config.max_iters"]
        XCTAssert(field.waitForExistence(timeout: 5))
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.5)).tap()
        let new = (before["max_iters"] as? Int ?? 100) == 42 ? "43" : "42"
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 6) + new)
        app.buttons["保存"].tap()
        see("核对无变化")
        shot("running-config")
        let afterStats = try await stats()
        var after = try XCTUnwrap(afterStats["config"] as? [String: Any])
        XCTAssertEqual(after["max_iters"] as? Int, Int(new))
        before["max_iters"] = nil; after["max_iters"] = nil
        XCTAssertEqual(before as NSDictionary, after as NSDictionary)
    }

    private func button(_ prefix: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
    }

    /// 供应商默认收起；在线与本地分开；选中的模型和强度显示在输入框里。
    func testModelPickerFromComposer() {
        launch()
        shot("collapsed")
        XCTAssertFalse(app.buttons["模型与思考强度"].exists)
        composerField.tap()
        XCTAssert(app.buttons["模型与思考强度"].waitForExistence(timeout: 5))
        shot("expanded")
        app.buttons["模型与思考强度"].tap()
        XCTAssert(button("OpenRouter，1 个模型").waitForExistence(timeout: 5))
        see("思考强度")
        XCTAssertFalse(button("Router 1").exists)
        XCTAssertFalse(button("Ollama").exists)
        shot("model-collapsed")
        button("OpenRouter，1 个模型").tap()
        XCTAssert(button("Router 1").waitForExistence(timeout: 5))
        shot("model-open")
        app.buttons["本地"].tap()
        XCTAssert(button("Ollama，1 个模型").waitForExistence(timeout: 5))
        XCTAssertFalse(button("OpenRouter").exists)
        app.buttons["在线"].tap()
        button("Router 1").tap()
        app.buttons["完成"].tap()
        let pill = app.buttons["模型与思考强度"]
        composerField.tap()
        let value = NSPredicate(format: "value CONTAINS 'lab/router-1'")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: value, object: pill)], timeout: 5), .completed)
        shot("model-chosen")
    }

    /// 回归：带着分组筛选切换智能体，列表不能变空。
    /// 在会话行上侧滑收起侧边栏，松手时手指仍在同一行，也不能切换会话。
    func testSwipingSidebarNeverSelects() {
        launch()
        openDrawer()
        let row = app.buttons["昨天的会话"].firstMatch
        XCTAssert(row.waitForExistence(timeout: 5))
        func drag(from: CGFloat, by dx: CGFloat, dy: CGFloat = 0) {
            let start = row.coordinate(withNormalizedOffset: .init(dx: from, dy: 0.5))
            start.press(forDuration: 0.02, thenDragTo: start.withOffset(.init(dx: dx, dy: dy)), withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        let opened = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '示例回复' OR value CONTAINS '示例回复'")).firstMatch
        // 滑得不够远：侧边栏弹回，不切换。
        drag(from: 0.8, by: -50)
        XCTAssertFalse(opened.waitForExistence(timeout: 2), "短滑误触了会话")
        XCTAssert(row.isHittable)
        // 滑得够远：收起，不切换。
        drag(from: 0.9, by: -200, dy: 8)
        XCTAssertFalse(opened.waitForExistence(timeout: 2), "侧滑误触了会话")
        XCTAssert(composerField.isHittable)
        // 正常点按仍然有效。
        openDrawer()
        row.tap()
        XCTAssert(opened.waitForExistence(timeout: 10))
    }

    func testSwitchingAgentsKeepsChatList() {
        launch()
        openDrawer()
        XCTAssert(app.buttons["昨天的会话"].waitForExistence(timeout: 5))
        shot("sidebar")
        app.buttons["按分组筛选"].tap()
        app.buttons["工作"].tap()
        XCTAssert(app.buttons["工作分组的会话"].waitForExistence(timeout: 5))
        XCTAssert(app.buttons["昨天的会话"].waitForNonExistence(timeout: 5))
        app.buttons["切换智能体"].tap()
        shot("agents")
        button("代码助手").tap()
        XCTAssert(app.buttons["代码助手的会话"].waitForExistence(timeout: 5))
        app.buttons["切换智能体"].tap()
        button("默认助手").tap()
        XCTAssert(app.buttons["昨天的会话"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["代码助手的会话"].exists)
    }

    func testEditCronOnlyChangesTarget() async throws {
        let beforeStats = try await stats()
        var before = try XCTUnwrap((beforeStats["cron"] as? [[String: Any]])?.first)
        launch()
        openDrawer()
        app.buttons["设置"].tap()
        app.buttons["定时任务"].tap()
        let row = button("每日摘要")
        XCTAssert(row.waitForExistence(timeout: 5))
        shot("cron-list")
        row.tap()
        let content = app.descendants(matching: .any)["cron.content"].firstMatch
        XCTAssert(content.waitForExistence(timeout: 5))
        content.tap()
        content.typeText("改")
        app.buttons.matching(NSPredicate(format: "label CONTAINS '频率'")).firstMatch.tap()
        app.buttons["每小时"].tap()
        shot("cron-edit")
        app.buttons["保存"].tap()
        XCTAssert(row.waitForExistence(timeout: 5))
        see("每小时")
        let afterStats = try await stats()
        var after = try XCTUnwrap((afterStats["cron"] as? [[String: Any]])?.first)
        XCTAssertEqual((after["schedule"] as? [String: Any])?["cron"] as? String, "0 * * * *")
        XCTAssertEqual((after["schedule"] as? [String: Any])?["timezone"] as? String, "Asia/Shanghai")
        XCTAssert("\(after["request"] ?? "")".contains("future"))
        for k in ["schedule", "request"] { before[k] = nil; after[k] = nil }
        XCTAssertEqual(before as NSDictionary, after as NSDictionary)
    }

    /// 工具之间的空白回复不显示；复制按钮只在最后一段回复下面。
    func testToolRowsAreGrouped() {
        launch()
        openDrawer()
        app.buttons["连续工具"].tap()
        see("日志正常，没有报错")
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == '复制回复'")).count, 1)
        shot("tools")
    }

    /// 一次选择能跨标题、列表和段落；“选择文字”页还能跨代码块。
    func testSelectingAcrossParagraphs() async throws {
        launch()
        openDrawer()
        app.buttons["选择文字示例"].firstMatch.tap()
        see("要注意两点")
        try await Task.sleep(for: .seconds(1))
        let body = app.textViews.matching(NSPredicate(format: "value CONTAINS '要注意两点'")).firstMatch
        XCTAssert(body.waitForExistence(timeout: 5))
        let copied = try await copySelection(in: body, from: .init(dx: 0.3, dy: 0.15), to: .init(dx: 0.9, dy: 1.1), shot: "select")
        for part in ["2. 搜得到不等于打得开", "我建议这样做", "• 已经好用的照旧", "  • 嵌套说明一行", "这样基本不用再手动"] {
            XCTAssert(copied.contains(part), "缺少“\(part)”：\(copied)")
        }

        app.buttons["选择文字"].firstMatch.tap()
        let page = app.textViews.matching(NSPredicate(format: "value CONTAINS 'echo code'")).firstMatch
        XCTAssert(page.waitForExistence(timeout: 5))
        try await Task.sleep(for: .seconds(1))
        shot("select-page")
        app.buttons["完成"].tap()
    }

    /// 长按并拖动选中文字，复制后粘贴到输入框读出来。
    private func copySelection(in view: XCUIElement, from: CGVector, to: CGVector, shot name: String) async throws -> String {
        view.coordinate(withNormalizedOffset: from).press(forDuration: 1, thenDragTo: view.coordinate(withNormalizedOffset: to), withVelocity: .slow, thenHoldForDuration: 0.3)
        let copy = app.descendants(matching: .any).matching(NSPredicate(format: "label IN {'拷贝', 'Copy'}")).firstMatch
        XCTAssert(copy.waitForExistence(timeout: 5), "没有拷贝菜单")
        shot(name)
        copy.tap()
        composerField.tap()
        try await Task.sleep(for: .seconds(1))
        composerField.press(forDuration: 1.2)
        let paste = app.descendants(matching: .any).matching(NSPredicate(format: "label IN {'粘贴', 'Paste'}")).firstMatch
        XCTAssert(paste.waitForExistence(timeout: 5))
        paste.tap()
        try await Task.sleep(for: .seconds(1))
        return composerField.value as? String ?? ""
    }

    private func clearVoiceKey(shot name: String? = nil) {
        openDrawer()
        app.buttons["设置"].tap()
        app.collectionViews.buttons["语音输入"].tap()
        XCTAssert(app.staticTexts["服务器转写"].waitForExistence(timeout: 5))
        if app.buttons["清除 API Key"].exists { app.buttons["清除 API Key"].tap() }
        if let name { shot(name) }
        app.navigationBars["语音输入"].buttons.firstMatch.tap()
        app.navigationBars["设置"].buttons["完成"].tap()
        app.swipeLeft()
    }

    private func recordVoice() async throws {
        app.buttons["composer.mic"].tap()
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons.element(boundBy: 1)
        if !app.buttons["完成录音"].waitForExistence(timeout: 3), allow.exists { allow.tap() }
        XCTAssert(app.buttons["完成录音"].waitForExistence(timeout: 5))
        try await Task.sleep(for: .seconds(1))
        shot("voice-recording")
        app.buttons["完成录音"].tap()
    }

    /// 服务器开启转写时不需要密钥；服务器出错后能用同一段录音重试。
    func testVoiceThroughServer() async throws {
        func mode(_ m: String) async throws { _ = try await URLSession.shared.data(from: URL(string: server + "/mock/asr?mode=" + m)!) }
        try await mode("broken")
        launch(["-voiceSample", "YES"])
        clearVoiceKey(shot: "voice-server-settings")
        try await recordVoice()
        see("没有识别到说话内容，或服务器的转写服务出错")
        try await mode("on")
        app.buttons["重试"].tap()
        let done = NSPredicate(format: "value ENDSWITH '服务器转写的文字。'")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: done, object: composerField)], timeout: 10), .completed)
        shot("voice-server-done")
        app.buttons["发送"].tap()
        see("服务器转写的文字。")
    }

    /// 没填 Key 时先引导填写；Key 错误时能重试；转写结果接在已有文字后面。
    func testVoiceInput() async throws {
        launch(["-asrBase", server, "-voiceSample", "YES"])
        clearVoiceKey(shot: "voice-settings")

        func saveKey(_ key: String) {
            let field = app.secureTextFields["voice.key"]
            XCTAssert(field.waitForExistence(timeout: 5))
            field.tap(); field.typeText(key)
            app.buttons["保存"].tap()
            XCTAssert(field.waitForNonExistence(timeout: 5))
        }
        func record() async throws { try await recordVoice() }
        composerField.tap()
        composerField.typeText("Hi.")
        let before = try XCTUnwrap(composerField.value as? String) // 草稿可能是上次留下的
        shot("voice-idle")
        app.buttons["composer.mic"].tap()
        saveKey("wrong-key")
        try await record()
        see("API Key 无效")
        XCTAssert(app.buttons["重试"].exists)
        shot("voice-failed")
        app.buttons["取消语音输入"].tap()
        XCTAssertEqual(composerField.value as? String, before)

        openDrawer()
        app.buttons["设置"].tap()
        app.collectionViews.buttons["语音输入"].tap()
        app.buttons["清除 API Key"].tap()
        saveKey("mock-asr-key")
        app.navigationBars["语音输入"].buttons.firstMatch.tap()
        app.navigationBars["设置"].buttons["完成"].tap()
        app.swipeLeft()
        try await record()
        let done = NSPredicate(format: "value == %@", before + "这是语音转写的文字。")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: done, object: composerField)], timeout: 10), .completed)
        shot("voice-done")
        app.buttons["发送"].tap()
        see("这是语音转写的文字。")
        XCTAssertNotEqual(composerField.value as? String, before + "这是语音转写的文字。")
    }

    /// 剪贴板里是图片时，长按输入框要有“粘贴”，粘贴后直接上传。
    func testPasteImage() async throws {
        launch()
        let image = UIGraphicsImageRenderer(size: .init(width: 120, height: 80)).image { c in
            UIColor.systemOrange.setFill(); c.fill(.init(x: 0, y: 0, width: 120, height: 80))
        }
        UIPasteboard.general.image = image
        composerField.tap()
        try await Task.sleep(for: .seconds(1))
        composerField.press(forDuration: 1.2)
        let paste = app.descendants(matching: .any).matching(NSPredicate(format: "label IN {'粘贴', 'Paste'}")).firstMatch
        XCTAssert(paste.waitForExistence(timeout: 5))
        shot("paste-menu")
        paste.tap()
        see("已就绪")
        shot("pasted")
        app.buttons["发送"].tap()
        see("点按查看大图")
        XCTAssert(app.buttons["停止生成"].waitForNonExistence(timeout: 30))
    }

    func testToggleRollback() {
        launch()
        openDrawer()
        app.buttons["设置"].tap()
        app.buttons["工具"].tap()
        let toggle = app.switches.matching(NSPredicate(format: "label CONTAINS 'browser'")).firstMatch
        XCTAssert(toggle.waitForExistence(timeout: 5))
        toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap()
        see("操作失败")
        app.alerts.buttons["好"].tap()
        XCTAssertEqual(toggle.value as? String, "1")
        app.navigationBars["工具"].buttons.firstMatch.tap()
        app.buttons["MCP"].tap()
        see("Demo MCP")
        XCTAssertFalse(app.debugDescription.contains("MOCK-SECRET"))
    }

    // MARK: 适配

    private func openSample() {
        openDrawer()
        app.buttons["昨天的会话"].tap()
        see("示例回复")
    }

    func testLayoutPortraitLandscapeKeyboard() async throws {
        launch()
        openSample()
        try await Task.sleep(for: .seconds(1))
        shot("portrait")
        app.swipeDown()
        shot("portrait-up")
        composerField.tap()
        try await Task.sleep(for: .seconds(1))
        shot("keyboard")
        XCUIDevice.shared.orientation = .landscapeLeft
        try await Task.sleep(for: .seconds(2))
        shot("landscape-keyboard")
        app.swipeDown()
        try await Task.sleep(for: .seconds(1))
        shot("landscape")
        XCUIDevice.shared.orientation = .portrait
    }

    func testLargestTextAndDark() async throws {
        launch(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        openDrawer()
        shot("a11y-drawer")
        for _ in 0..<12 where !app.buttons["昨天的会话"].isHittable { app.swipeUp() }
        app.buttons["昨天的会话"].tap()
        see("示例回复")
        try await Task.sleep(for: .seconds(1))
        shot("a11y-chat")
        XCTAssert(composerField.isHittable)
        send("测试审批")
        XCTAssert(app.buttons["仅本次批准"].waitForExistence(timeout: 15))
        try await Task.sleep(for: .seconds(1.5))
        shot("a11y-approval")
        XCTAssert(composerField.isHittable)
        XCTAssertGreaterThan(app.buttons["仅本次批准"].frame.minY, app.navigationBars.firstMatch.frame.maxY)
        for _ in 0..<4 where !app.buttons["拒绝"].isHittable { app.swipeDown(velocity: .slow) }
        app.buttons["拒绝"].tap()
    }
}
