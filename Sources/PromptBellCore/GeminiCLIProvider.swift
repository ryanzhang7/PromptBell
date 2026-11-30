import Foundation

public final class GeminiCLIProvider: AgentProvider, Sendable {
    public let paths: AppPaths

    public init(paths: AppPaths = .default) {
        self.paths = paths
    }

    public var id: ProviderID { .geminiCLI }

    public var capabilities: ProviderCapabilities {
        ProviderCapabilities(
            supportsLiveDesktopQueue: false,
            supportsSessionResume: true,
            supportsNewTask: true,
            supportsLimitDetection: false,
            supportsDesktopDeepLink: false
        )
    }

    public func binaryPath() -> String? {
        AppPaths.resolveGeminiBinary()
    }

    public func version() -> String? {
        guard let bin = binaryPath() else { return nil }
        let res = ShellRunner.run(bin, arguments: ["--version"], timeoutSeconds: 8)
        guard res.exitCode == 0 else { return nil }
        let clean = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? "gemini" : "gemini \(clean)"
    }

    public func isDesktopRunning() -> Bool {
        false
    }

    /// 只读扫描 ~/.gemini/tmp/<project>/.project_root 与 chats/session-*.jsonl
    public func listSessions(limit: Int = 40) -> [AgentSession] {
        let fm = FileManager.default
        let tmpRoot = paths.geminiTmpDirectory
        guard let projectDirs = try? fm.contentsOfDirectory(
            at: tmpRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var candidates: [(url: URL, cwd: String, mtime: Date, size: Int64)] = []
        for dir in projectDirs {
            guard (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            let rootFile = dir.appendingPathComponent(".project_root")
            let cwd = (try? String(contentsOf: rootFile, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !cwd.isEmpty, cwd != "/" else { continue }

            let chatsDir = dir.appendingPathComponent("chats", isDirectory: true)
            guard let files = try? fm.contentsOfDirectory(
                at: chatsDir,
                includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for f in files where f.pathExtension == "jsonl" && f.lastPathComponent.hasPrefix("session-") {
                let vals = try? f.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                let mtime = vals?.contentModificationDate ?? .distantPast
                let size = Int64(vals?.fileSize ?? 0)
                candidates.append((f, cwd, mtime, size))
            }
        }

        candidates.sort { $0.mtime > $1.mtime }
        var sessions: [AgentSession] = []
        for item in candidates.prefix(limit) {
            if let s = Self.parseSessionFile(url: item.url, cwd: item.cwd, mtime: item.mtime, fileSize: item.size) {
                sessions.append(s)
            }
        }
        return sessions
    }

    public func detectLatestUsageLimit(lookbackHours: TimeInterval = 24) -> UsageLimitInfo? {
        nil
    }

    public func deliver(_ context: DeliveryContext) -> ProviderDeliveryOutcome {
        let target = context.target
        guard let geminiBin = binaryPath() else {
            let msg = "未找到 Gemini CLI（gemini）"
            try? msg.write(to: context.logFileURL, atomically: true, encoding: .utf8)
            return ProviderDeliveryOutcome(result: TargetRunResult(
                provider: .geminiCLI,
                threadId: target.threadId,
                threadName: target.threadName,
                method: "missing-binary",
                exitCode: -1,
                consumedConfirmed: false,
                logPath: context.logFileURL.path,
                summary: msg
            ))
        }

        let cwdURL = FileManager.default.fileExists(atPath: target.cwd)
            ? URL(fileURLWithPath: target.cwd, isDirectory: true)
            : FileManager.default.homeDirectoryForCurrentUser

        var args: [String] = []
        let method: String
        if target.kind == .existingSession && !target.threadId.isEmpty {
            args += ["--resume", target.threadId]
            method = "gemini-resume"
        } else {
            method = "gemini-new"
        }
        args += ["-p", context.prompt, "--approval-mode", target.geminiApprovalMode.rawValue]

        let res = ShellRunner.run(geminiBin, arguments: args, currentDirectoryURL: cwdURL, environment: context.environment)
        let output = res.combinedOutput
        try? output.write(to: context.logFileURL, atomically: true, encoding: .utf8)
        let hitLimit = UsageLimitParser.looksLikeUsageLimitError(output)

        return ProviderDeliveryOutcome(result: TargetRunResult(
            provider: .geminiCLI,
            threadId: target.threadId.isEmpty ? "new-task" : target.threadId,
            threadName: target.threadName,
            method: method,
            exitCode: hitLimit ? 42 : res.exitCode,
            consumedConfirmed: res.exitCode == 0 && !hitLimit,
            hitUsageLimitAgain: hitLimit,
            logPath: context.logFileURL.path,
            summary: hitLimit ? "Gemini CLI 命中限额，准备退避重试" : (res.exitCode == 0 ? "Gemini CLI 执行完成" : "Gemini CLI 退出码 \(res.exitCode)")
        ))
    }

    public static func parseSessionFile(url: URL, cwd: String, mtime: Date, fileSize: Int64) -> AgentSession? {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? fh.close() }
        let data = (try? fh.read(upToCount: 24_576)) ?? Data()
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let lines = text.split(separator: "\n")
        guard let firstLine = lines.first,
              let firstData = firstLine.data(using: .utf8),
              let header = try? JSONSerialization.jsonObject(with: firstData) as? [String: Any],
              let sessionId = header["sessionId"] as? String, !sessionId.isEmpty else {
            return nil
        }

        let dirName = URL(fileURLWithPath: cwd).lastPathComponent
        var title = "Gemini · \(dirName) (\(sessionId.prefix(8)))"
        for line in lines.dropFirst().prefix(10) {
            let s = String(line)
            if s.contains("<session_context>") { continue }
            if let d = s.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               let textVal = extractUserPrompt(from: obj),
               !textVal.isEmpty {
                let clean = textVal.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                title = clean.count > 64 ? String(clean.prefix(64)) + "…" : clean
                break
            }
        }

        return AgentSession(
            provider: .geminiCLI,
            sessionId: sessionId,
            name: title,
            cwd: cwd,
            model: "gemini",
            reasoningEffort: "",
            updatedAt: mtime,
            isPinned: false,
            isLoadedInDesktop: false,
            estimatedTokens: max(1, Int(fileSize / 4))
        )
    }

    private static func extractUserPrompt(from obj: [String: Any]) -> String? {
        if let type = obj["type"] as? String, type == "user" {
            if let content = obj["content"] as? String, !content.contains("<session_context>") {
                return content
            }
            if let parts = obj["content"] as? [[String: Any]] {
                for p in parts {
                    if let t = p["text"] as? String, !t.contains("<session_context>") {
                        return t
                    }
                }
            }
        }
        return nil
    }
}
