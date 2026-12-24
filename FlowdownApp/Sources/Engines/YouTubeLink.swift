import Foundation

/// A YouTube video link reduced to its video ID, dropping playlist and tracking parameters.
struct YouTubeLink: Sendable, Equatable {
    let videoID: String

    /// Stable page URL. Direct stream URLs expire, so this is what gets persisted and re-resolved.
    var pageURL: URL {
        URL(string: "https://www.youtube.com/watch?v=\(videoID)")!
    }

    init?(_ text: String) {
        guard let components = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = components.host?.lowercased() else { return nil }

        let path = components.path.split(separator: "/").map(String.init)
        let candidate: String?
        switch host {
        case "youtu.be", "www.youtu.be":
            candidate = path.first
        case "youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com":
            if path == ["watch"] {
                candidate = components.queryItems?.first { $0.name == "v" }?.value
            } else if path.count >= 2, path[0] == "shorts" {
                candidate = path[1]
            } else {
                candidate = nil
            }
        default:
            candidate = nil
        }

        guard let id = candidate, id.count == 11,
              id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else {
            return nil
        }
        videoID = id
    }
}
