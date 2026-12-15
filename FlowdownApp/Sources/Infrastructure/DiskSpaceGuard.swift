import Foundation

struct DiskSpaceCheckResult: Sendable, Equatable {
    let availableBytes: Int64
    let requiredBytes: Int64
    let safetyMarginBytes: Int64

    var isSufficient: Bool {
        availableBytes >= requiredBytes + safetyMarginBytes
    }

    var deficitBytes: Int64 {
        max(0, (requiredBytes + safetyMarginBytes) - availableBytes)
    }

    var userMessage: String {
        let needed = ByteFormatting.formatBytes(requiredBytes + safetyMarginBytes)
        let available = ByteFormatting.formatBytes(availableBytes)
        return "目标磁盘可用空间不足（需要 \(needed)，当前仅剩 \(available)），已保留断点文件，清理空间后可点击继续。"
    }
}

/// Checks destination volume capacity and classifies ENOSPC / aria2 disk-full errors.
enum DiskSpaceGuard {
    static let defaultSafetyMarginBytes: Int64 = 100 * 1024 * 1024 // 100 MiB

    static func availableBytes(forDirectory directory: URL) -> Int64? {
        var probeURL = directory
        let fm = FileManager.default
        while !fm.fileExists(atPath: probeURL.path) {
            let parent = probeURL.deletingLastPathComponent()
            if parent.path == probeURL.path { break }
            probeURL = parent
        }

        let keys: Set<URLResourceKey> = [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ]
        guard let values = try? probeURL.resourceValues(forKeys: keys) else {
            return nil
        }
        if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 {
            return important
        }
        if let regular = values.volumeAvailableCapacity {
            return Int64(regular)
        }
        return nil
    }

    static func evaluate(
        requiredBytes: Int64,
        availableBytes: Int64,
        safetyMarginBytes: Int64 = defaultSafetyMarginBytes
    ) -> DiskSpaceCheckResult {
        DiskSpaceCheckResult(
            availableBytes: max(0, availableBytes),
            requiredBytes: max(0, requiredBytes),
            safetyMarginBytes: max(0, safetyMarginBytes)
        )
    }

    static func check(
        directory: URL,
        totalBytes: Int64?,
        completedBytes: Int64 = 0,
        safetyMarginBytes: Int64 = defaultSafetyMarginBytes
    ) -> DiskSpaceCheckResult? {
        guard let totalBytes, totalBytes > 0,
              let available = availableBytes(forDirectory: directory) else {
            return nil
        }
        let remaining = max(0, totalBytes - max(0, completedBytes))
        return evaluate(requiredBytes: remaining, availableBytes: available, safetyMarginBytes: safetyMarginBytes)
    }

    /// Recognizes aria2 errorCode 9 (Not enough disk space available) or ENOSPC error messages.
    static func isDiskFullError(aria2ErrorCode: Int?, errorMessage: String?) -> Bool {
        if aria2ErrorCode == 9 {
            return true
        }
        guard let msg = errorMessage?.lowercased(), !msg.isEmpty else {
            return false
        }
        return msg.contains("not enough disk space")
            || msg.contains("no space left on device")
            || msg.contains("enospc")
            || msg.contains("disk full")
    }

    static func isDiskFullSystemError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileWriteOutOfSpaceError {
            return true
        }
        if nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(ENOSPC) {
            return true
        }
        return isDiskFullError(aria2ErrorCode: nil, errorMessage: nsError.localizedDescription)
    }
}
