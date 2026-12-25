import Foundation

/// Locates the external command-line tools Flowdown reuses instead of reimplementing.
enum ExternalTool: String, Sendable {
    case ytDlp = "yt-dlp"
    case ffmpeg

    /// GUI apps inherit a minimal PATH, so Homebrew locations have to be listed explicitly.
    /// yt-dlp also needs them to find its own helpers (a JavaScript runtime, for example).
    static let searchDirectories = [
        "/opt/homebrew/bin",
        "/usr/local/bin",
        NSHomeDirectory() + "/.local/bin",
        "/usr/bin"
    ]

    /// An explicit user path wins over the bundled copy: yt-dlp goes stale quickly, so users must be able to override it.
    func locate(customPath: String? = nil) -> URL? {
        var candidates: [String] = []
        if let custom = customPath?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            candidates.append((custom as NSString).expandingTildeInPath)
        }
        candidates.append(Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/\(rawValue)").path)
        candidates += Self.searchDirectories.map { "\($0)/\(rawValue)" }

        let fm = FileManager.default
        return candidates.first { path in
            var isDirectory: ObjCBool = false
            return fm.fileExists(atPath: path, isDirectory: &isDirectory)
                && !isDirectory.boolValue
                && fm.isExecutableFile(atPath: path)
        }.map { URL(fileURLWithPath: $0) }
    }

    static func environment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let inherited = env["PATH"].map { [$0] } ?? []
        env["PATH"] = (searchDirectories + inherited + ["/bin"]).joined(separator: ":")
        return env
    }
}

struct ProcessOutput: Sendable {
    let status: Int32
    let stdout: Data
    let stderr: Data

    var stderrText: String { String(decoding: stderr, as: UTF8.self) }
}

enum ProcessRunnerError: LocalizedError {
    case timedOut(tool: String)

    var errorDescription: String? {
        switch self {
        case .timedOut(let tool): return "\(tool) 执行超时，请检查网络或代理后重试。"
        }
    }
}

/// Runs a short-lived child process, draining both pipes and terminating it on cancellation or timeout.
enum ProcessRunner {
    static func run(
        executable: URL,
        arguments: [String],
        environment: [String: String] = ExternalTool.environment(),
        timeout: Duration? = nil
    ) async throws -> ProcessOutput {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        let (exits, exitContinuation) = AsyncStream<Int32>.makeStream()
        process.terminationHandler = { finished in
            exitContinuation.yield(finished.terminationStatus)
            exitContinuation.finish()
        }

        let control = ProcessControl(process)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try control.launch()

            let watchdog = timeout.map { limit in
                Task {
                    try await Task.sleep(for: limit)
                    control.terminate(timedOut: true)
                }
            }
            defer { watchdog?.cancel() }

            async let stdout = drain(outPipe.fileHandleForReading)
            async let stderr = drain(errPipe.fileHandleForReading)
            let (out, err) = await (stdout, stderr)
            // The stream buffers the status, so an exit before this point is not missed. It is awaited in an
            // unstructured task because AsyncStream iteration would otherwise end early on cancellation.
            let status = await Task { () -> Int32 in
                for await status in exits { return status }
                return -1
            }.value

            try Task.checkCancellation()
            if control.didTimeOut {
                throw ProcessRunnerError.timedOut(tool: executable.lastPathComponent)
            }
            return ProcessOutput(status: status, stdout: out, stderr: err)
        } onCancel: {
            control.terminate(timedOut: false)
        }
    }

    private static func drain(_ handle: FileHandle) async -> Data {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: (try? handle.readToEnd()) ?? Data())
            }
        }
    }
}

/// Serialises launch and termination so a cancellation that lands before launch is never lost.
private final class ProcessControl: @unchecked Sendable {
    private let lock = NSLock()
    private let process: Process
    private var terminationRequested = false
    private var timedOut = false

    init(_ process: Process) {
        self.process = process
    }

    var didTimeOut: Bool { lock.withLock { timedOut } }

    func launch() throws {
        try lock.withLock {
            guard !terminationRequested else { throw CancellationError() }
            try process.run()
        }
    }

    func terminate(timedOut: Bool) {
        lock.withLock {
            terminationRequested = true
            guard process.isRunning else { return }
            self.timedOut = self.timedOut || timedOut
            process.terminate()
        }
    }
}
