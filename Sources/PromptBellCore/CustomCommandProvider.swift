import Foundation

/// 通用命令模板适配器：允许用户接入 OpenCode、Cursor Agent、Kimi、Grok 或任意自定义 CLI/脚本
public final class CustomCommandProvider: AgentProvider, Sendable {
    public init() {}

    public var id: ProviderID { .customCommand }

    public var capabilities: ProviderCapabilities {
        ProviderCapabilities(
            supportsLiveDesktopQueue: false,
            supportsSessionResume: false,
            supportsNewTask: true,
            supportsLimitDetection: false,
            supportsDesktopDeepLink: false
        )
    }

    public func binaryPath() -> String? { "/bin/zsh" }
    public func version() -> String? { "zsh custom runner" }
    public func isDesktopRunning() -> Bool { false }
    public func listSessions(limit: Int = 0) -> [AgentSession] { [] }
    public func detectLatestUsageLimit(lookbackHours: TimeInterval = 24) -> UsageLimitInfo? { nil }

    public func deliver(_ context: DeliveryContext) -> ProviderDeliveryOutcome {
        let target = context.target
        let template = target.customCommandTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !template.isEmpty else {
            let msg = "自定义命令模板为空"
            try? msg.write(to: context.logFileURL, atomically: true, encoding: .utf8)
            return ProviderDeliveryOutcome(result: TargetRunResult(
                provider: .customCommand,
                threadId: "custom",
                threadName: target.threadName,
                method: "custom-shell",
                exitCode: -1,
                consumedConfirmed: false,
                logPath: context.logFileURL.path,
                summary: msg
            ))
        }

        let cwdURL = FileManager.default.fileExists(atPath: target.cwd)
            ? URL(fileURLWithPath: target.cwd, isDirectory: true)
            : FileManager.default.homeDirectoryForCurrentUser

        var env = context.environment
        env["PROMPTBELL_PROMPT_FILE"] = context.promptFileURL.path
        env["PROMPTBELL_CWD"] = cwdURL.path
        env["PROMPTBELL_SESSION_ID"] = target.threadId

        // 安全占位符替换（替换为环境变量引用，避免多行提示词直接拼接造成 shell 注入或转义损坏）
        let command = template
            .replacingOccurrences(of: "{prompt_file}", with: "\"$PROMPTBELL_PROMPT_FILE\"")
            .replacingOccurrences(of: "{cwd}", with: "\"$PROMPTBELL_CWD\"")
            .replacingOccurrences(of: "{session_id}", with: "\"$PROMPTBELL_SESSION_ID\"")

        let res = ShellRunner.run("/bin/zsh", arguments: ["-c", command], currentDirectoryURL: cwdURL, environment: env)
        let output = res.combinedOutput
        try? output.write(to: context.logFileURL, atomically: true, encoding: .utf8)
        let hitLimit = UsageLimitParser.looksLikeUsageLimitError(output)

        return ProviderDeliveryOutcome(result: TargetRunResult(
            provider: .customCommand,
            threadId: target.threadId.isEmpty ? "custom" : target.threadId,
            threadName: target.threadName,
            method: "custom-shell",
            exitCode: hitLimit ? 42 : res.exitCode,
            consumedConfirmed: res.exitCode == 0 && !hitLimit,
            hitUsageLimitAgain: hitLimit,
            logPath: context.logFileURL.path,
            summary: hitLimit ? "自定义命令输出命中限额，准备退避重试" : (res.exitCode == 0 ? "自定义命令执行成功" : "自定义命令失败 (RC=\(res.exitCode))")
        ))
    }
}
