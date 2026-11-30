import Foundation

public final class TaskStore: Sendable {
    public let paths: AppPaths

    public init(paths: AppPaths = .default) {
        self.paths = paths
    }

    private func makeEncoder() -> JSONEncoder {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return enc
    }

    private func makeDecoder() -> JSONDecoder {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return dec
    }

    // MARK: - Tasks

    public func loadTasks() -> [ScheduledTask] {
        guard let data = try? Data(contentsOf: paths.tasksFile) else { return [] }
        return (try? makeDecoder().decode([ScheduledTask].self, from: data)) ?? []
    }

    public func saveTasks(_ tasks: [ScheduledTask]) throws {
        try paths.ensureDirectories()
        let data = try makeEncoder().encode(tasks)
        try data.write(to: paths.tasksFile, options: .atomic)
    }

    public func task(withId id: UUID) -> ScheduledTask? {
        loadTasks().first { $0.id == id }
    }

    public func upsertTask(_ task: ScheduledTask, promptsByTargetId: [UUID: String]) throws -> ScheduledTask {
        try paths.ensureDirectories()
        var tasks = loadTasks()

        // 清理旧版本中已被移除的 prompt 文件
        if let existing = tasks.first(where: { $0.id == task.id }) {
            let newFileNames = Set(task.targets.map(\.promptFileName))
            for oldTarget in existing.targets where !newFileNames.contains(oldTarget.promptFileName) {
                let oldURL = paths.promptsDirectory.appendingPathComponent(oldTarget.promptFileName)
                try? FileManager.default.removeItem(at: oldURL)
            }
        }

        for target in task.targets {
            if let content = promptsByTargetId[target.id] {
                try savePrompt(content, fileName: target.promptFileName)
            }
        }

        if let idx = tasks.firstIndex(where: { $0.id == task.id }) {
            tasks[idx] = task
        } else {
            tasks.insert(task, at: 0)
        }
        try saveTasks(tasks)
        return task
    }

    public func deleteTask(id: UUID) throws {
        var tasks = loadTasks()
        if let removed = tasks.first(where: { $0.id == id }) {
            for target in removed.targets {
                let url = paths.promptsDirectory.appendingPathComponent(target.promptFileName)
                try? FileManager.default.removeItem(at: url)
            }
        }
        tasks.removeAll { $0.id == id }
        try saveTasks(tasks)
    }

    // MARK: - Prompts

    public func promptFileName(taskId: UUID, targetId: UUID) -> String {
        "\(taskId.uuidString.prefix(8).lowercased())_\(targetId.uuidString.prefix(8).lowercased()).txt"
    }

    public func promptURL(fileName: String) -> URL {
        paths.promptsDirectory.appendingPathComponent(fileName)
    }

    public func savePrompt(_ content: String, fileName: String) throws {
        try paths.ensureDirectories()
        let url = promptURL(fileName: fileName)
        guard let data = content.data(using: .utf8) else {
            throw NSError(domain: "TaskStore", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法编码 UTF-8 提示词"])
        }
        try data.write(to: url, options: .atomic)
    }

    public func loadPrompt(fileName: String) -> String? {
        let url = promptURL(fileName: fileName)
        return try? String(contentsOf: url, encoding: .utf8)
    }

    public static func makePreview(from content: String, maxLength: Int = 64) -> String {
        let singleLine = content
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if singleLine.count <= maxLength {
            return singleLine
        }
        return String(singleLine.prefix(maxLength)) + "…"
    }

    // MARK: - Run History

    public func loadHistory() -> [RunRecord] {
        guard let data = try? Data(contentsOf: paths.historyFile) else { return [] }
        return (try? makeDecoder().decode([RunRecord].self, from: data)) ?? []
    }

    public func appendHistory(_ record: RunRecord, maxEntries: Int = 100) throws {
        try paths.ensureDirectories()
        var history = loadHistory()
        history.insert(record, at: 0)
        if history.count > maxEntries {
            history = Array(history.prefix(maxEntries))
        }
        let data = try makeEncoder().encode(history)
        try data.write(to: paths.historyFile, options: .atomic)
    }

    public func clearHistory() throws {
        try paths.ensureDirectories()
        let data = try makeEncoder().encode([RunRecord]())
        try data.write(to: paths.historyFile, options: .atomic)
    }

    // MARK: - Templates

    public static let defaultTemplates: [PromptTemplate] = [
        PromptTemplate(
            id: UUID(uuidString: "11111111-1111-1111-1111-111111111101")!,
            name: "继续",
            content: "继续"
        ),
        PromptTemplate(
            id: UUID(uuidString: "11111111-1111-1111-1111-111111111102")!,
            name: "继续并完成验证交付",
            content: "继续按原计划完成剩余步骤，并在收尾前执行必要验证、检查状态与变更文件，然后汇报结果。"
        ),
        PromptTemplate(
            id: UUID(uuidString: "11111111-1111-1111-1111-111111111103")!,
            name: "汇报当前进展与阻塞",
            content: "请先简洁汇总你已完成的部分、当前剩余步骤与阻塞项，不要跳过关键验证，随后继续推进。"
        )
    ]

    public func loadTemplates() -> [PromptTemplate] {
        if let data = try? Data(contentsOf: paths.templatesFile),
           let decoded = try? makeDecoder().decode([PromptTemplate].self, from: data),
           !decoded.isEmpty {
            return decoded
        }
        try? saveTemplates(Self.defaultTemplates)
        return Self.defaultTemplates
    }

    public func saveTemplates(_ templates: [PromptTemplate]) throws {
        try paths.ensureDirectories()
        let data = try makeEncoder().encode(templates)
        try data.write(to: paths.templatesFile, options: .atomic)
    }

    // MARK: - Preferences

    public func loadPreferences() -> AppPreferences {
        guard let data = try? Data(contentsOf: paths.preferencesFile),
              let prefs = try? makeDecoder().decode(AppPreferences.self, from: data) else {
            return AppPreferences()
        }
        return prefs
    }

    public func savePreferences(_ preferences: AppPreferences) throws {
        try paths.ensureDirectories()
        let data = try makeEncoder().encode(preferences)
        try data.write(to: paths.preferencesFile, options: .atomic)
    }
}
