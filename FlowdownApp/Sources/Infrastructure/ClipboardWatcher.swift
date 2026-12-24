import AppKit

/// Reports a newly copied YouTube link when Flowdown regains focus, at most once per copy.
@MainActor
final class ClipboardWatcher {
    private let pasteboard: NSPasteboard
    private var lastChangeCount: Int

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
        lastChangeCount = pasteboard.changeCount
    }

    func markSeen() {
        lastChangeCount = pasteboard.changeCount
    }

    func newYouTubeLink() async -> YouTubeLink? {
        guard pasteboard.changeCount != lastChangeCount else { return nil }
        markSeen()
        if #available(macOS 15.4, *) {
            // Pattern detection does not reveal the contents, so unrelated copies never trigger the paste alert
            // NSPasteboard is not Sendable, but nothing else touches this reference while the call is pending
            nonisolated(unsafe) let probe = pasteboard
            guard probe.accessBehavior != .alwaysDeny,
                  let patterns = try? await probe.detectedPatterns(for: [\.probableWebURL]),
                  !patterns.isEmpty else { return nil }
        }
        return pasteboard.string(forType: .string).flatMap(YouTubeLink.init)
    }
}
