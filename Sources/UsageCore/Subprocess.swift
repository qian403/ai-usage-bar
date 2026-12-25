import Foundation

struct ToolFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// 執行外部工具並取回 stdout。環境變數要全部明列，不繼承呼叫端的。
func runTool(_ executable: URL, _ arguments: [String], environment: [String: String],
             background: Bool, timeout: TimeInterval? = nil) async throws -> Data {
    let process = Process()
    process.executableURL = executable
    process.arguments = arguments
    process.environment = environment
    process.currentDirectoryURL = FileManager.default.temporaryDirectory
    process.qualityOfService = background ? .utility : .userInitiated
    let output = Pipe(), errors = Pipe()
    process.standardOutput = output
    process.standardError = errors
    process.standardInput = FileHandle.nullDevice
    // waitUntilExit 在 GCD 執行緒上並行使用會漏掉結束通知而卡死。
    let exited = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in exited.signal() }
    try process.run()
    if let timeout {
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { if process.isRunning { process.terminate() } }
    }
    return try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .utility).async {
            let data = output.fileHandleForReading.readDataToEndOfFile()
            exited.wait()
            if process.terminationStatus == 0 { continuation.resume(returning: data) }
            else {
                let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                continuation.resume(throwing: ToolFailure(message: message.trimmingCharacters(in: .whitespacesAndNewlines)))
            }
        }
    }
}
