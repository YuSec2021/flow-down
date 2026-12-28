import Foundation

/// One directly downloadable stream reported by yt-dlp.
struct MediaStream: Sendable, Equatable {
    let formatID: String
    let url: URL
    let fileExtension: String
    let sizeBytes: Int64?
    let httpHeaders: [String: String]
}

/// A user-selectable quality: one stream to download as is, or a video + audio pair to merge.
struct MediaOption: Sendable, Equatable, Identifiable {
    let id: String
    let title: String
    let detail: String
    /// Nominal vertical resolution; nil for audio only.
    let videoQuality: Int?
    let fileExtension: String
    let streams: [MediaStream]

    var requiresMerge: Bool { streams.count > 1 }

    var totalBytes: Int64? {
        let sizes = streams.compactMap(\.sizeBytes)
        return sizes.count == streams.count ? sizes.reduce(0, +) : nil
    }
}

struct ResolvedMedia: Sendable, Equatable {
    let pageURL: URL
    let title: String
    let durationSeconds: Double?
    let options: [MediaOption]
    /// Every direct stream, so an interrupted job can find its exact format again.
    let streams: [MediaStream]
}

enum YouTubeCookieMode: String, CaseIterable, Identifiable, Sendable {
    case none
    case browser
    case file

    var id: String { rawValue }

    var displayTitle: String {
        switch self {
        case .none: return "不使用"
        case .browser: return "从浏览器读取"
        case .file: return "Cookies 文件"
        }
    }
}

enum YouTubeCookieBrowser: String, CaseIterable, Identifiable, Sendable {
    case chrome
    case safari
    case edge
    case firefox
    case brave
    case chromium

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .chrome: return "Google Chrome"
        case .safari: return "Safari"
        case .edge: return "Microsoft Edge"
        case .firefox: return "Firefox"
        case .brave: return "Brave"
        case .chromium: return "Chromium"
        }
    }
}

enum YouTubeCookieConfig: Sendable, Equatable {
    case none
    case browser(YouTubeCookieBrowser)
    case file(String)

    static func from(mode: YouTubeCookieMode, browser: YouTubeCookieBrowser, filePath: String) -> YouTubeCookieConfig {
        switch mode {
        case .none: return .none
        case .browser: return .browser(browser)
        case .file: return .file(filePath)
        }
    }
}

enum MediaExtractorError: LocalizedError, Equatable {
    case toolNotFound
    case authenticationRequired(String)
    case extractionFailed(String)
    case invalidOutput
    case liveUnsupported
    case noDownloadableFormats
    case formatUnavailable

    var errorDescription: String? {
        switch self {
        case .toolNotFound:
            return "未检测到 yt-dlp。请在终端运行 brew install yt-dlp，或在设置中指定其路径。"
        case .authenticationRequired:
            return "YouTube 要求登录验证，请在「设置 → YouTube 解析」中选择已登录的浏览器或导入 cookies.txt 后重试。"
        case .extractionFailed(let reason):
            return "视频解析失败：\(reason)"
        case .invalidOutput:
            return "yt-dlp 返回了无法解析的结果，请升级 yt-dlp 后重试。"
        case .liveUnsupported:
            return "暂不支持正在直播或尚未开始的视频。"
        case .noDownloadableFormats:
            return "没有可直接下载的清晰度，请升级 yt-dlp 后重试。"
        case .formatUnavailable:
            return "原先选择的清晰度已不可用，请删除该任务后重新新建下载。"
        }
    }
}

protocol MediaExtracting: Sendable {
    func resolve(_ pageURL: URL, customToolPath: String?, cookies: YouTubeCookieConfig) async throws -> ResolvedMedia
}

extension MediaExtracting {
    func resolve(_ pageURL: URL, customToolPath: String?) async throws -> ResolvedMedia {
        try await resolve(pageURL, customToolPath: customToolPath, cookies: .none)
    }
}

/// Delegates signature handling and format discovery to yt-dlp.
struct YtDlpExtractor: MediaExtracting {
    func resolve(
        _ pageURL: URL,
        customToolPath: String?,
        cookies: YouTubeCookieConfig = .none
    ) async throws -> ResolvedMedia {
        guard let tool = ExternalTool.ytDlp.locate(customPath: customToolPath) else {
            throw MediaExtractorError.toolNotFound
        }
        let output = try await ProcessRunner.run(
            executable: tool,
            arguments: Self.arguments(for: pageURL, proxy: SystemProxyConfig.current(), cookies: cookies),
            timeout: .seconds(120)
        )
        guard output.status == 0 else {
            let reason = Self.failureReason(from: output.stderrText)
            if Self.isYouTubeAuthRequired(in: output.stderrText) || Self.isYouTubeAuthRequired(in: reason) {
                throw MediaExtractorError.authenticationRequired(reason)
            }
            throw MediaExtractorError.extractionFailed(reason)
        }
        return try Self.decode(output.stdout, pageURL: pageURL)
    }

    static func arguments(
        for pageURL: URL,
        proxy: SystemProxyConfig,
        cookies: YouTubeCookieConfig = .none
    ) -> [String] {
        var args = [
            "--ignore-config",
            "--dump-single-json",
            "--no-playlist",
            "--no-progress",
            "--socket-timeout", "20"
        ]
        switch cookies {
        case .none:
            break
        case .browser(let browser):
            args += ["--cookies-from-browser", browser.rawValue]
        case .file(let rawPath):
            let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let expanded = (trimmed as NSString).expandingTildeInPath
                args += ["--cookies", expanded]
            }
        }
        if let proxyURL = proxy.httpsProxy ?? proxy.httpProxy {
            args += ["--proxy", proxyURL]
        }
        return args + ["--", pageURL.absoluteString]
    }

    static func isYouTubeAuthRequired(in message: String) -> Bool {
        let lower = message.lowercased()
        return lower.contains("sign in to confirm you're not a bot")
            || lower.contains("sign in to confirm you’re not a bot")
            || lower.contains("not a bot")
            || lower.contains("--cookies-from-browser")
            || lower.contains("--cookies for the authentication")
    }

    static func failureReason(from stderr: String) -> String {
        let lines = stderr.split(whereSeparator: \.isNewline).map(String.init)
        let line = lines.last { $0.hasPrefix("ERROR:") }?.dropFirst("ERROR:".count).description
            ?? lines.last
            ?? "yt-dlp 异常退出"
        return String(RedactedLog.sanitize(line).trimmingCharacters(in: .whitespaces).prefix(300))
    }

    // MARK: - JSON decoding

    private struct Payload: Decodable {
        let title: String?
        let duration: Double?
        let live_status: String?
        let formats: [Format]?
    }

    private struct Format: Decodable {
        let format_id: String
        let url: String?
        let ext: String?
        let `protocol`: String?
        let vcodec: String?
        let acodec: String?
        let width: Int?
        let height: Int?
        let fps: Double?
        let tbr: Double?
        let format_note: String?
        let dynamic_range: String?
        let language_preference: Int?
        let filesize: Int64?
        let filesize_approx: Double?
        let http_headers: [String: String]?

        var hasVideo: Bool { vcodec.map { $0 != "none" } ?? false }
        var hasAudio: Bool { acodec.map { $0 != "none" } ?? false }
        var isDRC: Bool { format_id.hasSuffix("-drc") }
        var isHDR: Bool { dynamic_range.map { $0 != "SDR" } ?? false }

        /// Nominal quality such as 1080, taken from the note because wide videos have fewer actual lines.
        var quality: Int? {
            if let note = format_note, let p = note.firstIndex(of: "p"), let value = Int(note[..<p]) {
                return value
            }
            guard let width, let height else { return height }
            return min(width, height)
        }

        /// Lower is better: H.264 plays everywhere, then AV1, then VP9.
        var codecRank: Int {
            guard let vcodec else { return 3 }
            if vcodec.hasPrefix("avc") { return 0 }
            if vcodec.hasPrefix("av01") { return 1 }
            return vcodec.hasPrefix("vp") ? 2 : 3
        }

        var codecName: String {
            switch codecRank {
            case 0: return "H.264"
            case 1: return "AV1"
            case 2: return "VP9"
            default: return vcodec ?? "未知编码"
            }
        }

        /// Only plain HTTP(S) files can be handed to aria2c; HLS manifests and storyboards cannot.
        var stream: MediaStream? {
            guard self.protocol == "https" || self.protocol == "http",
                  let url = url.flatMap(URL.init(string:)) else { return nil }
            return MediaStream(
                formatID: format_id,
                url: url,
                fileExtension: ext ?? "mp4",
                sizeBytes: filesize,
                httpHeaders: http_headers ?? [:]
            )
        }
    }

    static func decode(_ data: Data, pageURL: URL) throws -> ResolvedMedia {
        guard let payload = try? JSONDecoder().decode(Payload.self, from: data) else {
            throw MediaExtractorError.invalidOutput
        }
        if let live = payload.live_status, live == "is_live" || live == "is_upcoming" {
            throw MediaExtractorError.liveUnsupported
        }

        let formats = (payload.formats ?? []).filter { $0.stream != nil }
        // Prefer the original language track, then the untouched mix, then bitrate.
        let audio = formats
            .filter { $0.hasAudio && !$0.hasVideo && $0.ext == "m4a" }
            .max { audioRank($0) < audioRank($1) }

        var options: [MediaOption] = []
        let byQuality = Dictionary(grouping: formats.filter { $0.hasVideo && $0.quality != nil }) { $0.quality! }
        for quality in byQuality.keys.sorted(by: >) {
            let candidates = byQuality[quality]!
            if let option = videoOption(quality: quality, candidates: candidates, audio: audio) {
                options.append(option)
            }
        }
        if let audio, let stream = audio.stream {
            options.append(MediaOption(
                id: "audio",
                title: "仅音频",
                detail: "M4A",
                videoQuality: nil,
                fileExtension: "m4a",
                streams: [stream]
            ))
        }
        guard !options.isEmpty else { throw MediaExtractorError.noDownloadableFormats }

        let title = payload.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return ResolvedMedia(
            pageURL: pageURL,
            title: title.isEmpty ? "YouTube 视频" : title,
            durationSeconds: payload.duration,
            options: options,
            streams: formats.compactMap(\.stream)
        )
    }

    private static func audioRank(_ format: Format) -> (Int, Int, Double) {
        (format.language_preference ?? -1, format.isDRC ? 0 : 1, format.tbr ?? 0)
    }

    private static func videoOption(quality: Int, candidates: [Format], audio: Format?) -> MediaOption? {
        func best(_ formats: [Format]) -> Format? {
            formats.min { a, b in
                if a.isHDR != b.isHDR { return !a.isHDR }
                if a.codecRank != b.codecRank { return a.codecRank < b.codecRank }
                return (a.tbr ?? 0) > (b.tbr ?? 0)
            }
        }

        // A single muxed file needs no merge step, so it wins when offered at the same quality.
        let muxed = best(candidates.filter { $0.hasAudio && $0.ext == "mp4" })
        let chosen: Format
        let streams: [MediaStream]
        if let muxed, let stream = muxed.stream {
            chosen = muxed
            streams = [stream]
        } else if let video = best(candidates.filter { !$0.hasAudio }), let videoStream = video.stream,
                  let audioStream = audio?.stream {
            chosen = video
            streams = [videoStream, audioStream]
        } else {
            return nil
        }

        let fps = chosen.fps.map { Int($0.rounded()) } ?? 0
        let name: String
        switch quality {
        case 4320: name = "8K"
        case 2160: name = "4K"
        case 1440: name = "2K"
        default: name = "\(quality)p"
        }
        return MediaOption(
            id: "video-\(quality)",
            title: fps > 30 ? "\(name) \(fps)fps" : name,
            detail: "MP4 · \(chosen.codecName)\(chosen.isHDR ? " · HDR" : "")",
            videoQuality: quality,
            fileExtension: "mp4",
            streams: streams
        )
    }
}
