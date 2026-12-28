import Foundation
import SwiftUI
import Observation

enum AppAppearance: String, CaseIterable, Identifiable {
    case system = "跟随系统"
    case light = "浅色"
    case dark = "深色"

    var id: String { rawValue }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

@MainActor
@Observable
final class AppState {
    var jobs: [DownloadJob] = []
    var selectedFilter: SidebarFilter = .all
    var selectedJobID: UUID?
    var searchText: String = ""
    var isSearchPresented: Bool = false
    var showInspector: Bool = true
    var showNewDownloadSheet: Bool = false
    var inspectorTab: Int = 0 // 0: 速度, 1: 分段, 2: 信息
    var engineStatusMessage: String = "正在初始化引擎…"
    var alertMessage: String?
    var hasHuggingFaceToken: Bool = false
    /// Link picked up from the clipboard, waiting for the new-download sheet to consume it.
    var pendingLink: YouTubeLink?
    let clipboard = ClipboardWatcher()

    // Persisted user preferences
    var defaultMaxConnections: Int {
        didSet { UserDefaults.standard.set(defaultMaxConnections, forKey: "flowdown.defaultMaxConnections") }
    }
    var globalSpeedLimitMBps: Int {
        didSet {
            UserDefaults.standard.set(globalSpeedLimitMBps, forKey: "flowdown.globalSpeedLimitMBps")
            syncSettingsToQueue()
        }
    }
    var customAria2Path: String {
        didSet {
            UserDefaults.standard.set(customAria2Path, forKey: "flowdown.customAria2Path")
            syncSettingsToQueue()
        }
    }
    var customYtDlpPath: String {
        didSet {
            UserDefaults.standard.set(customYtDlpPath, forKey: "flowdown.customYtDlpPath")
            syncSettingsToQueue()
        }
    }
    var youtubeCookieMode: YouTubeCookieMode {
        didSet {
            UserDefaults.standard.set(youtubeCookieMode.rawValue, forKey: "flowdown.youtubeCookieMode")
            syncSettingsToQueue()
        }
    }
    var youtubeCookieBrowser: YouTubeCookieBrowser {
        didSet {
            UserDefaults.standard.set(youtubeCookieBrowser.rawValue, forKey: "flowdown.youtubeCookieBrowser")
            syncSettingsToQueue()
        }
    }
    var youtubeCookieFilePath: String {
        didSet {
            UserDefaults.standard.set(youtubeCookieFilePath, forKey: "flowdown.youtubeCookieFilePath")
            syncSettingsToQueue()
        }
    }
    var youtubeCookieConfig: YouTubeCookieConfig {
        .from(mode: youtubeCookieMode, browser: youtubeCookieBrowser, filePath: youtubeCookieFilePath)
    }
    var detectsClipboardLinks: Bool {
        didSet { UserDefaults.standard.set(detectsClipboardLinks, forKey: "flowdown.detectsClipboardLinks") }
    }
    var defaultDestinationPath: String {
        didSet { UserDefaults.standard.set(defaultDestinationPath, forKey: "flowdown.defaultDestinationPath") }
    }
    var appearance: AppAppearance {
        didSet { UserDefaults.standard.set(appearance.rawValue, forKey: "flowdown.appearance") }
    }

    let queue: QueueActor

    init(queue: QueueActor = QueueActor()) {
        self.queue = queue
        let defaults = UserDefaults.standard
        let savedConns = defaults.integer(forKey: "flowdown.defaultMaxConnections")
        self.defaultMaxConnections = savedConns > 0 ? savedConns : 8
        self.globalSpeedLimitMBps = defaults.integer(forKey: "flowdown.globalSpeedLimitMBps")
        self.customAria2Path = defaults.string(forKey: "flowdown.customAria2Path") ?? ""
        self.customYtDlpPath = defaults.string(forKey: "flowdown.customYtDlpPath") ?? ""
        self.youtubeCookieMode = YouTubeCookieMode(rawValue: defaults.string(forKey: "flowdown.youtubeCookieMode") ?? "") ?? .none
        self.youtubeCookieBrowser = YouTubeCookieBrowser(rawValue: defaults.string(forKey: "flowdown.youtubeCookieBrowser") ?? "") ?? .chrome
        self.youtubeCookieFilePath = defaults.string(forKey: "flowdown.youtubeCookieFilePath") ?? ""
        self.detectsClipboardLinks = defaults.object(forKey: "flowdown.detectsClipboardLinks") as? Bool ?? true
        let downloadsDir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?.path ?? "~/Downloads"
        self.defaultDestinationPath = defaults.string(forKey: "flowdown.defaultDestinationPath") ?? downloadsDir
        self.appearance = AppAppearance(rawValue: defaults.string(forKey: "flowdown.appearance") ?? "") ?? .system
        self.hasHuggingFaceToken = CredentialStore.hasHuggingFaceToken()
    }

    func start() {
        Task {
            await queue.setSnapshotHandler { [weak self] snapshot, statusMsg in
                await MainActor.run {
                    guard let self else { return }
                    self.jobs = snapshot
                    if let statusMsg {
                        self.engineStatusMessage = statusMsg
                    }
                    if self.selectedJobID == nil || !self.filteredJobs.contains(where: { $0.id == self.selectedJobID }) {
                        self.selectedJobID = self.filteredJobs.first?.id
                    }
                }
            }
            await queue.updateSettings(
                globalSpeedLimitMBps: globalSpeedLimitMBps,
                customAria2Path: customAria2Path,
                customYtDlpPath: customYtDlpPath,
                youtubeCookies: youtubeCookieConfig
            )
            await queue.bootstrap()
        }
    }

    func shutdown() async {
        await queue.shutdown()
    }

    func handleSystemWake() {
        Task {
            await queue.handleSystemWake()
        }
    }

    var filteredJobs: [DownloadJob] {
        jobs.filter { job in
            let matchesFilter: Bool
            switch selectedFilter {
            case .all: matchesFilter = true
            case .downloading: matchesFilter = job.state.isActive
            case .paused: matchesFilter = job.state == .paused || job.state == .failed || job.state == .diskFull || job.state == .cancelled
            case .completed: matchesFilter = job.state == .completed
            case .category(let cat): matchesFilter = job.category == cat
            }
            guard matchesFilter else { return false }

            let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if q.isEmpty { return true }
            return job.fileName.lowercased().contains(q) || job.sourceHost.lowercased().contains(q)
        }
    }

    var selectedJob: DownloadJob? {
        guard let id = selectedJobID else { return nil }
        return jobs.first(where: { $0.id == id })
    }

    var activeDownloadCount: Int {
        jobs.filter { $0.state == .downloading || $0.state == .queued }.count
    }

    var totalSpeedBytesPerSec: Double {
        jobs.reduce(0) { $0 + ($1.state == .downloading ? $1.speedBytesPerSec : 0) }
    }

    func count(for filter: SidebarFilter) -> Int {
        jobs.filter { job in
            switch filter {
            case .all: return true
            case .downloading: return job.state.isActive
            case .paused: return job.state == .paused || job.state == .failed || job.state == .diskFull || job.state == .cancelled
            case .completed: return job.state == .completed
            case .category(let cat): return job.category == cat
            }
        }.count
    }

    func addDownload(urlString: String, destination: String, maxConnections: Int, expectedSHA256: String?) {
        Task {
            do {
                let created = try await queue.addDownload(
                    urlString: urlString,
                    destinationDirectory: destination,
                    maxConnections: maxConnections,
                    expectedSHA256: expectedSHA256
                )
                selectedFilter = .all
                searchText = ""
                selectedJobID = created.id
                showInspector = true
            } catch {
                alertMessage = RedactedLog.sanitize(error.localizedDescription)
            }
        }
    }

    func addMediaDownload(media: ResolvedMedia, option: MediaOption, destination: String, maxConnections: Int) {
        Task {
            do {
                let created = try await queue.addMediaDownload(
                    media: media,
                    option: option,
                    destinationDirectory: destination,
                    maxConnections: maxConnections
                )
                selectedFilter = .all
                searchText = ""
                selectedJobID = created.id
                showInspector = true
            } catch {
                alertMessage = RedactedLog.sanitize(error.localizedDescription)
            }
        }
    }

    /// Opens the new-download sheet when the user copied a YouTube link elsewhere and came back.
    func handleActivation() {
        guard detectsClipboardLinks else { return }
        Task {
            guard let link = await clipboard.newYouTubeLink() else { return }
            pendingLink = link
            showNewDownloadSheet = true
        }
    }

    func addHuggingFaceBatch(
        repository: HFResolvedRepository,
        files: [HFRepoFile],
        destination: String,
        maxConnections: Int
    ) {
        Task {
            let created = await queue.addHuggingFaceBatch(
                repository: repository,
                files: files,
                destinationDirectory: destination,
                maxConnections: maxConnections
            )
            if let first = created.first {
                selectedFilter = .all
                searchText = ""
                selectedJobID = first.id
                showInspector = true
            }
        }
    }

    func shardGroupStatus(for job: DownloadJob) -> ShardGroupStatus? {
        guard let groupID = job.groupID else { return nil }
        return ShardGroupStatus.aggregate(for: groupID, in: jobs)
    }

    func saveHuggingFaceToken(_ token: String) -> String? {
        do {
            try CredentialStore.saveHuggingFaceToken(token)
            hasHuggingFaceToken = CredentialStore.hasHuggingFaceToken()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func clearHuggingFaceToken() -> String? {
        do {
            try CredentialStore.deleteHuggingFaceToken()
            hasHuggingFaceToken = false
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func togglePause(_ jobID: UUID) {
        Task { await queue.togglePause(jobID: jobID) }
    }

    func toggleAll() {
        Task { await queue.toggleAll() }
    }

    func removeJob(_ jobID: UUID, deleteFiles: Bool) {
        Task { await queue.removeJob(jobID: jobID, deleteFiles: deleteFiles) }
    }

    func revealInFinder(_ job: DownloadJob) {
        let targetPath: String
        if job.state == .completed {
            targetPath = URL(fileURLWithPath: job.destinationDirectory).appendingPathComponent(job.fileName).path
        } else if let sp = job.stagingPath, FileManager.default.fileExists(atPath: sp) {
            targetPath = sp
        } else {
            targetPath = job.destinationDirectory
        }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: targetPath)])
    }

    private func syncSettingsToQueue() {
        let limit = globalSpeedLimitMBps
        let path = customAria2Path
        let ytDlpPath = customYtDlpPath
        let cookies = youtubeCookieConfig
        Task {
            await queue.updateSettings(
                globalSpeedLimitMBps: limit,
                customAria2Path: path,
                customYtDlpPath: ytDlpPath,
                youtubeCookies: cookies
            )
        }
    }
}
