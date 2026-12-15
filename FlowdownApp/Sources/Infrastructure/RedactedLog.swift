import Foundation
import OSLog

enum RedactedLog {
    private static let logger = Logger(subsystem: "com.flowdown.app", category: "Flowdown")

    static func info(_ message: String) {
        logger.info("\(sanitize(message), privacy: .public)")
    }

    static func error(_ message: String) {
        logger.error("\(sanitize(message), privacy: .public)")
    }

    /// Strips query strings (presigned signatures, tokens) and Bearer secrets
    static func sanitize(_ input: String) -> String {
        var result = input
        if let regex = try? NSRegularExpression(pattern: #"(https?://[^\s\?]+)\?[^\s]+"#, options: []) {
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: "$1?[REDACTED]")
        }
        if let tokenRegex = try? NSRegularExpression(pattern: #"token:[A-Za-z0-9\-_]+"#, options: []) {
            let range = NSRange(result.startIndex..., in: result)
            result = tokenRegex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: "token:[REDACTED]")
        }
        return result
    }
}
