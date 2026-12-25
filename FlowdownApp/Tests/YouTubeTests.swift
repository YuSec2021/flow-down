import XCTest
import AppKit
@testable import Flowdown

final class YouTubeTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - Links

    func testRecognizesSupportedLinkFormsAsSameVideo() {
        let links = [
            "https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PL123&index=2",
            "https://youtu.be/dQw4w9WgXcQ?si=tracking",
            "https://youtube.com/shorts/dQw4w9WgXcQ?feature=share",
            "https://music.youtube.com/watch?v=dQw4w9WgXcQ&si=x",
            "  https://m.youtube.com/watch?app=desktop&v=dQw4w9WgXcQ\n"
        ]
        for link in links {
            XCTAssertEqual(YouTubeLink(link)?.pageURL.absoluteString, "https://www.youtube.com/watch?v=dQw4w9WgXcQ", link)
        }
    }

    func testRejectsNonVideoAndLookalikeLinks() {
        let links = [
            "https://www.youtube.com/",
            "https://www.youtube.com/playlist?list=PL123",
            "https://www.youtube.com/@channel",
            "https://www.youtube.com/watch?v=short",
            "https://youtube.com.evil.test/watch?v=dQw4w9WgXcQ",
            "https://notyoutube.com/watch?v=dQw4w9WgXcQ",
            "file:///watch?v=dQw4w9WgXcQ",
            "看看 https://youtu.be/dQw4w9WgXcQ",
            ""
        ]
        for link in links {
            XCTAssertNil(YouTubeLink(link), link)
        }
    }

    // MARK: - yt-dlp

    private let pageURL = URL(string: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")!

    private func format(_ id: String, _ fields: [String: Any]) -> [String: Any] {
        ["format_id": id, "url": "https://cdn.test/\(id)", "protocol": "https", "ext": "mp4"]
            .merging(fields) { _, new in new }
    }

    private func decode(_ formats: [[String: Any]], extra: [String: Any] = [:]) throws -> ResolvedMedia {
        let payload: [String: Any] = ["title": "AC/DC: Live", "duration": 61.4, "formats": formats]
        let data = try JSONSerialization.data(withJSONObject: payload.merging(extra) { _, new in new })
        return try YtDlpExtractor.decode(data, pageURL: pageURL)
    }

    func testDecodeBuildsQualityListAndPicksBestStreams() throws {
        let media = try decode([
            format("sb0", ["protocol": "mhtml", "ext": "mhtml", "vcodec": "none", "acodec": "none"]),
            format("96", ["protocol": "m3u8_native", "vcodec": "avc1", "acodec": "mp4a", "width": 1920, "height": 1080]),
            format("139", ["ext": "m4a", "vcodec": "none", "acodec": "mp4a.40.5", "tbr": 48, "filesize": 10]),
            format("140-0", ["ext": "m4a", "vcodec": "none", "acodec": "mp4a.40.2", "tbr": 129, "filesize": 20, "language_preference": -1]),
            format("140-1", ["ext": "m4a", "vcodec": "none", "acodec": "mp4a.40.2", "tbr": 128, "filesize": 21, "language_preference": 10]),
            format("251", ["ext": "webm", "vcodec": "none", "acodec": "opus", "tbr": 160]),
            format("18", ["vcodec": "avc1.42001E", "acodec": "mp4a.40.2", "width": 640, "height": 360, "format_note": "360p"]),
            format("134", ["vcodec": "avc1.4d401e", "acodec": "none", "width": 640, "height": 360, "format_note": "360p"]),
            format("303", ["ext": "webm", "vcodec": "vp9", "acodec": "none", "width": 1920, "height": 800, "fps": 60, "format_note": "1080p60", "tbr": 5000]),
            format("299", ["vcodec": "avc1.64002a", "acodec": "none", "width": 1920, "height": 800, "fps": 60, "format_note": "1080p60", "tbr": 4000, "filesize": 100,
                            "http_headers": ["User-Agent": "UA"]]),
            format("701", ["vcodec": "av01.0", "acodec": "none", "width": 3840, "height": 2160, "dynamic_range": "HDR10", "tbr": 20000]),
            format("401", ["vcodec": "av01.0", "acodec": "none", "width": 3840, "height": 2160, "dynamic_range": "SDR", "tbr": 12000])
        ])

        XCTAssertEqual(media.title, "AC/DC: Live")
        XCTAssertEqual(media.options.map(\.title), ["4K", "1080p 60fps", "360p", "仅音频"])
        XCTAssertEqual(media.options.map { $0.streams.map(\.formatID) }, [["401", "140-1"], ["299", "140-1"], ["18"], ["140-1"]])
        XCTAssertEqual(media.options[1].totalBytes, 121)
        XCTAssertNil(media.options[0].totalBytes, "未知大小不能当成 0")
        XCTAssertEqual(media.options[1].streams[0].httpHeaders, ["User-Agent": "UA"])

        XCTAssertEqual(NewDownloadSheet.defaultOption(in: media.options, canMerge: true)?.title, "1080p 60fps")
        XCTAssertEqual(NewDownloadSheet.defaultOption(in: media.options, canMerge: false)?.title, "360p")
    }

    func testDecodeRejectsLiveEmptyAndGarbage() {
        XCTAssertThrowsError(try decode([], extra: ["live_status": "is_live"])) {
            XCTAssertEqual($0 as? MediaExtractorError, .liveUnsupported)
        }
        XCTAssertThrowsError(try decode([])) {
            XCTAssertEqual($0 as? MediaExtractorError, .noDownloadableFormats)
        }
        XCTAssertThrowsError(try YtDlpExtractor.decode(Data("oops".utf8), pageURL: pageURL)) {
            XCTAssertEqual($0 as? MediaExtractorError, .invalidOutput)
        }
    }

    func testArgumentsPassProxyAndKeepURLLast() {
        let proxied = YtDlpExtractor.arguments(for: pageURL, proxy: SystemProxyConfig(httpProxy: nil, httpsProxy: "http://127.0.0.1:7897"))
        XCTAssertTrue(proxied.contains("--no-playlist"))
        XCTAssertEqual(proxied.firstIndex(of: "--proxy").map { proxied[$0 + 1] }, "http://127.0.0.1:7897")
        XCTAssertEqual(proxied.suffix(2), ["--", pageURL.absoluteString])
        XCTAssertFalse(YtDlpExtractor.arguments(for: pageURL, proxy: SystemProxyConfig(httpProxy: nil, httpsProxy: nil)).contains("--proxy"))
    }

    func testExtractorReportsToolFailure() async throws {
        let tool = try script("echo 'WARNING: noise' >&2; echo 'ERROR: [youtube] x: Video unavailable' >&2; exit 1")
        do {
            _ = try await YtDlpExtractor().resolve(pageURL, customToolPath: tool.path)
            XCTFail("expected failure")
        } catch {
            XCTAssertEqual(error as? MediaExtractorError, .extractionFailed("[youtube] x: Video unavailable"))
        }
    }

    // MARK: - Process runner

    func testProcessRunnerDrainsLargeOutputOnBothPipes() async throws {
        let tool = try script("head -c 3000000 /dev/zero; head -c 3000000 /dev/zero >&2; exit 3")
        let output = try await ProcessRunner.run(executable: tool, arguments: [])
        XCTAssertEqual(output.status, 3)
        XCTAssertEqual(output.stdout.count, 3_000_000)
        XCTAssertEqual(output.stderr.count, 3_000_000)
    }

    func testProcessRunnerStopsOnCancellationAndTimeout() async throws {
        let tool = try script("exec sleep 30")
        let started = ContinuousClock.now
        let task = Task { try await ProcessRunner.run(executable: tool, arguments: []) }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        do {
            _ = try await ProcessRunner.run(executable: tool, arguments: [], timeout: .milliseconds(200))
            XCTFail("expected timeout")
        } catch {
            XCTAssertTrue(error is ProcessRunnerError)
        }
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(10))
    }

    // MARK: - Helpers used by the pipeline

    func testAria2OptionsCarryHeadersAndDropInjectedLines() {
        let options = Aria2Engine.rpcOptions(for: TransferRequestOptions(
            httpHeaders: ["User-Agent": "UA", "Accept": "*/*", "X-Bad": "a\r\nHost: evil"],
            minSplitSizeMiB: 1
        ))
        XCTAssertEqual(options["user-agent"] as? String, "UA")
        XCTAssertEqual(options["header"] as? [String], ["Accept: */*"])
        XCTAssertEqual(options["min-split-size"] as? String, "1M")
        XCTAssertTrue(Aria2Engine.rpcOptions(for: .standard).isEmpty)
    }

    func testFileNameFromTitleKeepsWholeTitleWithinLimits() {
        XCTAssertEqual(FileVerifier.fileName(fromTitle: "AC/DC: Live", fileExtension: "mp4"), "AC_DC_ Live.mp4")
        XCTAssertEqual(FileVerifier.fileName(fromTitle: "../..", fileExtension: "mp4"), "_...mp4")
        XCTAssertEqual(FileVerifier.fileName(fromTitle: " ", fileExtension: "m4a"), "video.m4a")
        XCTAssertLessThan(FileVerifier.fileName(fromTitle: String(repeating: "视频", count: 200), fileExtension: "mp4").utf8.count, 210)
    }

    func testMediaJobProgressAndDiskRequirement() {
        var info = MediaJobInfo(components: [
            MediaComponent(formatID: "v", stagingFileName: "v", sizeBytes: 100, isComplete: true),
            MediaComponent(formatID: "a", stagingFileName: "a", sizeBytes: nil)
        ])
        XCTAssertEqual(info.completedBytes, 100)
        XCTAssertNil(info.totalBytes)
        info.components[1].sizeBytes = 10
        XCTAssertEqual(info.totalBytes, 110)
        XCTAssertEqual(info.requiredDiskBytes, 220)
    }

    @MainActor
    func testClipboardWatcherReportsEachCopyOnce() async {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("flowdown-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        func copy(_ text: String) {
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
        }
        copy("https://youtu.be/aaaaaaaaaaa")
        let watcher = ClipboardWatcher(pasteboard: pasteboard)
        var link = await watcher.newYouTubeLink()
        XCTAssertNil(link, "启动前复制的内容不应弹窗")

        copy("https://youtu.be/dQw4w9WgXcQ")
        link = await watcher.newYouTubeLink()
        XCTAssertEqual(link?.videoID, "dQw4w9WgXcQ")
        link = await watcher.newYouTubeLink()
        XCTAssertNil(link)

        copy("https://example.com/file.zip")
        link = await watcher.newYouTubeLink()
        XCTAssertNil(link)
    }

    // MARK: - End to end (stub yt-dlp, real aria2c + ffmpeg, local HTTP server)

    func testSeparateTracksAreDownloadedMergedAndCleanedUp() async throws {
        let env = try await makePipeline()
        defer { env.server.terminate() }

        let media = try await env.queue.resolveMedia(XCTUnwrap(YouTubeLink("https://youtu.be/dQw4w9WgXcQ")))
        let option = try XCTUnwrap(media.options.first { $0.requiresMerge })
        let job = try await env.queue.addMediaDownload(
            media: media, option: option, destinationDirectory: env.destination.path, maxConnections: 4
        )
        let finished = try await env.waitFor(job.id) { $0.state == .completed || $0.state == .failed }
        XCTAssertEqual(finished.state, .completed, finished.lastError ?? "")
        XCTAssertEqual(finished.fileName, "Test_ clip.mp4")
        XCTAssertNotNil(finished.verifiedAt)
        XCTAssertEqual(finished.completedBytes, finished.totalBytes)

        let file = env.destination.appendingPathComponent(finished.fileName)
        let kinds = try await trackKinds(of: file)
        XCTAssertEqual(kinds, ["audio", "video"])
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: env.destination.appendingPathComponent(".flowdown-staging").path)
        XCTAssertEqual(leftovers, [])
        XCTAssertEqual(try env.resolveCount(), 1, "新解析的直链应直接使用")
        await env.queue.shutdown()
    }

    func testResumeAfterFailureResolvesAgainAndKeepsFinishedTrack() async throws {
        let env = try await makePipeline()
        defer { env.server.terminate() }

        let media = try await env.queue.resolveMedia(XCTUnwrap(YouTubeLink("https://youtu.be/dQw4w9WgXcQ")))
        var option = try XCTUnwrap(media.options.first { $0.requiresMerge })
        // An expired signed URL for the audio track only
        let audio = option.streams[1]
        option = MediaOption(
            id: option.id, title: option.title, detail: option.detail, videoQuality: option.videoQuality,
            fileExtension: option.fileExtension,
            streams: [option.streams[0], MediaStream(
                formatID: audio.formatID, url: audio.url.deletingLastPathComponent().appendingPathComponent("expired"),
                fileExtension: audio.fileExtension, sizeBytes: audio.sizeBytes, httpHeaders: [:]
            )]
        )
        let job = try await env.queue.addMediaDownload(
            media: media, option: option, destinationDirectory: env.destination.path, maxConnections: 4
        )
        let failed = try await env.waitFor(job.id) { $0.state == .completed || $0.state == .failed }
        XCTAssertEqual(failed.state, .failed)
        XCTAssertEqual(failed.media?.components.map(\.isComplete), [true, false])
        XCTAssertFalse(FileManager.default.fileExists(atPath: env.destination.appendingPathComponent(failed.fileName).path))

        await env.queue.togglePause(jobID: job.id)
        let finished = try await env.waitFor(job.id) { $0.state == .completed || $0.state == .failed }
        XCTAssertEqual(finished.state, .completed, finished.lastError ?? "")
        XCTAssertEqual(try env.resolveCount(), 2)
        XCTAssertEqual(try env.requestCount(for: "/video.mp4"), 1, "已完成的视频轨不应重复下载")
        await env.queue.shutdown()
    }

    private struct Pipeline {
        let queue: QueueActor
        let latest: LatestJobs
        let destination: URL
        let server: Process
        let resolveLog: URL
        let serverLog: URL

        func waitFor(_ id: UUID, until done: (DownloadJob) -> Bool) async throws -> DownloadJob {
            for _ in 0..<300 {
                if let job = await latest.jobs.first(where: { $0.id == id }), done(job) { return job }
                try await Task.sleep(for: .milliseconds(100))
            }
            throw NSError(domain: "YouTubeTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "等待任务超时"])
        }

        func resolveCount() throws -> Int {
            try String(contentsOf: resolveLog, encoding: .utf8).split(separator: "\n").count
        }

        func requestCount(for path: String) throws -> Int {
            try String(contentsOf: serverLog, encoding: .utf8).components(separatedBy: "GET \(path) ").count - 1
        }
    }

    private actor LatestJobs {
        var jobs: [DownloadJob] = []
        func update(_ jobs: [DownloadJob]) { self.jobs = jobs }
    }

    private func makePipeline() async throws -> Pipeline {
        guard let ffmpeg = ExternalTool.ffmpeg.locate() else { throw XCTSkip("需要 ffmpeg") }
        let engine = Aria2Engine()
        guard await engine.resolvedBinaryURL() != nil else { throw XCTSkip("需要 aria2c") }

        let www = directory.appendingPathComponent("www", isDirectory: true)
        let destination = directory.appendingPathComponent("out", isDirectory: true)
        for dir in [www, destination] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        for args in [
            ["-f", "lavfi", "-i", "testsrc=d=1:s=320x240", "-pix_fmt", "yuv420p", www.appendingPathComponent("video.mp4").path],
            ["-f", "lavfi", "-i", "sine=d=1", "-c:a", "aac", www.appendingPathComponent("audio.m4a").path]
        ] {
            let result = try await ProcessRunner.run(executable: ffmpeg, arguments: ["-nostdin", "-v", "error"] + args)
            XCTAssertEqual(result.status, 0, result.stderrText)
        }

        let serverLog = directory.appendingPathComponent("server.log")
        FileManager.default.createFile(atPath: serverLog.path, contents: nil)
        let portFile = directory.appendingPathComponent("port")
        let server = Process()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        server.currentDirectoryURL = www
        server.arguments = ["-c", """
        import http.server, sys
        s = http.server.ThreadingHTTPServer(('127.0.0.1', 0), http.server.SimpleHTTPRequestHandler)
        open(sys.argv[1], 'w').write(str(s.server_port) + '\\n')
        s.serve_forever()
        """, portFile.path]
        server.standardOutput = FileHandle.nullDevice
        server.standardError = try FileHandle(forWritingTo: serverLog)
        try server.run()
        var port: Int?
        for _ in 0..<100 where port == nil {
            try await Task.sleep(for: .milliseconds(50))
            let text = (try? String(contentsOf: portFile, encoding: .utf8)) ?? ""
            if text.hasSuffix("\n") { port = Int(text.dropLast()) }
        }
        let base = "http://127.0.0.1:\(try XCTUnwrap(port))"

        let json = directory.appendingPathComponent("media.json")
        try JSONSerialization.data(withJSONObject: [
            "title": "Test: clip", "duration": 1,
            "formats": [
                ["format_id": "137", "url": "\(base)/video.mp4", "protocol": "http", "ext": "mp4",
                 "vcodec": "avc1", "acodec": "none", "width": 1920, "height": 1080],
                ["format_id": "140", "url": "\(base)/audio.m4a", "protocol": "http", "ext": "m4a",
                 "vcodec": "none", "acodec": "mp4a.40.2"]
            ]
        ] as [String: Any]).write(to: json)
        let resolveLog = directory.appendingPathComponent("resolve.log")
        let tool = try script("echo \"$@\" >> '\(resolveLog.path)'; cat '\(json.path)'")

        let queue = QueueActor(
            store: JobStore(directory: directory.appendingPathComponent("db", isDirectory: true)),
            engine: engine
        )
        let latest = LatestJobs()
        await queue.setSnapshotHandler { jobs, _ in await latest.update(jobs) }
        await queue.updateSettings(globalSpeedLimitMBps: 0, customAria2Path: nil, customYtDlpPath: tool.path)
        await queue.bootstrap()
        return Pipeline(
            queue: queue, latest: latest, destination: destination,
            server: server, resolveLog: resolveLog, serverLog: serverLog
        )
    }

    private func trackKinds(of file: URL) async throws -> [String] {
        let ffmpeg = try XCTUnwrap(ExternalTool.ffmpeg.locate())
        let info = try await ProcessRunner.run(executable: ffmpeg, arguments: ["-nostdin", "-i", file.path]).stderrText
        return [("audio", "Audio:"), ("video", "Video:")].filter { info.contains($0.1) }.map(\.0)
    }

    private func script(_ body: String) throws -> URL {
        let url = directory.appendingPathComponent("tool-\(UUID().uuidString)")
        try "#!/bin/sh\n\(body)\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }
}
