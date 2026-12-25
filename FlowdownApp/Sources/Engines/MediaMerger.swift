import Foundation

enum MediaMergerError: LocalizedError {
    case toolNotFound
    case mergeFailed(String)

    var errorDescription: String? {
        switch self {
        case .toolNotFound:
            return "未检测到 ffmpeg，无法合并音画。请在终端运行 brew install ffmpeg 后点击继续，已下载内容会保留。"
        case .mergeFailed(let reason):
            return "音画合并失败：\(reason)"
        }
    }
}

/// Losslessly muxes separately downloaded video and audio tracks with the local ffmpeg.
enum MediaMerger {
    static var isAvailable: Bool { ExternalTool.ffmpeg.locate() != nil }

    static func arguments(video: URL, audio: URL, output: URL) -> [String] {
        [
            "-nostdin", "-y", "-v", "error",
            "-i", video.path,
            "-i", audio.path,
            "-map", "0:v:0", "-map", "1:a:0",
            "-c", "copy",
            "-movflags", "+faststart",
            "-f", "mp4", output.path
        ]
    }

    static func merge(video: URL, audio: URL, output: URL) async throws {
        guard let ffmpeg = ExternalTool.ffmpeg.locate() else { throw MediaMergerError.toolNotFound }
        do {
            let result = try await ProcessRunner.run(
                executable: ffmpeg,
                arguments: arguments(video: video, audio: audio, output: output)
            )
            guard result.status == 0 else {
                let reason = result.stderrText.trimmingCharacters(in: .whitespacesAndNewlines).suffix(300)
                throw MediaMergerError.mergeFailed(RedactedLog.sanitize(String(reason)))
            }
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
    }
}
