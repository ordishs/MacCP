import Foundation

public protocol ScriptRunning: Sendable {
    func runJXA(_ source: String, args: [String], timeout: TimeInterval) async throws -> String
}

public struct OSAScriptRunner: ScriptRunning {
    public init() {}

    public func runJXA(_ source: String, args: [String], timeout: TimeInterval) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                process.arguments = ["-l", "JavaScript", "-e", source] + args

                let stdout = Pipe()
                let stderr = Pipe()
                process.standardOutput = stdout
                process.standardError = stderr

                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: ToolError("Could not start osascript: \(error.localizedDescription)"))

                    return
                }

                let timedOut = LockedFlag()
                let timer = DispatchWorkItem {
                    timedOut.set()
                    process.terminate()
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)

                var errorData = Data()
                let errorQueue = DispatchQueue(label: "maccp.osascript.stderr")
                let errorDone = DispatchSemaphore(value: 0)

                errorQueue.async {
                    errorData = stderr.fileHandleForReading.readDataToEndOfFile()
                    errorDone.signal()
                }

                let outputData = stdout.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                errorDone.wait()
                timer.cancel()

                if timedOut.value {
                    continuation.resume(throwing: ToolError("The script timed out after \(Int(timeout)) seconds", kind: .timeout))

                    return
                }

                let output = String(decoding: outputData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                let errorText = String(decoding: errorData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)

                if process.terminationStatus != 0 {
                    continuation.resume(throwing: ToolError(Self.explain(errorText)))

                    return
                }

                continuation.resume(returning: output)
            }
        }
    }

    static func explain(_ errorText: String) -> String {
        if errorText.contains("-1743") {
            return "macOS blocked MacCP from controlling that app. Allow it in System Settings > Privacy & Security > Automation."
        }

        if errorText.contains("-600") {
            return "The target app is not running and could not be started."
        }

        return errorText.isEmpty ? "The script failed with no message" : errorText
    }
}

final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    func set() {
        lock.lock()
        flag = true
        lock.unlock()
    }

    var value: Bool {
        lock.lock()
        defer { lock.unlock() }

        return flag
    }
}
