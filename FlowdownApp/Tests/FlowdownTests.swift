import XCTest
import CryptoKit
@testable import Flowdown

final class FlowdownTests: XCTestCase {
    func testBitfieldMapperFullAndEmpty() {
        let full = BitfieldMapper.mapToCells(bitfieldHex: "ffff", progressFallback: 0)
        XCTAssertEqual(full.count, 256)
        XCTAssertTrue(full.allSatisfy { $0 })

        let empty = BitfieldMapper.mapToCells(bitfieldHex: "0000", progressFallback: 1.0)
        XCTAssertEqual(empty.count, 256)
        XCTAssertTrue(empty.allSatisfy { !$0 })
    }

    func testBitfieldMapperHalf() {
        // 0xf0 = 1111 0000 -> first half completed, second half pending
        let half = BitfieldMapper.mapToCells(bitfieldHex: "f0", progressFallback: 0)
        XCTAssertEqual(half.count, 256)
        XCTAssertTrue(half[0..<128].allSatisfy { $0 })
        XCTAssertTrue(half[128..<256].allSatisfy { !$0 })
    }

    func testFileVerifierSanitizeAndChunkedSHA256() throws {
        XCTAssertEqual(FileVerifier.sanitizeFilename("../../etc/passwd"), "passwd")
        XCTAssertEqual(FileVerifier.sanitizeFilename(".."), "download.bin")

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let fileURL = tmpDir.appendingPathComponent("hello.txt")
        try "flowdown".data(using: .utf8)!.write(to: fileURL)

        let digest = try FileVerifier.computeSHA256(at: fileURL)
        // sha256("flowdown")
        XCTAssertEqual(digest.count, 64)

        let delivered1 = try FileVerifier.deliverFile(from: fileURL, toDirectory: tmpDir, fileName: "out.bin", overwrite: false)
        XCTAssertEqual(delivered1.lastPathComponent, "out.bin")

        // Create second file to verify conflict-safe renaming
        let fileURL2 = tmpDir.appendingPathComponent("hello2.txt")
        try "flowdown2".data(using: .utf8)!.write(to: fileURL2)
        let delivered2 = try FileVerifier.deliverFile(from: fileURL2, toDirectory: tmpDir, fileName: "out.bin", overwrite: false)
        XCTAssertEqual(delivered2.lastPathComponent, "out (1).bin")
    }

    func testRedactedLogSanitizesQueryAndToken() {
        let raw = "GET https://cdn.example.com/model.gguf?X-Amz-Signature=secret123&token=abc token:mysecret123"
        let clean = RedactedLog.sanitize(raw)
        XCTAssertFalse(clean.contains("secret123"))
        XCTAssertFalse(clean.contains("mysecret123"))
        XCTAssertTrue(clean.contains("?[REDACTED]"))
        XCTAssertTrue(clean.contains("token:[REDACTED]"))
    }

    func testHuggingFaceBlobToResolve() {
        let blob = URL(string: "https://huggingface.co/AtomicChat/Qwen4-35B-A3B-Uncensored-GGUF/blob/v6/Qwen4-00001-of-00002.gguf")!
        let resolved = HuggingFaceResolver.resolve(blob)
        XCTAssertEqual(
            resolved.downloadURL.absoluteString,
            "https://huggingface.co/AtomicChat/Qwen4-35B-A3B-Uncensored-GGUF/resolve/v6/Qwen4-00001-of-00002.gguf"
        )
        XCTAssertEqual(resolved.suggestedFileName, "Qwen4-00001-of-00002.gguf")
        XCTAssertEqual(resolved.repoID, "AtomicChat/Qwen4-35B-A3B-Uncensored-GGUF")
        XCTAssertEqual(resolved.revision, "v6")
    }

    func testJobStorePersistenceRoundTrip() async {
        let store = JobStore()
        let id = UUID()
        let job = DownloadJob(
            id: id,
            engine: .aria2,
            state: .paused,
            urlString: "https://example.com/test.gguf",
            sourceHost: "example.com",
            fileName: "test.gguf",
            category: .model,
            destinationDirectory: "/tmp",
            stagingPath: nil,
            engineTaskID: nil,
            attemptID: UUID(),
            completedBytes: 1024,
            totalBytes: 4096,
            speedBytesPerSec: 0,
            connections: 0,
            maxConnections: 4,
            bitfieldHex: "f0",
            expectedSHA256: nil,
            verifiedAt: nil,
            lastError: nil,
            createdAt: Date(),
            speedHistory: Array(repeating: 0, count: 60)
        )
        await store.save(job)
        let loaded = await store.loadAll()
        XCTAssertTrue(loaded.contains(where: { $0.id == id && $0.fileName == "test.gguf" }))
        await store.delete(id: id)
    }

    func testHuggingFaceURLParsingRepoTreeBlobResolve() {
        let repoURL = URL(string: "https://huggingface.co/Qwen/Qwen3-32B-GGUF")!
        let repoTarget = HuggingFaceHubClient.parseURL(repoURL)
        XCTAssertEqual(repoTarget?.repoID, "Qwen/Qwen3-32B-GGUF")
        XCTAssertEqual(repoTarget?.revision, "main")
        XCTAssertNil(repoTarget?.filePath)
        XCTAssertEqual(repoTarget?.kind, .repository)

        let treeURL = URL(string: "https://huggingface.co/Qwen/Qwen3-32B-GGUF/tree/v2/quantized")!
        let treeTarget = HuggingFaceHubClient.parseURL(treeURL)
        XCTAssertEqual(treeTarget?.repoID, "Qwen/Qwen3-32B-GGUF")
        XCTAssertEqual(treeTarget?.revision, "v2")
        XCTAssertEqual(treeTarget?.filePath, "quantized")
        XCTAssertEqual(treeTarget?.kind, .tree)

        let blobURL = URL(string: "https://huggingface.co/owner/model/blob/main/weights-00001-of-00002.safetensors")!
        let blobTarget = HuggingFaceHubClient.parseURL(blobURL)
        XCTAssertEqual(blobTarget?.repoID, "owner/model")
        XCTAssertEqual(blobTarget?.revision, "main")
        XCTAssertEqual(blobTarget?.filePath, "weights-00001-of-00002.safetensors")
        XCTAssertEqual(blobTarget?.kind, .blob)

        let resolveURL = URL(string: "https://huggingface.co/owner/model/resolve/0123456789abcdef0123456789abcdef01234567/model.gguf")!
        let resolveTarget = HuggingFaceHubClient.parseURL(resolveURL)
        XCTAssertEqual(resolveTarget?.repoID, "owner/model")
        XCTAssertEqual(resolveTarget?.revision, "0123456789abcdef0123456789abcdef01234567")
        XCTAssertEqual(resolveTarget?.filePath, "model.gguf")
        XCTAssertEqual(resolveTarget?.kind, .resolve)

        XCTAssertNil(HuggingFaceHubClient.parseURL(URL(string: "https://example.com/owner/model")!))
        XCTAssertNil(HuggingFaceHubClient.parseURL(URL(string: "https://huggingface.co/docs/hub")!))
    }

    func testHuggingFaceHubAPIDecodingCommitAndLFSTree() throws {
        let commitSHA = "a1b2c3d4e5f60718293a4b5c6d7e8f9012345678"
        let infoJSON = """
        {"id": "Qwen/Qwen3-32B-GGUF", "sha": "\(commitSHA)"}
        """.data(using: .utf8)!
        let decodedSHA = try HuggingFaceHubClient.decodeRepoCommit(from: infoJSON)
        XCTAssertEqual(decodedSHA, commitSHA)

        let badInfoJSON = #"{"id": "Qwen/Qwen3-32B-GGUF", "sha": "not-a-sha"}"#.data(using: .utf8)!
        XCTAssertThrowsError(try HuggingFaceHubClient.decodeRepoCommit(from: badInfoJSON))

        let sha256Hex = String(repeating: "ab", count: 32)
        let treeJSON = """
        [
            {"type": "directory", "path": "subdir"},
            {
                "type": "file",
                "path": "model-00001-of-00002.gguf",
                "size": 1000,
                "lfs": {"oid": "\(sha256Hex)", "size": 4294967296}
            },
            {
                "type": "file",
                "path": "README.md",
                "size": 2048
            }
        ]
        """.data(using: .utf8)!

        let files = try HuggingFaceHubClient.decodeTreeFiles(from: treeJSON, repoID: "Qwen/Qwen3-32B-GGUF", commitSHA: commitSHA)
        XCTAssertEqual(files.count, 2)
        // Model file sorted first
        XCTAssertEqual(files[0].path, "model-00001-of-00002.gguf")
        XCTAssertEqual(files[0].sizeBytes, 4_294_967_296)
        XCTAssertEqual(files[0].expectedSHA256, sha256Hex)
        XCTAssertTrue(files[0].isLFS)
        XCTAssertEqual(
            files[0].downloadURL.absoluteString,
            "https://huggingface.co/Qwen/Qwen3-32B-GGUF/resolve/\(commitSHA)/model-00001-of-00002.gguf"
        )

        XCTAssertEqual(files[1].path, "README.md")
        XCTAssertNil(files[1].expectedSHA256)
        XCTAssertFalse(files[1].isLFS)
    }

    func testRedactedLogSanitizesBearerAndHFToken() {
        let raw = "Authorization: Bearer hf_SuperSecretToken987654321 and raw hf_AnotherSecret123"
        let clean = RedactedLog.sanitize(raw)
        XCTAssertFalse(clean.contains("SuperSecretToken987654321"))
        XCTAssertFalse(clean.contains("AnotherSecret123"))
        XCTAssertTrue(clean.contains("Bearer [REDACTED]"))
        XCTAssertTrue(clean.contains("hf_[REDACTED]"))
    }

    func testShardGroupAggregationRequiresAllVerified() {
        let groupID = UUID()
        func makeShard(name: String, state: JobState, verifiedAt: Date?) -> DownloadJob {
            DownloadJob(
                id: UUID(),
                engine: .huggingFace,
                state: state,
                urlString: "https://huggingface.co/org/repo/resolve/abc/\(name)",
                sourceHost: "huggingface.co",
                fileName: name,
                category: .model,
                destinationDirectory: "/tmp",
                stagingPath: nil,
                engineTaskID: nil,
                attemptID: UUID(),
                completedBytes: 100,
                totalBytes: 100,
                speedBytesPerSec: 0,
                connections: 0,
                maxConnections: 8,
                bitfieldHex: nil,
                expectedSHA256: nil,
                verifiedAt: verifiedAt,
                lastError: nil,
                createdAt: Date(),
                speedHistory: Array(repeating: 0, count: 60),
                groupID: groupID,
                groupName: "org/repo @ a1b2c3d4",
                repoID: "org/repo",
                revisionCommit: "a1b2c3d4e5f60718293a4b5c6d7e8f9012345678"
            )
        }

        // 1 verified, 1 completed without verification -> NOT ready
        let partialJobs = [
            makeShard(name: "shard-1.gguf", state: .completed, verifiedAt: Date()),
            makeShard(name: "shard-2.gguf", state: .completed, verifiedAt: nil)
        ]
        let partialStatus = ShardGroupStatus.aggregate(for: groupID, in: partialJobs)
        XCTAssertEqual(partialStatus?.verifiedCount, 1)
        XCTAssertEqual(partialStatus?.totalCount, 2)
        XCTAssertEqual(partialStatus?.isFullyVerifiedReady, false)
        XCTAssertEqual(partialStatus?.summaryText, "1/2 已校验")

        // All shards completed AND verified -> Ready
        let readyJobs = [
            makeShard(name: "shard-1.gguf", state: .completed, verifiedAt: Date()),
            makeShard(name: "shard-2.gguf", state: .completed, verifiedAt: Date())
        ]
        let readyStatus = ShardGroupStatus.aggregate(for: groupID, in: readyJobs)
        XCTAssertEqual(readyStatus?.verifiedCount, 2)
        XCTAssertEqual(readyStatus?.isFullyVerifiedReady, true)
        XCTAssertEqual(readyStatus?.summaryText, "2/2 已校验 · 整组已校验可用")
    }

    func testLegacyDownloadJobJSONBackwardCompatibility() throws {
        // Simulates a P1 persisted DownloadJob JSON lacking P2 optional fields
        let legacyJSON = """
        {
            "id": "11111111-2222-3333-4444-555555555555",
            "engine": "aria2",
            "state": "paused",
            "urlString": "https://example.com/legacy.gguf",
            "sourceHost": "example.com",
            "fileName": "legacy.gguf",
            "category": "模型",
            "destinationDirectory": "/tmp",
            "attemptID": "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
            "completedBytes": 512,
            "totalBytes": 1024,
            "speedBytesPerSec": 0,
            "connections": 0,
            "maxConnections": 8,
            "createdAt": 0,
            "speedHistory": [0, 0]
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(DownloadJob.self, from: legacyJSON)
        XCTAssertEqual(decoded.fileName, "legacy.gguf")
        XCTAssertNil(decoded.groupID)
        XCTAssertNil(decoded.groupName)
        XCTAssertNil(decoded.repoID)
        XCTAssertNil(decoded.revisionCommit)
    }

    func testPresignedCDNResponseContentDispositionFilenameExtraction() {
        let presigned = URL(string: "https://us.aws.cdn.hf.co/abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789?response-content-disposition=inline%3B+filename%2A%3DUTF-8%27%27Qwen4-35B-00001-of-00002.gguf%3B+filename%3D%22fallback.gguf%22%3B&Expires=1799999999")!
        let resolved = HuggingFaceResolver.resolve(presigned)
        XCTAssertEqual(resolved.suggestedFileName, "Qwen4-35B-00001-of-00002.gguf")
        XCTAssertEqual(FileCategory.infer(from: resolved.suggestedFileName), .model)

        let simpleQuoted = URL(string: "https://cdn.example.com/blob/9999?response-content-disposition=attachment%3B+filename%3D%22llama-3.safetensors%22")!
        let resolvedQuoted = HuggingFaceResolver.resolve(simpleQuoted)
        XCTAssertEqual(resolvedQuoted.suggestedFileName, "llama-3.safetensors")
        XCTAssertEqual(FileCategory.infer(from: resolvedQuoted.suggestedFileName), .model)
    }

    func testSystemProxyConfigParsing() {
        let bothEnabled: [AnyHashable: Any] = [
            kCFNetworkProxiesHTTPEnable as String: 1,
            kCFNetworkProxiesHTTPProxy as String: "127.0.0.1",
            kCFNetworkProxiesHTTPPort as String: 7897,
            kCFNetworkProxiesHTTPSEnable as String: 1,
            kCFNetworkProxiesHTTPSProxy as String: "127.0.0.1",
            kCFNetworkProxiesHTTPSPort as String: 7897
        ]
        let parsedBoth = SystemProxyConfig.parse(settings: bothEnabled)
        XCTAssertEqual(parsedBoth.httpProxy, "http://127.0.0.1:7897")
        XCTAssertEqual(parsedBoth.httpsProxy, "http://127.0.0.1:7897")
        XCTAssertEqual(parsedBoth.summaryText, "http://127.0.0.1:7897")

        let disabled: [AnyHashable: Any] = [
            kCFNetworkProxiesHTTPEnable as String: 0,
            kCFNetworkProxiesHTTPProxy as String: "127.0.0.1",
            kCFNetworkProxiesHTTPPort as String: 7897,
            kCFNetworkProxiesHTTPSEnable as String: 0
        ]
        let parsedDisabled = SystemProxyConfig.parse(settings: disabled)
        XCTAssertNil(parsedDisabled.httpProxy)
        XCTAssertNil(parsedDisabled.httpsProxy)
        XCTAssertEqual(parsedDisabled.summaryText, "未启用（直连）")
    }

    func testDiskSpaceGuardSufficientAndInsufficientBoundaries() {
        let margin: Int64 = 100 * 1024 * 1024 // 100 MiB
        let required: Int64 = 500 * 1024 * 1024 // 500 MiB

        // Exactly required + margin -> sufficient
        let exact = DiskSpaceGuard.evaluate(requiredBytes: required, availableBytes: required + margin, safetyMarginBytes: margin)
        XCTAssertTrue(exact.isSufficient)
        XCTAssertEqual(exact.deficitBytes, 0)

        // 1 byte below required + margin -> insufficient
        let short = DiskSpaceGuard.evaluate(requiredBytes: required, availableBytes: required + margin - 1, safetyMarginBytes: margin)
        XCTAssertFalse(short.isSufficient)
        XCTAssertEqual(short.deficitBytes, 1)
        XCTAssertTrue(short.userMessage.contains("可用空间不足"))
    }

    func testDiskSpaceGuardRecognizesAria2ErrorCode9AndENOSPC() {
        XCTAssertTrue(DiskSpaceGuard.isDiskFullError(aria2ErrorCode: 9, errorMessage: nil))
        XCTAssertTrue(DiskSpaceGuard.isDiskFullError(aria2ErrorCode: 1, errorMessage: "Not enough disk space available"))
        XCTAssertTrue(DiskSpaceGuard.isDiskFullError(aria2ErrorCode: nil, errorMessage: "write failed: No space left on device (ENOSPC)"))
        XCTAssertFalse(DiskSpaceGuard.isDiskFullError(aria2ErrorCode: 22, errorMessage: "HTTP 403 Forbidden"))

        let posixENOSPC = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))
        XCTAssertTrue(DiskSpaceGuard.isDiskFullSystemError(posixENOSPC))
        let cocoaOutOfSpace = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)
        XCTAssertTrue(DiskSpaceGuard.isDiskFullSystemError(cocoaOutOfSpace))
    }

    func testFileVerifierComputeSHA256MultiChunkAndEmpty() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        // 1. Empty file
        let emptyURL = tmpDir.appendingPathComponent("empty.bin")
        try Data().write(to: emptyURL)
        let emptyExpected = SHA256.hash(data: Data()).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(try FileVerifier.computeSHA256(at: emptyURL), emptyExpected)

        // 2. 9 MiB file spanning 3 reads of the 4 MiB POSIX buffer (4 + 4 + 1 MiB)
        let nineMiB = 9 * 1024 * 1024
        var payload = Data(count: nineMiB)
        payload.withUnsafeMutableBytes { rawBuf in
            let ptr = rawBuf.bindMemory(to: UInt8.self)
            for i in 0..<nineMiB {
                ptr[i] = UInt8((i &* 31 &+ 17) & 0xFF)
            }
        }
        let multiURL = tmpDir.appendingPathComponent("nine-mib.bin")
        try payload.write(to: multiURL)

        let expectedDigest = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        let actualDigest = try FileVerifier.computeSHA256(at: multiURL)
        XCTAssertEqual(actualDigest, expectedDigest)
    }

    func testYtDlpArgumentsWithCookieConfigs() {
        let pageURL = URL(string: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")!
        let noProxy = SystemProxyConfig(httpProxy: nil, httpsProxy: nil)

        // .none -> no cookie flags
        let noneArgs = YtDlpExtractor.arguments(for: pageURL, proxy: noProxy, cookies: .none)
        XCTAssertFalse(noneArgs.contains("--cookies-from-browser"))
        XCTAssertFalse(noneArgs.contains("--cookies"))
        XCTAssertEqual(noneArgs.suffix(2), ["--", pageURL.absoluteString])

        // .browser(.chrome) -> --cookies-from-browser chrome
        let browserArgs = YtDlpExtractor.arguments(for: pageURL, proxy: noProxy, cookies: .browser(.chrome))
        XCTAssertEqual(browserArgs.firstIndex(of: "--cookies-from-browser").map { browserArgs[$0 + 1] }, "chrome")
        XCTAssertFalse(browserArgs.contains("--cookies"))
        XCTAssertEqual(browserArgs.suffix(2), ["--", pageURL.absoluteString])

        // .file("/tmp/yt-cookies.txt") -> --cookies /tmp/yt-cookies.txt
        let fileArgs = YtDlpExtractor.arguments(for: pageURL, proxy: noProxy, cookies: .file("  /tmp/yt-cookies.txt \n"))
        XCTAssertEqual(fileArgs.firstIndex(of: "--cookies").map { fileArgs[$0 + 1] }, "/tmp/yt-cookies.txt")
        XCTAssertFalse(fileArgs.contains("--cookies-from-browser"))
        XCTAssertEqual(fileArgs.suffix(2), ["--", pageURL.absoluteString])

        // .file with whitespace-only path -> omitted cleanly
        let emptyFileArgs = YtDlpExtractor.arguments(for: pageURL, proxy: noProxy, cookies: .file("   "))
        XCTAssertFalse(emptyFileArgs.contains("--cookies"))
        XCTAssertFalse(emptyFileArgs.contains("--cookies-from-browser"))

        // Config builder round-trip
        XCTAssertEqual(
            YouTubeCookieConfig.from(mode: .browser, browser: .safari, filePath: "/tmp/ignored.txt"),
            .browser(.safari)
        )
        XCTAssertEqual(
            YouTubeCookieConfig.from(mode: .file, browser: .chrome, filePath: "/tmp/c.txt"),
            .file("/tmp/c.txt")
        )
        XCTAssertEqual(
            YouTubeCookieConfig.from(mode: .none, browser: .chrome, filePath: "/tmp/c.txt"),
            .none
        )
    }

    func testYouTubeAuthRequiredErrorDetection() {
        XCTAssertTrue(YtDlpExtractor.isYouTubeAuthRequired(
            in: "ERROR: [youtube] abc: Sign in to confirm you're not a bot. Use --cookies-from-browser or --cookies for the authentication."
        ))
        XCTAssertTrue(YtDlpExtractor.isYouTubeAuthRequired(
            in: "Sign in to confirm you’re not a bot"
        ))
        XCTAssertTrue(YtDlpExtractor.isYouTubeAuthRequired(
            in: "Please pass --cookies-from-browser chrome"
        ))
        XCTAssertFalse(YtDlpExtractor.isYouTubeAuthRequired(
            in: "ERROR: [youtube] x: Video unavailable"
        ))
    }
}
