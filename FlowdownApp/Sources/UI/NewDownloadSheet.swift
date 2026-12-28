import SwiftUI
import AppKit

struct NewDownloadSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var urlText: String = ""
    @State private var destinationPath: String = ""
    @State private var maxConnections: Int = 8
    @State private var expectedSHA256: String = ""

    // Hugging Face repository resolution state
    @State private var isResolvingRepo: Bool = false
    @State private var resolvedRepo: HFResolvedRepository?
    @State private var selectedFilePaths: Set<String> = []
    @State private var repoErrorMessage: String?

    // YouTube resolution state
    @State private var mediaResolution: MediaResolution = .loading
    @State private var selectedMediaOptionID: String?
    @State private var mediaRetryCount: Int = 0

    private struct MediaRequest: Equatable {
        let link: YouTubeLink?
        let retry: Int
    }

    private var youTubeLink: YouTubeLink? { YouTubeLink(urlText) }

    private var selectedMedia: (media: ResolvedMedia, option: MediaOption)? {
        guard youTubeLink != nil, case .resolved(let media) = mediaResolution,
              media.pageURL == youTubeLink?.pageURL,
              let option = media.options.first(where: { $0.id == selectedMediaOptionID }) else { return nil }
        return (media, option)
    }

    private var parsedURL: URL? {
        guard let url = URL(string: urlText.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return nil }
        return url
    }

    private var parsedPreview: HuggingFaceResolver.ResolvedSource? {
        guard let url = parsedURL else { return nil }
        return HuggingFaceResolver.resolve(url)
    }

    private var hfTarget: HuggingFaceURLTarget? {
        guard let url = parsedURL else { return nil }
        return HuggingFaceHubClient.parseURL(url)
    }

    private var selectedHFFiles: [HFRepoFile] {
        guard let repo = resolvedRepo else { return [] }
        return repo.files.filter { selectedFilePaths.contains($0.path) }
    }

    private var isSingleDirectDownloadReady: Bool {
        guard let url = parsedURL else { return false }
        if let target = HuggingFaceHubClient.parseURL(url) {
            return target.kind == .blob || target.kind == .resolve
        }
        return true
    }

    private var canStartDownload: Bool {
        guard !destinationPath.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        if resolvedRepo != nil {
            return !selectedFilePaths.isEmpty
        }
        if youTubeLink != nil {
            guard let option = selectedMedia?.option else { return false }
            return !option.requiresMerge || MediaMerger.isAvailable
        }
        return isSingleDirectDownloadReady
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("新建下载")
                .font(.title2.bold())

            VStack(alignment: .leading, spacing: 6) {
                Text("下载链接（支持 HTTPS 直链、YouTube 视频或 Hugging Face 仓库 / 文件链接）")
                    .font(.callout)
                TextField("https://…", text: $urlText)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: urlText) { _, _ in
                        resolvedRepo = nil
                        selectedFilePaths = []
                        repoErrorMessage = nil
                    }
            }

            if youTubeLink != nil {
                YouTubeSection(resolution: mediaResolution, selectedOptionID: $selectedMediaOptionID) {
                    mediaRetryCount += 1
                }
            } else if let target = hfTarget {
                hfDetectionBanner(target)
            } else if let preview = parsedPreview {
                HStack(spacing: 8) {
                    Image(systemName: "link")
                        .foregroundStyle(.blue)
                    Text(preview.suggestedFileName)
                        .font(.caption.bold())
                        .lineLimit(1)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.08)))
            }

            if let repoErrorMessage {
                Text(repoErrorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let repo = resolvedRepo {
                hfFileSelectionSection(repo)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("保存到")
                    .font(.callout)
                HStack {
                    TextField("~/Downloads", text: $destinationPath)
                        .textFieldStyle(.roundedBorder)
                    Button("选择…") {
                        pickFolder()
                    }
                }
            }

            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("单文件最大并发")
                        .font(.callout)
                    Picker("单文件最大并发", selection: $maxConnections) {
                        ForEach([1, 2, 4, 8, 16], id: \.self) { n in
                            Text("\(n) 路").tag(n)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                }
                .frame(width: 110, alignment: .leading)

                VStack(alignment: .leading, spacing: 6) {
                    Text("预期 SHA-256（可选）")
                        .font(.callout)
                    TextField(
                        resolvedRepo != nil ? "已自动带入仓库 LFS SHA-256" : "留空则下载后自动计算",
                        text: $expectedSHA256
                    )
                    .textFieldStyle(.roundedBorder)
                    .font(.callout.monospaced())
                    .disabled(resolvedRepo != nil || youTubeLink != nil)
                }
            }

            HStack {
                Spacer()
                Button("取消") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button(primaryButtonTitle) {
                    submitDownload()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(!canStartDownload || isResolvingRepo)
            }
            .padding(.top, 6)
        }
        .padding(22)
        .frame(width: resolvedRepo != nil ? 560 : 480)
        .task(id: MediaRequest(link: youTubeLink, retry: mediaRetryCount)) {
            await resolveMedia()
        }
        .onChange(of: appState.pendingLink) { _, _ in
            // Never overwrite something the user is already working on
            if urlText.isEmpty { takePendingLink() }
        }
        .onAppear {
            destinationPath = appState.defaultDestinationPath
            maxConnections = appState.defaultMaxConnections
            if takePendingLink() { return }
            appState.clipboard.markSeen()
            if let clip = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
               clip.hasPrefix("http://") || clip.hasPrefix("https://") {
                urlText = clip
            }
        }
    }

    @discardableResult
    private func takePendingLink() -> Bool {
        guard let link = appState.pendingLink else { return false }
        appState.pendingLink = nil
        urlText = link.pageURL.absoluteString
        return true
    }

    /// Runs inside `.task(id:)`, so editing the link or closing the sheet cancels the yt-dlp process.
    private func resolveMedia() async {
        guard let link = youTubeLink else { return }
        mediaResolution = .loading
        selectedMediaOptionID = nil
        do {
            let media = try await appState.queue.resolveMedia(link)
            try Task.checkCancellation()
            mediaResolution = .resolved(media)
            selectedMediaOptionID = Self.defaultOption(in: media.options, canMerge: MediaMerger.isAvailable)?.id
        } catch let err as MediaExtractorError {
            guard !Task.isCancelled else { return }
            let needsAuth: Bool
            if case .authenticationRequired = err {
                needsAuth = true
            } else {
                needsAuth = YtDlpExtractor.isYouTubeAuthRequired(in: err.localizedDescription)
            }
            mediaResolution = .failed(RedactedLog.sanitize(err.localizedDescription), needsAuthentication: needsAuth)
        } catch {
            guard !Task.isCancelled else { return }
            let message = RedactedLog.sanitize(error.localizedDescription)
            mediaResolution = .failed(message, needsAuthentication: YtDlpExtractor.isYouTubeAuthRequired(in: message))
        }
    }

    /// Best H.264-era quality (1080p or below) by default; higher ones are an explicit choice.
    nonisolated static func defaultOption(in options: [MediaOption], canMerge: Bool) -> MediaOption? {
        let usable = options.filter { canMerge || !$0.requiresMerge }
        return usable.first { ($0.videoQuality ?? .max) <= 1080 } ?? usable.first ?? options.first
    }

    private var primaryButtonTitle: String {
        if resolvedRepo != nil {
            return "批量下载（\(selectedFilePaths.count) 个文件）"
        }
        return "开始下载"
    }

    private func hfDetectionBanner(_ target: HuggingFaceURLTarget) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "cube.fill")
                .foregroundStyle(.purple)
            VStack(alignment: .leading, spacing: 2) {
                Text("Hugging Face 仓库：\(target.repoID)")
                    .font(.caption.bold())
                    .lineLimit(1)
                if let repo = resolvedRepo {
                    Text("已固定提交 \(String(repo.commitSHA.prefix(12))) · 共 \(repo.files.count) 个文件")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .help(repo.commitSHA)
                } else {
                    Text("分支/修订：\(target.revision)（解析后将固定为不可变 Commit SHA 并获取 LFS SHA-256）")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if isResolvingRepo {
                ProgressView()
                    .controlSize(.small)
            } else {
                Button(resolvedRepo == nil ? "解析仓库文件" : "重新解析") {
                    resolveHFRepository(target)
                }
                .controlSize(.small)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.purple.opacity(0.08)))
    }

    private func hfFileSelectionSection(_ repo: HFResolvedRepository) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("选择要下载的分片 / 文件（同组共享分片组进度）")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                Spacer()
                Button("全选") {
                    selectedFilePaths = Set(repo.files.map(\.path))
                }
                .buttonStyle(.link)
                .font(.caption)

                Button("仅模型") {
                    let models = repo.files.filter(\.isModelFile).map(\.path)
                    selectedFilePaths = Set(models.isEmpty ? repo.files.map(\.path) : models)
                }
                .buttonStyle(.link)
                .font(.caption)

                Button("清空") {
                    selectedFilePaths = []
                }
                .buttonStyle(.link)
                .font(.caption)
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(repo.files) { file in
                        let isChecked = selectedFilePaths.contains(file.path)
                        HStack(spacing: 8) {
                            Image(systemName: isChecked ? "checkmark.square.fill" : "square")
                                .foregroundStyle(isChecked ? Color.accentColor : Color.secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(file.path)
                                    .font(.caption.monospaced())
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                HStack(spacing: 6) {
                                    Text(ByteFormatting.formatBytes(file.sizeBytes))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                    if file.expectedSHA256 != nil {
                                        Text("SHA-256")
                                            .font(.system(size: 9, weight: .semibold))
                                            .padding(.horizontal, 4)
                                            .padding(.vertical, 1)
                                            .background(Capsule().fill(Color.green.opacity(0.16)))
                                            .foregroundStyle(.green)
                                    }
                                }
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(isChecked ? Color.accentColor.opacity(0.08) : Color.clear)
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if isChecked {
                                selectedFilePaths.remove(file.path)
                            } else {
                                selectedFilePaths.insert(file.path)
                            }
                        }
                    }
                }
                .padding(4)
            }
            .frame(maxHeight: 190)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.primary.opacity(0.12), lineWidth: 1)
            )
        }
    }

    private func resolveHFRepository(_ target: HuggingFaceURLTarget) {
        isResolvingRepo = true
        repoErrorMessage = nil
        let token = CredentialStore.loadHuggingFaceToken()
        Task {
            do {
                let client = HuggingFaceHubClient()
                let repo = try await client.resolveRepository(for: target, token: token)
                await MainActor.run {
                    resolvedRepo = repo
                    if let targetPath = target.filePath,
                       repo.files.contains(where: { $0.path == targetPath }) {
                        selectedFilePaths = [targetPath]
                    } else {
                        let modelPaths = repo.files.filter(\.isModelFile).map(\.path)
                        selectedFilePaths = Set(modelPaths.isEmpty ? repo.files.map(\.path) : modelPaths)
                    }
                    isResolvingRepo = false
                }
            } catch {
                await MainActor.run {
                    repoErrorMessage = RedactedLog.sanitize(error.localizedDescription)
                    isResolvingRepo = false
                }
            }
        }
    }

    private func submitDownload() {
        if let repo = resolvedRepo {
            let files = selectedHFFiles
            guard !files.isEmpty else { return }
            appState.addHuggingFaceBatch(
                repository: repo,
                files: files,
                destination: destinationPath,
                maxConnections: maxConnections
            )
        } else if youTubeLink != nil {
            guard let selected = selectedMedia else { return }
            appState.addMediaDownload(
                media: selected.media,
                option: selected.option,
                destination: destinationPath,
                maxConnections: maxConnections
            )
        } else {
            appState.addDownload(
                urlString: urlText,
                destination: destinationPath,
                maxConnections: maxConnections,
                expectedSHA256: expectedSHA256
            )
        }
        dismiss()
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            destinationPath = url.path
            appState.defaultDestinationPath = url.path
        }
    }
}
