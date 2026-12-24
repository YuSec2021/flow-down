import Foundation

enum JobState: String, Codable, Sendable {
    case queued
    case probing
    case downloading
    case paused
    case retrying
    case merging
    case verifying
    case completed
    case diskFull
    case failed
    case cancelled

    var displayLabel: String {
        switch self {
        case .queued: return "排队中"
        case .probing: return "探测中"
        case .downloading: return "下载中"
        case .paused: return "已暂停"
        case .retrying: return "等待重试"
        case .merging: return "合并音画中"
        case .verifying: return "校验中"
        case .completed: return "已完成"
        case .diskFull: return "磁盘空间不足"
        case .failed: return "失败"
        case .cancelled: return "已取消"
        }
    }

    var isActive: Bool {
        self == .queued || self == .probing || self == .downloading || self == .merging || self == .verifying || self == .retrying
    }
}

enum FileCategory: String, Codable, CaseIterable, Sendable {
    case model = "模型"
    case app = "应用"
    case video = "视频"
    case archive = "压缩包"
    case other = "其他"

    var iconName: String {
        switch self {
        case .model: return "cube.fill"
        case .app: return "opticaldisc.fill"
        case .video: return "film.fill"
        case .archive: return "archivebox.fill"
        case .other: return "doc.fill"
        }
    }

    static func infer(from filename: String) -> FileCategory {
        let ext = (filename as NSString).pathExtension.lowercased()
        switch ext {
        case "gguf", "safetensors", "bin", "pt", "pth", "onnx", "mlx":
            return .model
        case "dmg", "pkg", "app", "ipa":
            return .app
        case "mov", "mp4", "mkv", "avi", "webm":
            return .video
        case "zip", "tar", "gz", "tgz", "7z", "rar", "xz", "bz2":
            return .archive
        default:
            return .other
        }
    }
}

enum EngineKind: String, Codable, Sendable {
    case aria2
    case huggingFace
}

enum SidebarFilter: Hashable, Sendable {
    case all
    case downloading
    case paused
    case completed
    case category(FileCategory)

    var title: String {
        switch self {
        case .all: return "全部下载"
        case .downloading: return "下载中"
        case .paused: return "已暂停"
        case .completed: return "已完成"
        case .category(let cat): return cat.rawValue
        }
    }
}

/// One separately downloaded track of a media job.
struct MediaComponent: Codable, Sendable, Equatable {
    let formatID: String
    let stagingFileName: String
    var sizeBytes: Int64?
    var isComplete: Bool = false
}

/// Tracks a media job downloads in order, merged into the final file when there is more than one.
/// Direct URLs are deliberately absent: they are signed, expire, and are re-resolved from `urlString`.
struct MediaJobInfo: Codable, Sendable, Equatable {
    var components: [MediaComponent]

    var requiresMerge: Bool { components.count > 1 }

    var completedBytes: Int64 {
        components.filter(\.isComplete).reduce(0) { $0 + ($1.sizeBytes ?? 0) }
    }

    var totalBytes: Int64? {
        let sizes = components.compactMap(\.sizeBytes)
        return sizes.count == components.count ? sizes.reduce(0, +) : nil
    }

    /// Merging writes a full second copy before the downloaded tracks can be deleted.
    var requiredDiskBytes: Int64? {
        totalBytes.map { requiresMerge ? $0 * 2 : $0 }
    }
}

struct DownloadJob: Identifiable, Codable, Sendable {
    let id: UUID
    var engine: EngineKind
    var state: JobState
    var urlString: String
    var sourceHost: String
    var fileName: String
    var category: FileCategory
    var destinationDirectory: String
    var stagingPath: String?
    var engineTaskID: String?
    var attemptID: UUID
    var completedBytes: Int64
    var totalBytes: Int64?
    var speedBytesPerSec: Double
    var connections: Int
    var maxConnections: Int
    var bitfieldHex: String?
    var expectedSHA256: String?
    var verifiedAt: Date?
    var lastError: String?
    var createdAt: Date
    var speedHistory: [Double] // 60 samples in MB/s
    var groupID: UUID? = nil
    var groupName: String? = nil
    var repoID: String? = nil
    var revisionCommit: String? = nil
    var media: MediaJobInfo? = nil

    var progress: Double {
        guard let total = totalBytes, total > 0 else { return 0 }
        return min(1.0, max(0.0, Double(completedBytes) / Double(total)))
    }

    var etaSeconds: Double? {
        guard state == .downloading,
              speedBytesPerSec > 1024,
              let total = totalBytes,
              total > completedBytes else { return nil }
        return Double(total - completedBytes) / speedBytesPerSec
    }

    var fileExtensionBadge: String {
        let ext = (fileName as NSString).pathExtension.uppercased()
        if ext.isEmpty { return "FILE" }
        return String(ext.prefix(4))
    }

    /// Middle-truncated display name preserving shard index and extension
    var displayName: String {
        if fileName.count <= 42 { return fileName }
        let prefix = fileName.prefix(18)
        let suffix = fileName.suffix(21)
        return "\(prefix)…\(suffix)"
    }
}

struct ShardGroupStatus: Sendable, Equatable {
    let groupID: UUID
    let groupName: String
    let totalCount: Int
    let completedCount: Int
    let verifiedCount: Int
    let failedCount: Int
    let activeCount: Int

    /// Only true when every shard in the group is `.completed` AND has `verifiedAt != nil`.
    var isFullyVerifiedReady: Bool {
        totalCount > 0 && completedCount == totalCount && verifiedCount == totalCount
    }

    var summaryText: String {
        if isFullyVerifiedReady {
            return "\(verifiedCount)/\(totalCount) 已校验 · 整组已校验可用"
        }
        return "\(verifiedCount)/\(totalCount) 已校验"
    }

    static func aggregate(for groupID: UUID, in jobs: [DownloadJob]) -> ShardGroupStatus? {
        let members = jobs.filter { $0.groupID == groupID }
        guard let first = members.first else { return nil }
        let completed = members.filter { $0.state == .completed }.count
        let verified = members.filter { $0.state == .completed && $0.verifiedAt != nil }.count
        let failed = members.filter { $0.state == .failed }.count
        let active = members.filter { $0.state.isActive }.count
        return ShardGroupStatus(
            groupID: groupID,
            groupName: first.groupName ?? first.repoID ?? "分片组",
            totalCount: members.count,
            completedCount: completed,
            verifiedCount: verified,
            failedCount: failed,
            activeCount: active
        )
    }
}

struct EngineCapabilities: Sendable {
    let supportsActiveSegmentRanges: Bool
    let supportsGlobalSpeedLimit: Bool
    let supportsPerTaskConcurrency: Bool
}

struct TransferEvent: Sendable {
    let jobID: UUID
    let attemptID: UUID
    let timestamp: Date
    let state: JobState?
    let completedBytes: Int64
    let totalBytes: Int64?
    let speedBytesPerSec: Double
    let connections: Int
    let bitfieldHex: String?
    let engineTaskID: String?
    let stagingPath: String?
    let error: String?
}

enum ByteFormatting {
    static func formatBytes(_ bytes: Int64) -> String {
        let mb = Double(bytes) / 1_000_000.0
        if mb >= 1000.0 {
            return String(format: "%.2f GB", mb / 1000.0)
        } else if mb >= 1.0 {
            return String(format: "%.1f MB", mb)
        } else {
            let kb = Double(bytes) / 1000.0
            return String(format: "%.0f KB", max(0, kb))
        }
    }

    static func formatSpeed(_ bytesPerSec: Double) -> String {
        let mb = bytesPerSec / 1_000_000.0
        if mb >= 1000.0 {
            return String(format: "%.2f GB/s", mb / 1000.0)
        }
        return String(format: "%.1f MB/s", mb)
    }

    static func formatETA(_ seconds: Double) -> String {
        if seconds >= 3600 {
            let h = Int(seconds) / 3600
            let m = (Int(seconds) % 3600) / 60
            return "\(h) 小时 \(m) 分"
        } else if seconds >= 60 {
            let m = Int(seconds) / 60
            let s = Int(seconds) % 60
            return "\(m) 分 \(s) 秒"
        } else {
            return "\(max(1, Int(ceil(seconds)))) 秒"
        }
    }
}
