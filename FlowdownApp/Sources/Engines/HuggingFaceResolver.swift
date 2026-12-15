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
        guard host == "huggingface.co" || host.hasSuffix(".huggingface.co") else {
            let name = FileVerifier.sanitizeFilename(inputURL.lastPathComponent)
            return ResolvedSource(downloadURL: inputURL, suggestedFileName: name, repoID: nil, revision: nil)
        }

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

        let name = FileVerifier.sanitizeFilename(inputURL.lastPathComponent)
        return ResolvedSource(downloadURL: inputURL, suggestedFileName: name, repoID: nil, revision: nil)
    }
}
