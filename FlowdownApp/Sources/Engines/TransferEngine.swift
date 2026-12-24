import Foundation

/// Per-request overrides for sources that need specific headers or smaller segments.
struct TransferRequestOptions: Sendable, Equatable {
    var httpHeaders: [String: String] = [:]
    var minSplitSizeMiB: Int?

    static let standard = TransferRequestOptions()
}

/// Protocol abstracting download engines (aria2c HTTP/HTTPS, Hugging Face Xet, etc.)
protocol TransferEngine: Sendable {
    var capabilities: EngineCapabilities { get }
    func startEngineIfNeeded() async throws
    func shutdown() async
    func addTask(
        jobID: UUID,
        attemptID: UUID,
        url: URL,
        stagingDirectory: URL,
        fileName: String,
        maxConnections: Int,
        requestOptions: TransferRequestOptions
    ) async throws -> String
    func pause(engineTaskID: String) async throws
    func resume(engineTaskID: String) async throws
    func remove(engineTaskID: String) async throws
    func setGlobalSpeedLimit(bytesPerSec: Int64) async throws
    func pollStatus(jobID: UUID, attemptID: UUID, engineTaskID: String) async throws -> TransferEvent
}

/// Maps aria2 hex bitfield (arbitrary piece count) into a fixed 256-cell 2-state grid (completed / pending).
enum BitfieldMapper {
    static let cellCount = 256

    /// Returns an array of 256 booleans representing completed vs pending cells.
    static func mapToCells(bitfieldHex: String?, progressFallback: Double) -> [Bool] {
        guard let hex = bitfieldHex, !hex.isEmpty else {
            // Fallback when bitfield is not yet reported: reflect coarse progress cleanly
            let filled = Int((min(1.0, max(0.0, progressFallback)) * Double(cellCount)).rounded(.down))
            return (0..<cellCount).map { $0 < filled }
        }

        // Decode hex string into bits (MSB first per aria2 / BitTorrent spec)
        var bits: [Bool] = []
        bits.reserveCapacity(hex.count * 4)
        for ch in hex {
            guard let nibble = Int(String(ch), radix: 16) else { continue }
            bits.append((nibble & 0x8) != 0)
            bits.append((nibble & 0x4) != 0)
            bits.append((nibble & 0x2) != 0)
            bits.append((nibble & 0x1) != 0)
        }

        guard !bits.isEmpty else {
            return Array(repeating: false, count: cellCount)
        }

        let totalBits = bits.count
        var cells = Array(repeating: false, count: cellCount)
        for cellIndex in 0..<cellCount {
            let startBit = (cellIndex * totalBits) / cellCount
            let endBit = max(startBit + 1, ((cellIndex + 1) * totalBits) / cellCount)
            let clampedEnd = min(totalBits, endBit)
            // Cell is completed when all mapped pieces in its range are completed
            var allCompleted = true
            for bitIdx in startBit..<clampedEnd {
                if !bits[bitIdx] {
                    allCompleted = false
                    break
                }
            }
            cells[cellIndex] = allCompleted
        }
        return cells
    }
}
