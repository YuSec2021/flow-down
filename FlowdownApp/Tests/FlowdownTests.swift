import XCTest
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
}
