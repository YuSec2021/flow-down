import Foundation

/// Parses Hugging Face web URLs (blob / resolve) and converts blob pages into direct download URLs.
enum HuggingFaceResolver {
    struct ResolvedSource: Sendable, Equatable {
        let downloadURL: URL
        let suggestedFileName: String
        let repoID: String?
        let revision: String?
    }

    static func resolve(_ inputURL: URL) -> ResolvedSource {
        let host = inputURL.host?.lowercased() ?? ""
        if host == "huggingface.co" || host.hasSuffix(".huggingface.co") {
            // Pattern: /<owner>/<repo>/(blob|resolve)/<revision>/<path...>
            let comps = inputURL.pathComponents.filter { $0 != "/" }
            if comps.count >= 5, (comps[2] == "blob" || comps[2] == "resolve") {
                let repoID = "\(comps[0])/\(comps[1])"
                let revision = comps[3]
                let filePath = comps[4...].joined(separator: "/")
                let fileName = FileVerifier.sanitizeFilename(comps.last ?? "model.bin")
                var urlComps = URLComponents()
                urlComps.scheme = "https"
                urlComps.host = "huggingface.co"
                urlComps.path = "/\(repoID)/resolve/\(revision)/\(filePath)"
                if let directURL = urlComps.url {
                    return ResolvedSource(
                        downloadURL: directURL,
                        suggestedFileName: fileName,
                        repoID: repoID,
                        revision: revision
                    )
                }
            }
        }

        let name = extractFilenameFromQuery(inputURL) ?? FileVerifier.sanitizeFilename(inputURL.lastPathComponent)
        return ResolvedSource(downloadURL: inputURL, suggestedFileName: name, repoID: nil, revision: nil)
    }

    /// Extracts real filename from presigned CDN query parameters such as `response-content-disposition`.
    static func extractFilenameFromQuery(_ url: URL) -> String? {
        guard let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else {
            return nil
        }
        for item in items {
            let key = item.name.lowercased()
            if (key == "response-content-disposition" || key == "content-disposition"),
               let rawValue = item.value,
               let extracted = extractFilename(fromContentDisposition: rawValue) {
                return extracted
            }
        }
        return nil
    }

    /// Parses RFC 5987 `filename*=UTF-8''...` (preferred) and `filename="..."` from a Content-Disposition value.
    static func extractFilename(fromContentDisposition header: String) -> String? {
        let segments = header.split(separator: ";")
        var fallbackFilename: String?

        for rawSegment in segments {
            let segment = rawSegment.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "+")))
            let lower = segment.lowercased()

            if lower.hasPrefix("filename*=") {
                var value = String(segment.dropFirst("filename*=".count))
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'")))
                // Format: charset'lang'encoded-filename (e.g. UTF-8''Qwen4.gguf)
                if let firstQuote = value.firstIndex(of: "'"),
                   let secondQuote = value[value.index(after: firstQuote)...].firstIndex(of: "'") {
                    value = String(value[value.index(after: secondQuote)...])
                }
                let decoded = value.removingPercentEncoding ?? value
                let safe = FileVerifier.sanitizeFilename(decoded)
                if !safe.isEmpty && safe != "download.bin" {
                    return safe
                }
            } else if lower.hasPrefix("filename=") {
                let rawValue = String(segment.dropFirst("filename=".count))
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'")))
                let decoded = rawValue.removingPercentEncoding ?? rawValue
                let safe = FileVerifier.sanitizeFilename(decoded)
                if !safe.isEmpty && safe != "download.bin" {
                    fallbackFilename = safe
                }
            }
        }
        return fallbackFilename
    }
}
