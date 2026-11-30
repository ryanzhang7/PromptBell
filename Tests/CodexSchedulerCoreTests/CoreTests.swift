import XCTest
@testable import CodexSchedulerCore

final class CoreTests: XCTestCase {
    private var localCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return cal
    }

    func testParseEnglishUsageLimitWithFullDateAndCurlyApostrophe() {
        let log = "Turn error: You\u{2019}ve hit your usage limit. Upgrade to Pro (https://chatgpt.com/explore/pro), visit https://chatgpt.com/settings/usage to purchase more credits or try again at Dec 1st, 2026 2:42 AM."
        let ref = localCalendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 0, minute: 37))!
        let parsed = CodexInspector.parseUsageLimitReset(from: log, referenceDate: ref, calendar: localCalendar)
        XCTAssertNotNil(parsed)
        let comps = localCalendar.dateComponents([.year, .month, .day, .hour, .minute], from: parsed!)
        XCTAssertEqual(comps.year, 2026)
        XCTAssertEqual(comps.month, 12)
        XCTAssertEqual(comps.day, 1)
        XCTAssertEqual(comps.hour, 2)
        XCTAssertEqual(comps.minute, 42)
    }

    func testParseEnglishUsageLimitTimeOnlySameDay() {
        let log = "Turn error: You’ve hit your usage limit. Upgrade to Pro, visit https://chatgpt.com/settings/usage to purchase more credits or try again at 7:44 AM."
        let ref = localCalendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 3, minute: 9))!
        let parsed = CodexInspector.parseUsageLimitReset(from: log, referenceDate: ref, calendar: localCalendar)
        XCTAssertNotNil(parsed)
        let comps = localCalendar.dateComponents([.year, .month, .day, .hour, .minute], from: parsed!)
        XCTAssertEqual(comps.day, 1)
        XCTAssertEqual(comps.hour, 7)
        XCTAssertEqual(comps.minute, 44)
    }

    func testParseEnglishUsageLimitTimeOnlyCrossesMidnight() {
        let log = "You've hit your usage limit. try again at 2:15 AM."
        let ref = localCalendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 23, minute: 30))!
        let parsed = CodexInspector.parseUsageLimitReset(from: log, referenceDate: ref, calendar: localCalendar)
        XCTAssertNotNil(parsed)
        let comps = localCalendar.dateComponents([.year, .month, .day, .hour, .minute], from: parsed!)
        XCTAssertEqual(comps.day, 2)
        XCTAssertEqual(comps.hour, 2)
        XCTAssertEqual(comps.minute, 15)
    }

    func testParseChineseUsageLimit() {
        let log = "你已达到使用上限。升级套餐或充值额度以继续，或在 02:42后重试。"
        let ref = localCalendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 1, minute: 17))!
        let parsed = CodexInspector.parseUsageLimitReset(from: log, referenceDate: ref, calendar: localCalendar)
        XCTAssertNotNil(parsed)
        let comps = localCalendar.dateComponents([.day, .hour, .minute], from: parsed!)
        XCTAssertEqual(comps.day, 1)
        XCTAssertEqual(comps.hour, 2)
        XCTAssertEqual(comps.minute, 42)
    }

    func testTaskStorePromptRoundTripPreservesMultilineMarkdown() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CodexSchedulerTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let paths = AppPaths(
            baseDirectory: tempDir.appendingPathComponent("support"),
            codexHomeDirectory: tempDir.appendingPathComponent("codex"),
            launchAgentsDirectory: tempDir.appendingPathComponent("agents")
        )
        let store = TaskStore(paths: paths)
        let taskId = UUID()
        let targetId = UUID()
        let fileName = store.promptFileName(taskId: taskId, targetId: targetId)

        let longPrompt = """
        # 测试多行 Markdown 提示词

        - 包含反引号：`codex queue --thread "$UUID"`
        - 包含中文引号：“继续”与‘验证’
        - 包含特殊符号：$HOME | > & ; ' "

        最后一行结束。
        """

        let target = TaskTarget(
            id: targetId,
            threadId: "00000000-0000-0000-0000-000000000001",
            threadName: "Demo Task Window",
            cwd: "/tmp/demo",
            promptPreview: TaskStore.makePreview(from: longPrompt),
            promptFileName: fileName
        )
        let task = ScheduledTask(
            id: taskId,
            title: "多行长提示词测试",
            schedule: .once(Date().addingTimeInterval(3600)),
            targets: [target]
        )

        _ = try store.upsertTask(task, promptsByTargetId: [targetId: longPrompt])
        let reloadedTasks = store.loadTasks()
        XCTAssertEqual(reloadedTasks.count, 1)
        XCTAssertEqual(reloadedTasks[0].title, "多行长提示词测试")
        XCTAssertEqual(store.loadPrompt(fileName: fileName), longPrompt)
    }

    func testLaunchdPlistGenerationPassesPlutilLint() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CodexSchedulerPlist-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let paths = AppPaths(
            baseDirectory: tempDir.appendingPathComponent("support"),
            codexHomeDirectory: tempDir.appendingPathComponent("codex"),
            launchAgentsDirectory: tempDir.appendingPathComponent("agents")
        )
        let mgr = LaunchdManager(paths: paths)

        let schedules: [ScheduleKind] = [
            .once(localCalendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 7, minute: 47))!),
            .daily(hour: 8, minute: 30),
            .weekly(weekday: 2, hour: 9, minute: 0)
        ]

        for (idx, sched) in schedules.enumerated() {
            let task = ScheduledTask(
                title: "test-\(idx)",
                schedule: sched,
                targets: []
            )
            let data = try mgr.buildTaskPlistData(
                task: task,
                runnerPath: "/Applications/CodexScheduler.app/Contents/MacOS/codex-scheduler-runner",
                calendar: localCalendar
            )
            let fileURL = tempDir.appendingPathComponent("test-\(idx).plist")
            try data.write(to: fileURL)
            let lint = ShellRunner.run("/usr/bin/plutil", arguments: ["-lint", fileURL.path])
            XCTAssertEqual(lint.exitCode, 0, "plutil failed: \(lint.stdout) \(lint.stderr)")
        }
    }
}
