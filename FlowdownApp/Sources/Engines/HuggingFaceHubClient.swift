import Foundation

enum HuggingFaceHubError: LocalizedError, Sendable {
    case invalidRepositoryURL
    case authenticationRequired(statusCode: Int)
    case httpError(statusCode: Int, message: String)
    case invalidCommitSHA
    case emptyRepository

    var errorDescription: String? {
        switch self {
        case .invalidRepositoryURL:
            return "不是有效的 Hugging Face 仓库或文件链接"
        case .authenticationRequired(let code):
            return "Hugging Face 鉴权失败（HTTP \(code)），请在「设置 → Hugging Face 凭据」中检查 Access Token 及仓库访问权限"
        case .httpError(let code, let message):
            return "Hugging Face API 请求失败（HTTP \(code)）：\(message)"
        case .invalidCommitSHA:
            return "无法从 Hugging Face 响应中解析 40 位固定 Commit SHA"
        case .emptyRepository:
            return "该仓库在指定提交下没有可下载的文件"
        }
    }
}

struct HuggingFaceURLTarget: Sendable, Equatable {
    enum Kind: Sendable, Equatable {
        case repository
        case tree
        case blob
        case resolve
    }

    let repoID: String
    let revision: String
    let filePath: String?
    let kind: Kind
}

struct HFRepoFile: Identifiable, Sendable, Equatable, Hashable {
    var id: String { path }
    let path: String
    let fileName: String
    let sizeBytes: Int64
    let expectedSHA256: String?
    let isLFS: Bool
    let downloadURL: URL

    var isModelFile: Bool {
        FileCategory.infer(from: fileName) == .model
    }
}

struct HFResolvedRepository: Sendable, Equatable {
    let repoID: String
    let requestedRevision: String
    let commitSHA: String
    let files: [HFRepoFile]
}

/// Client for Hugging Face Hub REST API (revision -> immutable commit SHA, tree listing with LFS SHA-256)
/// and safe cross-origin redirect interception so Bearer tokens never leak to third-party CDNs.
struct HuggingFaceHubClient: Sendable {
    private static let reservedTopLevelPaths: Set<String> = [
        "models", "datasets", "spaces", "docs", "settings", "login", "join", "api", "blog", "papers", "collections", "enterprise"
    ]

    struct RepoInfoDTO: Decodable, Sendable {
        let id: String?
        let sha: String
    }

    struct TreeEntryDTO: Decodable, Sendable {
        struct LFSDTO: Decodable, Sendable {
            let oid: String?
            let size: Int64?
        }

        let type: String
        let path: String
        let size: Int64?
        let oid: String?
        let lfs: LFSDTO?
    }

    private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            // Stop before following any cross-origin redirect so Authorization header is never forwarded.
            completionHandler(nil)
        }
    }

    static func isHuggingFaceHost(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "huggingface.co" || host.hasSuffix(".huggingface.co")
    }

    /// Parses Hugging Face model URLs:
    /// - https://huggingface.co/<owner>/<repo>
    /// - https://huggingface.co/<owner>/<repo>/tree/<rev>[/<subpath>]
    /// - https://huggingface.co/<owner>/<repo>/blob/<rev>/<path>
    /// - https://huggingface.co/<owner>/<repo>/resolve/<rev>/<path>
    static func parseURL(_ url: URL) -> HuggingFaceURLTarget? {
        guard isHuggingFaceHost(url) else { return nil }
        let comps = url.pathComponents.filter { $0 != "/" }
        guard comps.count >= 2 else { return nil }

        let owner = comps[0]
        let repo = comps[1]
        guard !reservedTopLevelPaths.contains(owner.lowercased()) else { return nil }
        let repoID = "\(owner)/\(repo)"

        if comps.count == 2 {
            return HuggingFaceURLTarget(repoID: repoID, revision: "main", filePath: nil, kind: .repository)
        }

        let action = comps[2].lowercased()
        if action == "tree", comps.count >= 4 {
            let revision = comps[3]
            let subPath = comps.count > 4 ? comps[4...].joined(separator: "/") : nil
            return HuggingFaceURLTarget(repoID: repoID, revision: revision, filePath: subPath, kind: .tree)
        }

        if action == "blob", comps.count >= 5 {
            let revision = comps[3]
            let filePath = comps[4...].joined(separator: "/")
            return HuggingFaceURLTarget(repoID: repoID, revision: revision, filePath: filePath, kind: .blob)
        }

        if action == "resolve", comps.count >= 5 {
            let revision = comps[3]
            let filePath = comps[4...].joined(separator: "/")
            return HuggingFaceURLTarget(repoID: repoID, revision: revision, filePath: filePath, kind: .resolve)
        }

        return nil
    }

    static func fixedResolveURL(repoID: String, commitSHA: String, filePath: String) -> URL? {
        var comps = URLComponents()
        comps.scheme = "https"
        comps.host = "huggingface.co"
        let cleanPath = filePath.hasPrefix("/") ? String(filePath.dropFirst()) : filePath
        comps.path = "/\(repoID)/resolve/\(commitSHA)/\(cleanPath)"
        return comps.url
    }

    static func decodeRepoCommit(from data: Data) throws -> String {
        let info = try JSONDecoder().decode(RepoInfoDTO.self, from: data)
        let sha = info.sha.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isValidHex = sha.count == 40 && sha.allSatisfy { $0.isHexDigit }
        guard isValidHex else {
            throw HuggingFaceHubError.invalidCommitSHA
        }
        return sha
    }

    static func decodeTreeFiles(from data: Data, repoID: String, commitSHA: String) throws -> [HFRepoFile] {
        let entries = try JSONDecoder().decode([TreeEntryDTO].self, from: data)
        var result: [HFRepoFile] = []
        result.reserveCapacity(entries.count)

        for entry in entries where entry.type == "file" {
            guard let downloadURL = fixedResolveURL(repoID: repoID, commitSHA: commitSHA, filePath: entry.path) else {
                continue
            }
            let fileName = FileVerifier.sanitizeFilename((entry.path as NSString).lastPathComponent)
            let sizeBytes = entry.lfs?.size ?? entry.size ?? 0
            let rawSHA = entry.lfs?.oid?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let validSHA: String? = {
                guard let rawSHA, rawSHA.count == 64, rawSHA.allSatisfy({ $0.isHexDigit }) else { return nil }
                return rawSHA
            }()

            result.append(HFRepoFile(
                path: entry.path,
                fileName: fileName,
                sizeBytes: max(0, sizeBytes),
                expectedSHA256: validSHA,
                isLFS: entry.lfs != nil,
                downloadURL: downloadURL
            ))
        }

        // Show model/LFS files first, then sort by path
        result.sort { lhs, rhs in
            if lhs.isModelFile != rhs.isModelFile {
                return lhs.isModelFile
            }
            return lhs.path.localizedStandardCompare(rhs.path) == .orderedAscending
        }
        return result
    }

    func resolveRepository(for target: HuggingFaceURLTarget, token: String?) async throws -> HFResolvedRepository {
        let session = makeAPISession()
        let encodedRev = target.revision.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? target.revision

        // 1. Pin mutable revision (e.g. main / v6) to immutable 40-char commit SHA
        guard let infoURL = URL(string: "https://huggingface.co/api/models/\(target.repoID)/revision/\(encodedRev)") else {
            throw HuggingFaceHubError.invalidRepositoryURL
        }
        let infoData = try await performAuthenticatedGET(url: infoURL, token: token, session: session)
        let commitSHA = try Self.decodeRepoCommit(from: infoData)

        // 2. Fetch recursive file tree at the pinned commit SHA
        guard let treeURL = URL(string: "https://huggingface.co/api/models/\(target.repoID)/tree/\(commitSHA)?recursive=true") else {
            throw HuggingFaceHubError.invalidRepositoryURL
        }
        let treeData = try await performAuthenticatedGET(url: treeURL, token: token, session: session)
        let allFiles = try Self.decodeTreeFiles(from: treeData, repoID: target.repoID, commitSHA: commitSHA)

        let filteredFiles: [HFRepoFile]
        if target.kind == .tree, let prefix = target.filePath, !prefix.isEmpty {
            let normalized = prefix.hasSuffix("/") ? prefix : prefix + "/"
            filteredFiles = allFiles.filter { $0.path.hasPrefix(normalized) || $0.path == prefix }
        } else {
            filteredFiles = allFiles
        }

        guard !filteredFiles.isEmpty else {
            throw HuggingFaceHubError.emptyRepository
        }

        RedactedLog.info("Resolved HF repo \(target.repoID) @ \(commitSHA) (\(filteredFiles.count) files)")
        return HFResolvedRepository(
            repoID: target.repoID,
            requestedRevision: target.revision,
            commitSHA: commitSHA,
            files: filteredFiles
        )
    }

    /// Resolves a Hugging Face `/resolve/<commit>/<path>` URL with Bearer token without leaking credentials
    /// to third-party CDN hosts: intercepts the 30x redirect on huggingface.co and returns the presigned Location URL
    /// for Aria2Engine to download without any Authorization header.
    func resolveAuthorizedDownloadURL(for url: URL, token: String?) async throws -> URL {
        guard Self.isHuggingFaceHost(url),
              let cleanToken = token?.trimmingCharacters(in: .whitespacesAndNewlines),
              !cleanToken.isEmpty else {
            return url
        }

        let delegate = NoRedirectDelegate()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.setValue("Bearer \(cleanToken)", forHTTPHeaderField: "Authorization")
        request.setValue("Flowdown/1.0", forHTTPHeaderField: "User-Agent")

        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            return url
        }

        if http.statusCode == 401 || http.statusCode == 403 {
            throw HuggingFaceHubError.authenticationRequired(statusCode: http.statusCode)
        }

        if (300..<400).contains(http.statusCode),
           let locationValue = http.value(forHTTPHeaderField: "Location"),
           let redirectURL = URL(string: locationValue, relativeTo: url)?.absoluteURL {
            RedactedLog.info("HF safe redirect resolved: \(url.absoluteString) -> \(redirectURL.absoluteString)")
            return redirectURL
        }

        return url
    }

    // MARK: - Private Helpers

    private func makeAPISession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 45
        return URLSession(configuration: config)
    }

    private func performAuthenticatedGET(url: URL, token: String?, session: URLSession) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Flowdown/1.0", forHTTPHeaderField: "User-Agent")
        if Self.isHuggingFaceHost(url),
           let cleanToken = token?.trimmingCharacters(in: .whitespacesAndNewlines),
           !cleanToken.isEmpty {
            request.setValue("Bearer \(cleanToken)", forHTTPHeaderField: "Authorization")
        }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw HuggingFaceHubError.httpError(statusCode: -1, message: "无效的 HTTP 响应")
        }

        if http.statusCode == 401 || http.statusCode == 403 {
            throw HuggingFaceHubError.authenticationRequired(statusCode: http.statusCode)
        }

        guard (200..<300).contains(http.statusCode) else {
            let bodyText = String(data: data.prefix(200), encoding: .utf8) ?? ""
            throw HuggingFaceHubError.httpError(statusCode: http.statusCode, message: RedactedLog.sanitize(bodyText))
        }
        return data
    }
}
