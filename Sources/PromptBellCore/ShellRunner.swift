import Foundation

public struct ShellResult: Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

    public var combinedOutput: String {
        [stdout, stderr].filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

public enum ShellRunner {
    @discardableResult
    public static func run(
        _ executablePath: String,
        arguments: [String] = [],
        currentDirectoryURL: URL? = nil,
        environment: [String: String]? = nil,
        timeoutSeconds: TimeInterval? = nil
    ) -> ShellResult {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executablePath)
        proc.arguments = arguments
        if let currentDirectoryURL {
            proc.currentDirectoryURL = currentDirectoryURL
        }
        if let environment {
            proc.environment = environment
        }

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        var stdoutData = Data()
        var stderrData = Data()
        let readGroup = DispatchGroup()

        do {
            try proc.run()
        } catch {
            return ShellResult(exitCode: -1, stdout: "", stderr: error.localizedDescription)
        }

        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            stdoutData = outPipe.fileHandleForReading.readDataToEndOfFile()
            readGroup.leave()
        }

        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            stderrData = errPipe.fileHandleForReading.readDataToEndOfFile()
            readGroup.leave()
        }

        var timedOut = false
        if let timeoutSeconds, timeoutSeconds > 0 {
            let doneSem = DispatchSemaphore(value: 0)
            DispatchQueue.global(qos: .utility).async {
                proc.waitUntilExit()
                doneSem.signal()
            }
            if doneSem.wait(timeout: .now() + timeoutSeconds) == .timedOut {
                timedOut = true
                proc.terminate()
                _ = doneSem.wait(timeout: .now() + 2)
            }
        } else {
            proc.waitUntilExit()
        }

        readGroup.wait()

        let outStr = String(data: stdoutData, encoding: .utf8) ?? ""
        var errStr = String(data: stderrData, encoding: .utf8) ?? ""
        if timedOut {
            errStr += (errStr.isEmpty ? "" : "\n") + "[PromptBell] Process timed out."
        }
        return ShellResult(
            exitCode: timedOut ? 124 : proc.terminationStatus,
            stdout: outStr,
            stderr: errStr
        )
    }
}
