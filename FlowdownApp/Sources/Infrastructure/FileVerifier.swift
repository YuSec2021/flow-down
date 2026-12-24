import Foundation
import CryptoKit
import Darwin

enum FileVerificationError: LocalizedError {
    case fileMissing(String)
    case hashMismatch(expected: String, actual: String)
    case invalidFilename

    var errorDescription: String? {
        switch self {
        case .fileMissing(let path): return "找不到文件：\(path)"
        case .hashMismatch(let expected, let actual): return "SHA-256 校验失败（预期 \(expected.prefix(12))…，实际 \(actual.prefix(12))…）"
        case .invalidFilename: return "文件名包含非法路径字符"
        }
    }
}

enum FileVerifier {
    /// Sanitizes a filename to prevent path traversal
    static func sanitizeFilename(_ name: String) -> String {
        let base = (name as NSString).lastPathComponent
        let cleaned = base.replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
            return "download.bin"
        }
        return cleaned
    }

    /// Computes SHA-256 by streaming through a single 4 MiB POSIX buffer with F_NOCACHE.
    /// Avoids ObjC NSData autorelease accumulation in Swift Concurrency's cooperative thread pool
    /// and prevents 40+ GB model verification from polluting OS page cache.
    static func computeSHA256(at url: URL) throws -> String {
        let path = url.path
        guard FileManager.default.fileExists(atPath: path) else {
            throw FileVerificationError.fileMissing(path)
        }

        let fd = Darwin.open(path, O_RDONLY)
        if fd < 0 {
            let code = errno
            if code == ENOENT {
                throw FileVerificationError.fileMissing(path)
            }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
        defer { Darwin.close(fd) }

        // Bypass OS unified buffer cache for single-pass large file reads
        _ = fcntl(fd, F_NOCACHE, 1)

        let chunkSize = 4 * 1024 * 1024
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: chunkSize, alignment: 4096)
        defer { buffer.deallocate() }
        guard let baseAddress = buffer.baseAddress else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(ENOMEM))
        }

        var hasher = SHA256()
        while true {
            let bytesRead = Darwin.read(fd, baseAddress, chunkSize)
            if bytesRead > 0 {
                hasher.update(bufferPointer: UnsafeRawBufferPointer(start: baseAddress, count: bytesRead))
            } else if bytesRead == 0 {
                break
            } else {
                let code = errno
                if code == EINTR {
                    continue
                }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
            }
        }

        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Moves verified staging file to destination atomically on the same volume, handling name conflicts safely
    static func deliverFile(from stagingURL: URL, toDirectory destDir: URL, fileName: String, overwrite: Bool = false) throws -> URL {
        let safeName = sanitizeFilename(fileName)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)

        var targetURL = destDir.appendingPathComponent(safeName)
        if FileManager.default.fileExists(atPath: targetURL.path) {
            if overwrite {
                try FileManager.default.removeItem(at: targetURL)
            } else {
                targetURL = uniqueDestinationURL(directory: destDir, fileName: safeName)
            }
        }

        if stagingURL.standardizedFileURL != targetURL.standardizedFileURL {
            try FileManager.default.moveItem(at: stagingURL, to: targetURL)
        }
        return targetURL
    }

    static func uniqueDestinationURL(directory: URL, fileName: String) -> URL {
        let ns = fileName as NSString
        let stem = ns.deletingPathExtension
        let ext = ns.pathExtension
        var index = 1
        while true {
            let candidate = ext.isEmpty ? "\(stem) (\(index))" : "\(stem) (\(index)).\(ext)"
            let url = directory.appendingPathComponent(candidate)
            if !FileManager.default.fileExists(atPath: url.path) {
                return url
            }
            index += 1
        }
    }

    /// Turns a free-form title into a filename. Unlike `sanitizeFilename`, slashes are part of the title, not a path.
    static func fileName(fromTitle title: String, fileExtension: String) -> String {
        var stem = title
            .components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters).union(.newlines))
            .joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while stem.hasPrefix(".") { stem.removeFirst() }
        // APFS caps names at 255 bytes; leave room for the extension and a conflict suffix.
        while stem.utf8.count > 200 { stem.removeLast() }
        stem = stem.trimmingCharacters(in: .whitespaces)
        return "\(stem.isEmpty ? "video" : stem).\(fileExtension)"
    }

    /// Returns a same-volume staging directory inside destination directory (.flowdown-staging)
    static func stagingDirectory(for destinationDirectory: URL) throws -> URL {
        let staging = destinationDirectory.appendingPathComponent(".flowdown-staging", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        return staging
    }
}
