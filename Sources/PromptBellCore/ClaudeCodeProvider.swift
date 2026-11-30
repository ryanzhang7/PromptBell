import Foundation

public final class ClaudeCodeProvider: AgentProvider, Sendable {
    public let paths: AppPaths

    public init(paths: AppPaths = .default) {
        self.paths = paths
    }

    public var id: ProviderID { .claudeCode }

    public var capabilities: ProviderCapabilities {
        ProviderCapabilities(
            supportsLiveDesktopQueue: false,
            supportsSessionResume: true,
            supportsNewTask: true,
            supportsLimitDetection: true,
            supportsDesktopDeepLink: false
        )
    }

    public func binaryPath() -> String? {
        AppPaths.resolveClaudeBinary()
    }

    public func version() -> String? {
        guard let bin = binaryPath() else { return nil }
        let res = ShellRunner.run(bin, arguments: ["--version"], timeoutSeconds: 5)
        guard res.exitCode == 0 else { return nil }
        return res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func isDesktopRunning() -> Bool {
        ShellRunner.run("/usr/bin/pgrep", arguments: ["-x", "Claude"], timeoutSeconds: 3).exitCode == 0
    }

    /// 扫描 ~/.claude/projects/*/*.jsonl（仅读取头尾切片，避免把大文件全载入内存）
    public func listSessions(limit: Int = 60) -> [AgentSession] {
        let fm = FileManager.default
        let root = paths.claudeProjectsDirectory
        guard let projectDirs = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var candidates: [(url: URL, mtime: Date, size: Int64)] = []
        for dir in projectDirs {
            guard (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            guard let files = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for file in files where file.pathExtension == "jsonl" {
                let stem = file.deletingPathExtension().lastPathComponent
                if stem.hasPrefix("agent-") { continue } // 跳过子代理记录
                let vals = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey])
                guard vals?.isRegularFile == true else { continue }
                let mtime = vals?.contentModificationDate ?? .distantPast
                let size = Int64(vals?.fileSize ?? 0)
                if size < 64 { continue }
                candidates.append((file, mtime, size))
            }
        }

        candidates.sort { $0.mtime > $1.mtime }
        var sessions: [AgentSession] = []
        for item in candidates.prefix(limit) {
            if let session = Self.parseSessionFile(url: item.url, mtime: item.mtime, fileSize: item.size) {
                sessions.append(session)
            }
        }
        return sessions
    }

    public func detectLatestUsageLimit(lookbackHours: TimeInterval = 24) -> UsageLimitInfo? {
        let fm = FileManager.default
        let root = paths.claudeProjectsDirectory
        guard let projectDirs = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
            return nil
        }

        let cutoff = Date().addingTimeInterval(-lookbackHours * 3600)
        var recentFiles: [(url: URL, mtime: Date)] = []
        for dir in projectDirs {
            guard let files = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for f in files where f.pathExtension == "jsonl" {
                if let mtime = try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                   mtime >= cutoff {
                    recentFiles.append((f, mtime))
                }
            }
        }
        recentFiles.sort { $0.mtime > $1.mtime }

        for item in recentFiles.prefix(10) {
            guard let tailText = Self.readTailText(url: item.url, maxBytes: 16_384) else { continue }
            for line in tailText.split(separator: "\n").reversed() {
                let s = String(line)
                guard UsageLimitParser.looksLikeUsageLimitError(s) else { continue }
                if let resetAt = UsageLimitParser.parseResetDate(from: s, referenceDate: item.mtime) {
                    return UsageLimitInfo(
                        provider: .claudeCode,
                        detectedAt: item.mtime,
                        resetAt: resetAt,
                        rawMessage: String(s.prefix(220))
                    )
                }
            }
        }
        return nil
    }

    public func deliver(_ context: DeliveryContext) -> ProviderDeliveryOutcome {
        let target = context.target
        guard let claudeBin = binaryPath() else {
            let msg = "未找到 Claude Code CLI（claude）"
            try? msg.write(to: context.logFileURL, atomically: true, encoding: .utf8)
            return ProviderDeliveryOutcome(result: TargetRunResult(
                provider: .claudeCode,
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
            method = "claude-resume"
        } else {
            method = "claude-new"
        }
        args += ["-p", context.prompt, "--permission-mode", target.claudePermissionMode.rawValue]

        let res = ShellRunner.run(claudeBin, arguments: args, currentDirectoryURL: cwdURL, environment: context.environment)
        let output = res.combinedOutput
        try? output.write(to: context.logFileURL, atomically: true, encoding: .utf8)
        let hitLimit = UsageLimitParser.looksLikeUsageLimitError(output)

        let summary: String
        if hitLimit {
            summary = "Claude Code 仍命中限额，准备退避重试"
        } else if res.exitCode == 0 {
            summary = target.kind == .newTask ? "Claude Code 新任务执行完成" : "Claude Code 原会话续跑完成"
        } else {
            let firstErr = output.split(separator: "\n").first.map(String.init) ?? "RC=\(res.exitCode)"
            summary = "Claude Code 退出码 \(res.exitCode): \(firstErr.prefix(90))"
        }

        return ProviderDeliveryOutcome(result: TargetRunResult(
            provider: .claudeCode,
            threadId: target.threadId.isEmpty ? "new-task" : target.threadId,
            threadName: target.threadName,
            method: method,
            exitCode: hitLimit ? 42 : res.exitCode,
            consumedConfirmed: res.exitCode == 0 && !hitLimit,
            hitUsageLimitAgain: hitLimit,
            logPath: context.logFileURL.path,
            summary: summary
        ))
    }

    // MARK: - Lightweight JSONL Parser

    public static func parseSessionFile(url: URL, mtime: Date, fileSize: Int64) -> AgentSession? {
        let sessionId = url.deletingPathExtension().lastPathComponent
        guard !sessionId.isEmpty else { return nil }

        let headText = readHeadText(url: url, maxBytes: 40_960) ?? ""
        let tailText = fileSize > 40_960 ? (readTailText(url: url, maxBytes: 32_768) ?? "") : ""
        let combinedLines = headText.split(separator: "\n") + tailText.split(separator: "\n")

        var cwd: String?
        var customTitle: String?
        var summary: String?
        var lastPrompt: String?
        var firstUserText: String?
        var model: String = ""

        for rawLine in combinedLines {
            guard let data = rawLine.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }
            if cwd == nil, let c = obj["cwd"] as? String, !c.isEmpty {
                cwd = c
            }
            let type = obj["type"] as? String ?? ""
            if type == "custom-title", let ct = obj["customTitle"] as? String, !ct.isEmpty {
                customTitle = ct
            } else if type == "summary", let s = obj["summary"] as? String, !s.isEmpty {
                summary = s
            } else if type == "last-prompt", let lp = obj["lastPrompt"] as? String, !lp.isEmpty {
                lastPrompt = lp
            } else if type == "user", firstUserText == nil, let msg = obj["message"] as? [String: Any] {
                if let str = msg["content"] as? String, !str.isEmpty {
                    firstUserText = str
                } else if let parts = msg["content"] as? [[String: Any]] {
                    for part in parts where (part["type"] as? String) == "text" {
                        if let t = part["text"] as? String, !t.isEmpty {
                            firstUserText = t
                            break
                        }
                    }
                }
            } else if model.isEmpty, type == "assistant",
                      let msg = obj["message"] as? [String: Any],
                      let m = msg["model"] as? String, !m.isEmpty {
                model = m
            }
        }

        let resolvedCwd = cwd ?? FileManager.default.homeDirectoryForCurrentUser.path
        let rawTitle = [customTitle, summary, lastPrompt, firstUserText]
            .compactMap { $0?.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? sessionId
        let displayTitle = rawTitle.count > 72 ? String(rawTitle.prefix(72)) + "…" : rawTitle
        let estTokens = max(1, Int(fileSize / 4))

        return AgentSession(
            provider: .claudeCode,
            sessionId: sessionId,
            name: displayTitle,
            cwd: resolvedCwd,
            model: model,
            reasoningEffort: "",
            updatedAt: mtime,
            isPinned: false,
            isLoadedInDesktop: false,
            estimatedTokens: estTokens
        )
    }

    private static func readHeadText(url: URL, maxBytes: Int) -> String? {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? fh.close() }
        let data = (try? fh.read(upToCount: maxBytes)) ?? Data()
        return String(data: data, encoding: .utf8)
    }

    private static func readTailText(url: URL, maxBytes: Int) -> String? {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? fh.close() }
        let end = (try? fh.seekToEnd()) ?? 0
        let offset = end > UInt64(maxBytes) ? end - UInt64(maxBytes) : 0
        try? fh.seek(toOffset: offset)
        let data = (try? fh.readToEnd()) ?? Data()
        return String(data: data, encoding: .utf8)
    }
}
