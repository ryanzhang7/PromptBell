import XCTest
@testable import PromptBellCore

final class CoreTests: XCTestCase {
    private var localCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return cal
    }

    func testParseCodexLimitWithFullDateAndCurlyApostrophe() {
        let log = "Turn error: You\u{2019}ve hit your usage limit. Upgrade to Pro, visit https://chatgpt.com/settings/usage or try again at Dec 1st, 2026 2:42 AM."
        let ref = localCalendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 0, minute: 37))!
        XCTAssertTrue(UsageLimitParser.looksLikeUsageLimitError(log))
        let parsed = UsageLimitParser.parseResetDate(from: log, referenceDate: ref, calendar: localCalendar)
        XCTAssertNotNil(parsed)
        let comps = localCalendar.dateComponents([.year, .month, .day, .hour, .minute], from: parsed!)
        XCTAssertEqual(comps.year, 2026)
        XCTAssertEqual(comps.month, 12)
        XCTAssertEqual(comps.day, 1)
        XCTAssertEqual(comps.hour, 2)
        XCTAssertEqual(comps.minute, 42)
    }

    func testParseCodexLimitTimeOnlyAndCrossMidnight() {
        let sameDayLog = "You've hit your usage limit. try again at 7:44 AM."
        let ref1 = localCalendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 3, minute: 9))!
        let p1 = UsageLimitParser.parseResetDate(from: sameDayLog, referenceDate: ref1, calendar: localCalendar)
        XCTAssertEqual(localCalendar.dateComponents([.day, .hour, .minute], from: p1!), DateComponents(day: 1, hour: 7, minute: 44))

        let nextDayLog = "5-hour limit reached · resets 2am"
        let ref2 = localCalendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 23, minute: 30))!
        let p2 = UsageLimitParser.parseResetDate(from: nextDayLog, referenceDate: ref2, calendar: localCalendar)
        XCTAssertEqual(localCalendar.dateComponents([.day, .hour, .minute], from: p2!), DateComponents(day: 2, hour: 2, minute: 0))
    }

    func testParseChineseAndRelativeUsageLimit() {
        let zhLog = "你已达到使用上限，或在 02:42后重试。"
        let ref = localCalendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 1, minute: 17))!
        let pZh = UsageLimitParser.parseResetDate(from: zhLog, referenceDate: ref, calendar: localCalendar)
        XCTAssertEqual(localCalendar.dateComponents([.hour, .minute], from: pZh!), DateComponents(hour: 2, minute: 42))

        let relLog = "Rate limit exceeded. Try again in 2 hours 15 minutes."
        let pRel = UsageLimitParser.parseResetDate(from: relLog, referenceDate: ref, calendar: localCalendar)
        XCTAssertEqual(localCalendar.dateComponents([.hour, .minute], from: pRel!), DateComponents(hour: 3, minute: 32))
    }

    func testClaudeCodeSessionParsing() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ClaudeParse-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let jsonl = """
        {"type":"mode","mode":"normal","sessionId":"11111111-2222-3333-4444-555555555555"}
        {"type":"user","cwd":"/tmp/demo-repo","message":{"role":"user","content":"Implement unit tests"}}
        {"type":"custom-title","customTitle":"Refactor Auth Middleware"}
        {"type":"assistant","message":{"model":"claude-sonnet-4-6"}}
        {"type":"last-prompt","lastPrompt":"Run swift test and verify"}
        """
        try jsonl.write(to: tmp, atomically: true, encoding: .utf8)
        let session = ClaudeCodeProvider.parseSessionFile(url: tmp, mtime: Date(), fileSize: Int64(jsonl.utf8.count))
        XCTAssertNotNil(session)
        XCTAssertEqual(session?.provider, .claudeCode)
        XCTAssertEqual(session?.name, "Refactor Auth Middleware")
        XCTAssertEqual(session?.cwd, "/tmp/demo-repo")
        XCTAssertEqual(session?.model, "claude-sonnet-4-6")
    }

    func testGeminiCLISessionParsing() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("session-2026-12-01-abc.jsonl")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let jsonl = """
        {"sessionId":"aaaa1111-2222-3333-4444-555555555555","startTime":"2026-12-01T01:00:00Z","kind":"main"}
        {"type":"user","content":"<session_context>system header</session_context>"}
        {"type":"user","content":"Audit API error handling"}
        """
        try jsonl.write(to: tmp, atomically: true, encoding: .utf8)
        let session = GeminiCLIProvider.parseSessionFile(url: tmp, cwd: "/tmp/demo-gemini", mtime: Date(), fileSize: Int64(jsonl.utf8.count))
        XCTAssertNotNil(session)
        XCTAssertEqual(session?.provider, .geminiCLI)
        XCTAssertEqual(session?.sessionId, "aaaa1111-2222-3333-4444-555555555555")
        XCTAssertEqual(session?.name, "Audit API error handling")
        XCTAssertEqual(session?.cwd, "/tmp/demo-gemini")
    }

    func testLegacyCodexSchedulerTaskDecodingAndMigration() throws {
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("PB-Migrate-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let legacyDir = tempRoot.appendingPathComponent("CodexScheduler", isDirectory: true)
        let newDir = tempRoot.appendingPathComponent("PromptBell", isDirectory: true)
        try FileManager.default.createDirectory(at: legacyDir.appendingPathComponent("prompts"), withIntermediateDirectories: true)

        let legacyJSON = """
        [
          {
            "createdAt": "2026-11-30T19:32:23Z",
            "deliveryMode": "queuePreferredWithFallback",
            "dispatchOrder": { "parallel": {} },
            "enabled": true,
            "id": "F25B4B56-F489-4EC1-9384-3FA695EFDA48",
            "reopenChatGPTAfterFallback": true,
            "schedule": { "once": { "_0": "2026-11-30T23:47:00Z" } },
            "targets": [
              {
                "cwd": "/tmp/demo",
                "id": "623EAEB1-4C4E-4607-A128-BA5D088BA4D4",
                "promptFileName": "f25b4b56_623eaeb1.txt",
                "promptPreview": "继续",
                "reasoningEffort": "max",
                "threadId": "00000000-0000-0000-0000-000000000001",
                "threadName": "Demo Stage"
              }
            ],
            "title": "Legacy Task"
          }
        ]
        """
        try legacyJSON.write(to: legacyDir.appendingPathComponent("tasks.json"), atomically: true, encoding: .utf8)
        try "继续\n第二行测试".write(to: legacyDir.appendingPathComponent("prompts/f25b4b56_623eaeb1.txt"), atomically: true, encoding: .utf8)

        let paths = AppPaths(
            baseDirectory: newDir,
            legacyCodexSchedulerDirectory: legacyDir,
            launchAgentsDirectory: tempRoot.appendingPathComponent("agents")
        )
        let store = TaskStore(paths: paths)
        let report = store.migrateLegacyCodexSchedulerIfNeeded()
        XCTAssertTrue(report.migrated)
        XCTAssertEqual(report.taskCount, 1)

        let tasks = store.loadTasks()
        XCTAssertEqual(tasks.count, 1)
        XCTAssertEqual(tasks[0].targets[0].provider, .codex)
        XCTAssertEqual(tasks[0].targets[0].kind, .existingSession)
        XCTAssertTrue(tasks[0].autoLaunchCodexDesktop)
        XCTAssertEqual(tasks[0].retryPolicy, .default)
        XCTAssertEqual(store.loadPrompt(fileName: "f25b4b56_623eaeb1.txt"), "继续\n第二行测试")
    }

    func testLaunchdAndRetryPlistPassPlutilLint() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PromptBellPlist-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let paths = AppPaths(
            baseDirectory: tempDir.appendingPathComponent("support"),
            launchAgentsDirectory: tempDir.appendingPathComponent("agents")
        )
        let mgr = LaunchdManager(paths: paths)

        let schedules: [ScheduleKind] = [
            .once(localCalendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 7, minute: 47))!),
            .daily(hour: 8, minute: 30),
            .weekly(weekday: 2, hour: 9, minute: 0)
        ]

        for (idx, sched) in schedules.enumerated() {
            let task = ScheduledTask(title: "test-\(idx)", schedule: sched, targets: [])
            let plistObj = mgr.buildTaskPlistObject(
                task: task,
                runnerPath: "/Applications/PromptBell.app/Contents/MacOS/promptbell-runner",
                calendar: localCalendar
            )
            let progArgs = plistObj["ProgramArguments"] as? [String]
            XCTAssertEqual(progArgs?.first, "/bin/sh")
            let data = try mgr.buildTaskPlistData(
                task: task,
                runnerPath: "/Applications/PromptBell.app/Contents/MacOS/promptbell-runner",
                calendar: localCalendar
            )
            let url = tempDir.appendingPathComponent("task-\(idx).plist")
            try data.write(to: url)
            let lint = ShellRunner.run("/usr/bin/plutil", arguments: ["-lint", url.path])
            XCTAssertEqual(lint.exitCode, 0, lint.combinedOutput)
        }

        let retryTask = ScheduledTask(title: "retry-test", schedule: .once(Date().addingTimeInterval(600)), targets: [])
        let retryData = try mgr.buildRetryPlistData(
            task: retryTask,
            retryDate: Date().addingTimeInterval(120),
            nextAttempt: 1,
            runnerPath: "/Applications/PromptBell.app/Contents/MacOS/promptbell-runner",
            calendar: localCalendar
        )
        let retryURL = tempDir.appendingPathComponent("retry.plist")
        try retryData.write(to: retryURL)
        let retryLint = ShellRunner.run("/usr/bin/plutil", arguments: ["-lint", retryURL.path])
        XCTAssertEqual(retryLint.exitCode, 0, retryLint.combinedOutput)
    }

    func testRetryPolicyBackoffSequence() {
        let policy = RetryPolicy(enabled: true, backoffMinutes: [2, 5, 10])
        XCTAssertEqual(policy.nextDelayMinutes(afterAttempt: 0), 2)
        XCTAssertEqual(policy.nextDelayMinutes(afterAttempt: 1), 5)
        XCTAssertEqual(policy.nextDelayMinutes(afterAttempt: 2), 10)
        XCTAssertNil(policy.nextDelayMinutes(afterAttempt: 3))

        let disabled = RetryPolicy(enabled: false, backoffMinutes: [2, 5, 10])
        XCTAssertNil(disabled.nextDelayMinutes(afterAttempt: 0))
    }

    func testCodexRateLimitsParsingAndStaleResetHandling() {
        let jsonl = """
        {"timestamp":"2026-12-01T05:44:00.000Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":99.0,"window_minutes":300,"resets_at":1796120370},"secondary":{"used_percent":63.0,"window_minutes":10080,"resets_at":1796650950},"credits":{"has_credits":false,"unlimited":false,"balance":"0"},"plan_type":"plus"}}}
        {"timestamp":"2026-12-01T05:45:04.249Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"premium","primary":null,"secondary":null,"plan_type":"plus"}}}
        """
        let sample = QuotaMonitor.parseCodexRateLimits(fromJSONLText: jsonl)
        XCTAssertNotNil(sample)
        XCTAssertEqual(sample?.planType, "plus")
        XCTAssertEqual(sample?.primary?.usedPercent, 99.0)
        XCTAssertEqual(sample?.primary?.label, "5h")
        XCTAssertEqual(sample?.secondary?.usedPercent, 63.0)
        XCTAssertEqual(sample?.secondary?.label, "7d")

        let beforeReset = Date(timeIntervalSince1970: 1796110000)
        let afterReset = Date(timeIntervalSince1970: 1796125000)
        let snapshot = ProviderQuotaSnapshot(
            provider: .codex,
            installed: true,
            source: .officialTelemetry,
            planType: sample?.planType,
            primaryWindow: sample?.primary,
            secondaryWindow: sample?.secondary
        )
        XCTAssertEqual(snapshot.effectivePrimaryUsedPercent(at: beforeReset), 99.0)
        XCTAssertEqual(snapshot.effectivePrimaryRemainingPercent(at: beforeReset), 1.0)
        XCTAssertEqual(snapshot.effectiveSecondaryRemainingPercent(at: beforeReset), 37.0)
        XCTAssertFalse(snapshot.isPrimaryStaleAfterReset(at: beforeReset))
        XCTAssertEqual(snapshot.effectivePrimaryUsedPercent(at: afterReset), 0.0)
        XCTAssertEqual(snapshot.effectivePrimaryRemainingPercent(at: afterReset), 100.0)
        XCTAssertTrue(snapshot.isPrimaryStaleAfterReset(at: afterReset))
    }

    func testAntigravityTranscriptUsageParsing() {
        let now = localCalendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 16, minute: 0))!
        let jsonl = """
        {"step_index":1,"type":"GENERIC","created_at":"2026-12-01T06:00:00Z","content":"hi"}
        {"step_index":2,"type":"PLANNER_RESPONSE","created_at":"2026-12-01T06:05:00Z","model":"gemini-4-neon-xhigh","input_tokens":20000,"cache_read_tokens":5000,"output_tokens":1200}
        {"step_index":3,"type":"PLANNER_RESPONSE","created_at":"2026-12-01T07:10:00Z","model":"gemini-4-neon-xhigh","input_tokens":15000,"cache_read_tokens":10000,"output_tokens":800}
        """
        let parsed = QuotaMonitor.parseAntigravityTranscriptUsage(fromJSONLBlocks: [jsonl], now: now, calendar: localCalendar)
        XCTAssertEqual(parsed.windowTurns, 2)
        XCTAssertEqual(parsed.todayTurns, 2)
        XCTAssertEqual(parsed.todayTokens, 52000)
        XCTAssertEqual(parsed.todayBreakdown.inputTokens, 35000)
        XCTAssertEqual(parsed.todayBreakdown.cacheReadTokens, 15000)
        XCTAssertEqual(parsed.todayBreakdown.outputTokens, 2000)
        XCTAssertEqual(parsed.topModels.first, "gemini-4-neon-xhigh")
    }

    func testCodexSingletonLockPIDParsingAndStaleCleanup() throws {
        XCTAssertEqual(CodexProvider.parseSingletonLockPID(from: "MacBook-Air.local-710"), 710)
        XCTAssertEqual(CodexProvider.parseSingletonLockPID(from: "my-host-name-4291"), 4291)
        XCTAssertNil(CodexProvider.parseSingletonLockPID(from: "invalid-no-pid"))
        XCTAssertNil(CodexProvider.parseSingletonLockPID(from: "host-0"))

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CodexLockTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let fm = FileManager.default
        let lock = tempDir.appendingPathComponent("SingletonLock")
        let cookie = tempDir.appendingPathComponent("SingletonCookie")
        let sock = tempDir.appendingPathComponent("SingletonSocket")
        try fm.createSymbolicLink(atPath: lock.path, withDestinationPath: "demo-host.local-99999")
        try fm.createSymbolicLink(atPath: cookie.path, withDestinationPath: "123456")
        try fm.createSymbolicLink(atPath: sock.path, withDestinationPath: "/tmp/demo.sock")

        // 若判定进程存活，绝不清理锁文件
        let cleanedWhenAlive = CodexProvider.cleanupStaleSingletonLocksIfDead(in: tempDir) { _ in true }
        XCTAssertFalse(cleanedWhenAlive)
        XCTAssertTrue((try? fm.destinationOfSymbolicLink(atPath: lock.path)) != nil)

        // 若判定进程已退出，清理三个陈旧死锁文件
        let cleanedWhenDead = CodexProvider.cleanupStaleSingletonLocksIfDead(in: tempDir) { _ in false }
        XCTAssertTrue(cleanedWhenDead)
        XCTAssertNil(try? fm.destinationOfSymbolicLink(atPath: lock.path))
        XCTAssertNil(try? fm.destinationOfSymbolicLink(atPath: cookie.path))
        XCTAssertNil(try? fm.destinationOfSymbolicLink(atPath: sock.path))
    }

    func testClaudeUsageParsingDeduplicatesAndBuilds5hWindow() {
        let now = localCalendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 15, minute: 0))!
        let jsonl = """
        {"type":"assistant","timestamp":"2026-12-01T05:00:00.000Z","message":{"id":"msg_1","model":"claude-sonnet-4-6","usage":{"input_tokens":1000,"output_tokens":500,"cache_read_input_tokens":4000,"cache_creation_input_tokens":500}}}
        {"type":"assistant","timestamp":"2026-12-01T05:00:01.000Z","message":{"id":"msg_1","model":"claude-sonnet-4-6","usage":{"input_tokens":1000,"output_tokens":500,"cache_read_input_tokens":4000,"cache_creation_input_tokens":500}}}
        {"type":"assistant","timestamp":"2026-12-01T06:00:00.000Z","message":{"id":"msg_2","model":"claude-opus-4-6","usage":{"input_tokens":2000,"output_tokens":1000,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}
        {"type":"assistant","timestamp":"2026-12-01T06:10:00.000Z","message":{"id":"msg_syn","model":"<synthetic>","usage":{"input_tokens":999,"output_tokens":0}}}
        """
        let parsed = QuotaMonitor.parseClaudeUsage(fromJSONLBlocks: [jsonl], now: now, calendar: localCalendar)
        XCTAssertEqual(parsed.windowTurns, 2)
        XCTAssertEqual(parsed.windowTokens, 9000)
        XCTAssertEqual(parsed.todayBreakdown.inputTokens, 3000)
        XCTAssertEqual(parsed.todayBreakdown.outputTokens, 1500)
        XCTAssertEqual(parsed.todayBreakdown.cacheReadTokens, 4000)
        XCTAssertEqual(parsed.todayBreakdown.cacheWriteTokens, 500)
        XCTAssertEqual(parsed.dailyBuckets.count, 7)
        XCTAssertNotNil(parsed.windowStart)
        XCTAssertNotNil(parsed.windowEnd)
    }
}
