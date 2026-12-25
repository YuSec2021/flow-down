import Foundation
import Security
import CFNetwork

struct SystemProxyConfig: Sendable, Equatable {
    let httpProxy: String?
    let httpsProxy: String?

    var summaryText: String {
        if let https = httpsProxy, let http = httpProxy {
            return https == http ? https : "HTTP \(http) / HTTPS \(https)"
        }
        if let https = httpsProxy { return "HTTPS \(https)" }
        if let http = httpProxy { return "HTTP \(http)" }
        return "未启用（直连）"
    }

    static func parse(settings: [AnyHashable: Any]) -> SystemProxyConfig {
        let httpEnabled = (settings[kCFNetworkProxiesHTTPEnable as String] as? NSNumber)?.intValue == 1
        let httpsEnabled = (settings[kCFNetworkProxiesHTTPSEnable as String] as? NSNumber)?.intValue == 1

        let httpHost = (settings[kCFNetworkProxiesHTTPProxy as String] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let httpPort = (settings[kCFNetworkProxiesHTTPPort as String] as? NSNumber)?.intValue

        let httpsHost = (settings[kCFNetworkProxiesHTTPSProxy as String] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let httpsPort = (settings[kCFNetworkProxiesHTTPSPort as String] as? NSNumber)?.intValue

        let httpURL: String? = (httpEnabled && httpHost?.isEmpty == false)
            ? formatProxyURL(host: httpHost!, port: httpPort)
            : nil
        let httpsURL: String? = (httpsEnabled && httpsHost?.isEmpty == false)
            ? formatProxyURL(host: httpsHost!, port: httpsPort)
            : nil

        return SystemProxyConfig(httpProxy: httpURL, httpsProxy: httpsURL)
    }

    static func current() -> SystemProxyConfig {
        guard let dict = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [AnyHashable: Any] else {
            return SystemProxyConfig(httpProxy: nil, httpsProxy: nil)
        }
        return parse(settings: dict)
    }

    static func formatProxyURL(host: String, port: Int?) -> String {
        let cleanHost = host.contains("://") ? host : "http://\(host)"
        if let port, port > 0 {
            return "\(cleanHost):\(port)"
        }
        return cleanHost
    }
}

enum Aria2Error: LocalizedError {
    case binaryNotFound
    case failedToStart(String)
    case rpcError(code: Int, message: String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .binaryNotFound:
            return "未找到内置或本机 aria2c 可执行文件，请在设置中检查引擎路径。"
        case .failedToStart(let reason):
            return "aria2c 引擎启动失败：\(reason)"
        case .rpcError(let code, let message):
            return "aria2 RPC 错误 (\(code))：\(message)"
        case .invalidResponse:
            return "aria2 RPC 返回了无法解析的响应"
        }
    }
}

/// Thread-safe bounded ring buffer capturing aria2c stderr without blocking the pipe.
private final class StderrBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private let maxBytes = 4096

    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        data.append(chunk)
        if data.count > maxBytes {
            data.removeFirst(data.count - maxBytes)
        }
    }

    func snapshot() -> String {
        lock.lock()
        defer { lock.unlock() }
        return String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}

/// Manages a bundled or local aria2c subprocess communicating over loopback JSON-RPC 2.0.
actor Aria2Engine: TransferEngine {
    nonisolated let capabilities = EngineCapabilities(
        supportsActiveSegmentRanges: false,
        supportsGlobalSpeedLimit: true,
        supportsPerTaskConcurrency: true
    )

    private var process: Process?
    private var stderrPipe: Pipe?
    private var startupTask: Task<Void, Error>?
    private var rpcPort: UInt16 = 0
    private var rpcSecret: String = ""
    private var configFileURL: URL?
    private var customBinaryPath: String?
    private let session: URLSession

    static let defaultUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X) Flowdown/1.0"

    init(customBinaryPath: String? = nil) {
        self.customBinaryPath = customBinaryPath
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        // Loopback JSON-RPC must never route through an external system proxy
        config.connectionProxyDictionary = [:]
        self.session = URLSession(configuration: config)
    }

    func setCustomBinaryPath(_ path: String?) {
        let trimmed = path?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.customBinaryPath = (trimmed?.isEmpty == false) ? trimmed : nil
    }

    func resolvedBinaryURL() -> URL? {
        // 1. Bundled binary inside Flowdown.app/Contents/Helpers/aria2c
        let bundled = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/aria2c")
        if FileManager.default.isExecutableFile(atPath: bundled.path) {
            return bundled
        }

        // 2. User-configured override path
        if let custom = customBinaryPath,
           FileManager.default.isExecutableFile(atPath: custom) {
            return URL(fileURLWithPath: custom)
        }

        // 3. Common macOS locations
        let fallbacks = [
            "/opt/homebrew/bin/aria2c",
            "/usr/local/bin/aria2c",
            "/usr/bin/aria2c"
        ]
        for path in fallbacks {
            if FileManager.default.isExecutableFile(atPath: path) {
                return URL(fileURLWithPath: path)
            }
        }
        return nil
    }

    func isRunning() -> Bool {
        process?.isRunning ?? false
    }

    func startEngineIfNeeded() async throws {
        if let proc = process, proc.isRunning, startupTask == nil {
            return
        }
        if let existing = startupTask {
            return try await existing.value
        }

        let task = Task {
            try await self.performStartEngine()
        }
        startupTask = task
        do {
            try await task.value
            startupTask = nil
        } catch {
            startupTask = nil
            throw error
        }
    }

    private func performStartEngine() async throws {
        if let proc = process, proc.isRunning {
            return
        }

        guard let binaryURL = resolvedBinaryURL() else {
            throw Aria2Error.binaryNotFound
        }

        let port = Self.pickAvailablePort()
        let secret = Self.generateSecret()
        let confURL = try Self.writeConfigFile(port: port, secret: secret)

        let proxy = SystemProxyConfig.current()
        let proc = Process()
        proc.executableURL = binaryURL
        var args = [
            "--conf-path=\(confURL.path)",
            "--enable-rpc=true",
            "--rpc-listen-all=false",
            "--rpc-allow-origin-all=false",
            "--continue=true",
            "--auto-file-renaming=false",
            "--allow-overwrite=true",
            "--file-allocation=none",
            "--max-concurrent-downloads=5",
            "--min-split-size=16M",
            "--retry-wait=3",
            "--max-tries=5",
            "--user-agent=\(Self.defaultUserAgent)",
            "--console-log-level=warn",
            "--summary-interval=0"
        ]
        if let httpProxy = proxy.httpProxy {
            args.append("--http-proxy=\(httpProxy)")
        }
        if let httpsProxy = proxy.httpsProxy {
            args.append("--https-proxy=\(httpsProxy)")
        }
        proc.arguments = args
        proc.standardOutput = FileHandle.nullDevice
        let errPipe = Pipe()
        let errBuffer = StderrBuffer()
        errPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
            } else {
                errBuffer.append(chunk)
            }
        }
        proc.standardError = errPipe

        do {
            try proc.run()
        } catch {
            errPipe.fileHandleForReading.readabilityHandler = nil
            throw Aria2Error.failedToStart(error.localizedDescription)
        }

        self.process = proc
        self.stderrPipe = errPipe
        self.rpcPort = port
        self.rpcSecret = secret
        self.configFileURL = confURL

        // Wait until RPC responds (75 * 40ms = ~3 seconds)
        for _ in 0..<75 {
            if !proc.isRunning {
                try? await Task.sleep(for: .milliseconds(30))
                let detail = RedactedLog.sanitize(errBuffer.snapshot())
                let suffix = detail.isEmpty ? "" : "：\(detail)"
                throw Aria2Error.failedToStart("进程在启动后立即退出（exit \(proc.terminationStatus)）\(suffix)")
            }
            if (try? await callRPC(method: "aria2.getVersion", params: [])) != nil {
                RedactedLog.info("aria2c started on loopback port \(port) using \(binaryURL.path)")
                return
            }
            try await Task.sleep(for: .milliseconds(40))
        }

        let detail = RedactedLog.sanitize(errBuffer.snapshot())
        let suffix = detail.isEmpty ? "" : "：\(detail)"
        throw Aria2Error.failedToStart("RPC 端口在超时内未就绪\(suffix)")
    }

    func shutdown() async {
        startupTask?.cancel()
        startupTask = nil
        stderrPipe?.fileHandleForReading.readabilityHandler = nil
        try? stderrPipe?.fileHandleForReading.close()
        stderrPipe = nil
        guard let proc = process else { return }
        if proc.isRunning {
            _ = try? await callRPC(method: "aria2.shutdown", params: [])
            // Give aria2 up to 1.5s to flush .aria2 control files gracefully
            for _ in 0..<15 {
                if !proc.isRunning { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            if proc.isRunning {
                proc.terminate()
            }
        }
        process = nil
        if let confURL = configFileURL {
            try? FileManager.default.removeItem(at: confURL)
            configFileURL = nil
        }
    }

    func addTask(
        jobID: UUID,
        attemptID: UUID,
        url: URL,
        stagingDirectory: URL,
        fileName: String,
        maxConnections: Int,
        requestOptions: TransferRequestOptions = .standard
    ) async throws -> String {
        try await startEngineIfNeeded()
        let clamped = max(1, min(16, maxConnections))
        let proxy = SystemProxyConfig.current()
        var options: [String: Any] = [
            "dir": stagingDirectory.path,
            "out": FileVerifier.sanitizeFilename(fileName),
            "split": "\(clamped)",
            "max-connection-per-server": "\(clamped)",
            "continue": "true",
            "user-agent": Self.defaultUserAgent,
            "http-proxy": proxy.httpProxy ?? "",
            "https-proxy": proxy.httpsProxy ?? ""
        ]
        if let httpProxy = proxy.httpProxy {
            options["http-proxy"] = httpProxy
        }
        if let httpsProxy = proxy.httpsProxy {
            options["https-proxy"] = httpsProxy
        }
        options.merge(Self.rpcOptions(for: requestOptions)) { _, override in override }
        let result = try await callRPC(method: "aria2.addUri", params: [[url.absoluteString], options])
        guard let gid = result as? String else {
            throw Aria2Error.invalidResponse
        }
        RedactedLog.info("Added aria2 task \(gid) for \(url.absoluteString)")
        return gid
    }

    /// aria2 has a dedicated User-Agent option; everything else is passed as raw header lines.
    static func rpcOptions(for request: TransferRequestOptions) -> [String: Any] {
        var options: [String: Any] = [:]
        var headerLines: [String] = []
        for (name, value) in request.httpHeaders.sorted(by: { $0.key < $1.key }) {
            guard !(name + value).contains(where: \.isNewline) else { continue }
            if name.lowercased() == "user-agent" {
                options["user-agent"] = value
            } else {
                headerLines.append("\(name): \(value)")
            }
        }
        if !headerLines.isEmpty {
            options["header"] = headerLines
        }
        if let mib = request.minSplitSizeMiB {
            options["min-split-size"] = "\(mib)M"
        }
        return options
    }

    func pause(engineTaskID: String) async throws {
        try await startEngineIfNeeded()
        _ = try await callRPC(method: "aria2.pause", params: [engineTaskID])
    }

    func resume(engineTaskID: String) async throws {
        try await startEngineIfNeeded()
        _ = try await callRPC(method: "aria2.unpause", params: [engineTaskID])
    }

    func remove(engineTaskID: String) async throws {
        guard isRunning() else { return }
        _ = try? await callRPC(method: "aria2.forceRemove", params: [engineTaskID])
        _ = try? await callRPC(method: "aria2.removeDownloadResult", params: [engineTaskID])
    }

    func removeDownloadResult(engineTaskID: String) async {
        guard isRunning() else { return }
        _ = try? await callRPC(method: "aria2.removeDownloadResult", params: [engineTaskID])
    }

    func setGlobalSpeedLimit(bytesPerSec: Int64) async throws {
        guard isRunning() else { return }
        let limitStr = bytesPerSec <= 0 ? "0" : "\(bytesPerSec)"
        _ = try await callRPC(method: "aria2.changeGlobalOption", params: [["max-overall-download-limit": limitStr]])
    }

    func pollStatus(jobID: UUID, attemptID: UUID, engineTaskID: String) async throws -> TransferEvent {
        let keys = [
            "status",
            "totalLength",
            "completedLength",
            "downloadSpeed",
            "connections",
            "bitfield",
            "errorCode",
            "errorMessage",
            "files"
        ]
        let result = try await callRPC(method: "aria2.tellStatus", params: [engineTaskID, keys])
        guard let dict = result as? [String: Any] else {
            throw Aria2Error.invalidResponse
        }

        let statusStr = dict["status"] as? String ?? ""
        let completed = Int64(dict["completedLength"] as? String ?? "") ?? 0
        let totalRaw = Int64(dict["totalLength"] as? String ?? "") ?? 0
        let total: Int64? = totalRaw > 0 ? totalRaw : nil
        let speed = Double(dict["downloadSpeed"] as? String ?? "") ?? 0
        let connections = Int(dict["connections"] as? String ?? "") ?? 0
        let bitfield = dict["bitfield"] as? String
        let errorCode = Int(dict["errorCode"] as? String ?? "")
        let errorMsg = dict["errorMessage"] as? String

        var stagingPath: String?
        if let files = dict["files"] as? [[String: Any]],
           let firstPath = files.first?["path"] as? String,
           !firstPath.isEmpty {
            stagingPath = firstPath
        }

        let isDiskFull = statusStr == "error" && DiskSpaceGuard.isDiskFullError(aria2ErrorCode: errorCode, errorMessage: errorMsg)
        let mappedState: JobState
        switch statusStr {
        case "active":
            mappedState = .downloading
        case "waiting":
            mappedState = .queued
        case "paused":
            mappedState = .paused
        case "complete":
            mappedState = .verifying
        case "error":
            mappedState = isDiskFull ? .diskFull : .failed
        case "removed":
            mappedState = .cancelled
        default:
            mappedState = .downloading
        }

        let resolvedError: String? = {
            if mappedState == .diskFull {
                return "目标磁盘空间不足（aria2 错误码 9），已保留断点文件，清理空间后可点击继续。"
            }
            if mappedState == .failed {
                return (errorMsg?.isEmpty == false) ? errorMsg : "下载失败"
            }
            return nil
        }()

        return TransferEvent(
            jobID: jobID,
            attemptID: attemptID,
            timestamp: Date(),
            state: mappedState,
            completedBytes: completed,
            totalBytes: total,
            speedBytesPerSec: speed,
            connections: connections,
            bitfieldHex: bitfield,
            engineTaskID: engineTaskID,
            stagingPath: stagingPath,
            error: resolvedError
        )
    }

    // MARK: - JSON-RPC 2.0 Transport

    private func callRPC(method: String, params: [Any]) async throws -> Any {
        guard rpcPort != 0 else {
            throw Aria2Error.failedToStart("RPC 端口未初始化")
        }
        let endpoint = URL(string: "http://127.0.0.1:\(rpcPort)/jsonrpc")!
        var fullParams: [Any] = ["token:\(rpcSecret)"]
        fullParams.append(contentsOf: params)

        let body: [String: Any] = [
            "jsonrpc": "2.0",
            "id": UUID().uuidString,
            "method": method,
            "params": fullParams
        ]

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, _) = try await session.data(for: request)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Aria2Error.invalidResponse
        }

        if let err = json["error"] as? [String: Any] {
            let code = err["code"] as? Int ?? -1
            let message = err["message"] as? String ?? "Unknown RPC error"
            throw Aria2Error.rpcError(code: code, message: message)
        }

        guard let result = json["result"] else {
            throw Aria2Error.invalidResponse
        }
        return result
    }

    // MARK: - Helpers

    private static func pickAvailablePort() -> UInt16 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return 16800 }
        defer { close(fd) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else { return 16800 }

        var boundAddr = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                getsockname(fd, sockPtr, &len)
            }
        }
        guard nameResult == 0 else { return 16800 }
        return UInt16(bigEndian: boundAddr.sin_port)
    }

    private static func generateSecret() -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func writeConfigFile(port: UInt16, secret: String) throws -> URL {
        let tempDir = FileManager.default.temporaryDirectory
        let confURL = tempDir.appendingPathComponent("flowdown-aria2-\(UUID().uuidString).conf")
        let content = """
        rpc-listen-port=\(port)
        rpc-secret=\(secret)
        """
        try content.write(to: confURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: confURL.path)
        return confURL
    }
}
