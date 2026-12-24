import Foundation

/// Serial actor coordinating job state transitions, persistence, aria2 polling, and SHA-256 verification.
actor QueueActor {
    private let store: JobStore
    private let engine: Aria2Engine
    private let hfClient: HuggingFaceHubClient
    private var jobs: [DownloadJob] = []
    private var pollTask: Task<Void, Never>?
    private var lastSnapshotPush: ContinuousClock.Instant = .now
    private var onSnapshot: (@Sendable ([DownloadJob], String?) async -> Void)?
    private var globalSpeedLimitMBps: Int = 0
    private var engineStatusMessage: String?

    init(
        store: JobStore = JobStore(),
        engine: Aria2Engine = Aria2Engine(),
        hfClient: HuggingFaceHubClient = HuggingFaceHubClient()
    ) {
        self.store = store
        self.engine = engine
        self.hfClient = hfClient
    }

    func setSnapshotHandler(_ handler: @escaping @Sendable ([DownloadJob], String?) async -> Void) {
        self.onSnapshot = handler
    }

    func bootstrap() async {
        var loaded = await store.loadAll()
        // Any task that was downloading/verifying when app exited becomes paused until resumed
        for idx in loaded.indices {
            if loaded[idx].state == .downloading || loaded[idx].state == .probing || loaded[idx].state == .verifying {
                loaded[idx].state = .paused
                loaded[idx].speedBytesPerSec = 0
                loaded[idx].connections = 0
                await store.save(loaded[idx])
            }
        }
        self.jobs = loaded

        if let bin = await engine.resolvedBinaryURL() {
            engineStatusMessage = "aria2c 就绪（\(bin.lastPathComponent)）"
        } else {
            engineStatusMessage = "未检测到 aria2c，请在设置中指定路径"
        }

        await publishSnapshot(force: true)
        startPollingLoop()

        // Warm up aria2c in the background so the first click to resume/start has zero cold-start lag
        Task { [weak self] in
            await self?.warmUpEngine()
        }
    }

    private func warmUpEngine() async {
        guard await engine.resolvedBinaryURL() != nil else { return }
        do {
            try await engine.startEngineIfNeeded()
            if globalSpeedLimitMBps > 0 {
                try? await engine.setGlobalSpeedLimit(bytesPerSec: Int64(globalSpeedLimitMBps) * 1_000_000)
            }
            engineStatusMessage = "aria2c 运行中"
            await publishSnapshot(force: true)
        } catch {
            RedactedLog.error("Background aria2c warm-up failed: \(error.localizedDescription)")
        }
    }

    func shutdown() async {
        pollTask?.cancel()
        pollTask = nil
        for idx in jobs.indices where jobs[idx].state == .downloading {
            jobs[idx].state = .paused
            jobs[idx].speedBytesPerSec = 0
            jobs[idx].connections = 0
            await store.save(jobs[idx])
        }
        await engine.shutdown()
    }

    func updateSettings(globalSpeedLimitMBps: Int, customAria2Path: String?) async {
        self.globalSpeedLimitMBps = max(0, globalSpeedLimitMBps)
        await engine.setCustomBinaryPath(customAria2Path)
        let bytesPerSec = Int64(self.globalSpeedLimitMBps) * 1_000_000
        try? await engine.setGlobalSpeedLimit(bytesPerSec: bytesPerSec)
        if let bin = await engine.resolvedBinaryURL() {
            engineStatusMessage = "aria2c 就绪（\(bin.lastPathComponent)）"
        } else {
            engineStatusMessage = "未检测到 aria2c，请在设置中指定路径"
        }
        await publishSnapshot(force: true)
    }

    func resolvedEnginePath() async -> String? {
        await engine.resolvedBinaryURL()?.path
    }

    func addDownload(
        urlString: String,
        destinationDirectory: String,
        maxConnections: Int,
        expectedSHA256: String?,
        groupID: UUID? = nil,
        groupName: String? = nil,
        repoID: String? = nil,
        revisionCommit: String? = nil,
        totalBytes: Int64? = nil,
        suggestedFileName: String? = nil
    ) async throws -> DownloadJob {
        guard let rawURL = URL(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = rawURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw URLError(.badURL)
        }

        let resolved = HuggingFaceResolver.resolve(rawURL)
        let rawName = suggestedFileName ?? resolved.suggestedFileName
        let safeName = FileVerifier.sanitizeFilename(rawName)
        let expandedDir = (destinationDirectory as NSString).expandingTildeInPath
        let destURL = URL(fileURLWithPath: expandedDir, isDirectory: true)
        let stagingDir = try FileVerifier.stagingDirectory(for: destURL)

        let jobID = UUID()
        let attemptID = UUID()
        let cleanSHA = expectedSHA256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let effectiveRepoID = repoID ?? resolved.repoID
        let effectiveCommit: String? = {
            if let revisionCommit, !revisionCommit.isEmpty { return revisionCommit }
            if let rev = resolved.revision, rev.count == 40, rev.allSatisfy({ $0.isHexDigit }) { return rev }
            return nil
        }()

        var job = DownloadJob(
            id: jobID,
            engine: effectiveRepoID != nil ? .huggingFace : .aria2,
            state: .queued,
            urlString: resolved.downloadURL.absoluteString,
            sourceHost: resolved.downloadURL.host ?? "unknown",
            fileName: safeName,
            category: FileCategory.infer(from: safeName),
            destinationDirectory: expandedDir,
            stagingPath: stagingDir.appendingPathComponent(safeName).path,
            engineTaskID: nil,
            attemptID: attemptID,
            completedBytes: 0,
            totalBytes: totalBytes,
            speedBytesPerSec: 0,
            connections: 0,
            maxConnections: max(1, min(16, maxConnections)),
            bitfieldHex: nil,
            expectedSHA256: (cleanSHA?.isEmpty == false) ? cleanSHA : nil,
            verifiedAt: nil,
            lastError: nil,
            createdAt: Date(),
            speedHistory: Array(repeating: 0, count: 60),
            groupID: groupID,
            groupName: groupName,
            repoID: effectiveRepoID,
            revisionCommit: effectiveCommit
        )

        jobs.insert(job, at: 0)
        await store.save(job)
        await publishSnapshot(force: true)

        if let diskCheck = DiskSpaceGuard.check(directory: destURL, totalBytes: totalBytes, completedBytes: 0),
           !diskCheck.isSufficient {
            if let idx = jobs.firstIndex(where: { $0.id == jobID }) {
                jobs[idx].state = .diskFull
                jobs[idx].lastError = diskCheck.userMessage
                job = jobs[idx]
                await store.save(job)
            }
            await publishSnapshot(force: true)
            return job
        }

        do {
            try await engine.startEngineIfNeeded()
            if globalSpeedLimitMBps > 0 {
                try? await engine.setGlobalSpeedLimit(bytesPerSec: Int64(globalSpeedLimitMBps) * 1_000_000)
            }
            let effectiveURL = try await resolveDownloadURLIfNeeded(resolved.downloadURL)
            let gid = try await engine.addTask(
                jobID: jobID,
                attemptID: attemptID,
                url: effectiveURL,
                stagingDirectory: stagingDir,
                fileName: safeName,
                maxConnections: job.maxConnections
            )
            if let idx = jobs.firstIndex(where: { $0.id == jobID }) {
                jobs[idx].engineTaskID = gid
                jobs[idx].state = .downloading
                job = jobs[idx]
                await store.save(job)
            }
            engineStatusMessage = "aria2c 运行中"
        } catch {
            let safeError = RedactedLog.sanitize(error.localizedDescription)
            if let idx = jobs.firstIndex(where: { $0.id == jobID }) {
                jobs[idx].state = .failed
                jobs[idx].lastError = safeError
                job = jobs[idx]
                await store.save(job)
            }
            engineStatusMessage = safeError
        }

        await publishSnapshot(force: true)
        return job
    }

    func addHuggingFaceBatch(
        repository: HFResolvedRepository,
        files: [HFRepoFile],
        destinationDirectory: String,
        maxConnections: Int
    ) async -> [DownloadJob] {
        guard !files.isEmpty else { return [] }
        let groupID = UUID()
        let shortCommit = String(repository.commitSHA.prefix(8))
        let groupName = "\(repository.repoID) @ \(shortCommit)"

        var created: [DownloadJob] = []
        for file in files {
            if let job = try? await addDownload(
                urlString: file.downloadURL.absoluteString,
                destinationDirectory: destinationDirectory,
                maxConnections: maxConnections,
                expectedSHA256: file.expectedSHA256,
                groupID: groupID,
                groupName: groupName,
                repoID: repository.repoID,
                revisionCommit: repository.commitSHA,
                totalBytes: file.sizeBytes > 0 ? file.sizeBytes : nil,
                suggestedFileName: file.fileName
            ) {
                created.append(job)
            }
        }
        return created
    }

    func togglePause(jobID: UUID) async {
        guard let idx = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        let job = jobs[idx]
        if job.state == .downloading || job.state == .queued || job.state == .probing {
            await pauseJob(at: idx)
        } else if job.state == .paused || job.state == .failed || job.state == .diskFull || job.state == .cancelled {
            await resumeJob(at: idx)
        }
    }

    func toggleAll() async {
        let hasActive = jobs.contains(where: { $0.state == .downloading || $0.state == .queued || $0.state == .probing })
        for idx in jobs.indices {
            if hasActive {
                if jobs[idx].state == .downloading || jobs[idx].state == .queued || jobs[idx].state == .probing {
                    await pauseJob(at: idx)
                }
            } else {
                if jobs[idx].state == .paused || jobs[idx].state == .failed || jobs[idx].state == .diskFull {
                    await resumeJob(at: idx)
                }
            }
        }
    }

    /// Invoked after macOS wakes from sleep to verify aria2c health and resume interrupted transfers.
    func handleSystemWake() async {
        let activeIndices = jobs.indices.filter { jobs[$0].state == .downloading || jobs[$0].state == .queued }
        guard !activeIndices.isEmpty else { return }

        if await engine.isRunning() {
            await pollActiveTasks()
            return
        }

        RedactedLog.info("System woke from sleep; recovering \(activeIndices.count) interrupted transfer(s)")
        for idx in activeIndices {
            jobs[idx].engineTaskID = nil
            await resumeJob(at: idx)
        }
    }

    func removeJob(jobID: UUID, deleteFiles: Bool) async {
        guard let idx = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        let job = jobs[idx]
        if let gid = job.engineTaskID {
            try? await engine.remove(engineTaskID: gid)
        }
        if deleteFiles {
            if let staging = job.stagingPath {
                try? FileManager.default.removeItem(atPath: staging)
                try? FileManager.default.removeItem(atPath: staging + ".aria2")
            }
            let finalPath = URL(fileURLWithPath: job.destinationDirectory).appendingPathComponent(job.fileName).path
            if job.state == .completed {
                try? FileManager.default.removeItem(atPath: finalPath)
            }
        }
        jobs.remove(at: idx)
        await store.delete(id: jobID)
        await publishSnapshot(force: true)
    }

    // MARK: - Internal Operations

    private func pauseJob(at idx: Int) async {
        guard idx < jobs.count else { return }
        let jobID = jobs[idx].id
        let gid = jobs[idx].engineTaskID
        // Rotate attemptID so any in-flight optimistic resume/probe knows the user paused
        jobs[idx].attemptID = UUID()
        jobs[idx].state = .paused
        jobs[idx].speedBytesPerSec = 0
        jobs[idx].connections = 0
        await store.save(jobs[idx])
        await publishSnapshot(force: true)

        if let gid {
            try? await engine.pause(engineTaskID: gid)
        }
        if let currentIdx = jobs.firstIndex(where: { $0.id == jobID }), jobs[currentIdx].state == .paused {
            await store.save(jobs[currentIdx])
        }
    }

    private func resolveDownloadURLIfNeeded(_ stableURL: URL) async throws -> URL {
        guard HuggingFaceHubClient.isHuggingFaceHost(stableURL),
              let token = CredentialStore.loadHuggingFaceToken() else {
            return stableURL
        }
        return try await hfClient.resolveAuthorizedDownloadURL(for: stableURL, token: token)
    }

    private func resumeJob(at idx: Int) async {
        guard idx < jobs.count else { return }
        let job = jobs[idx]
        let jobID = job.id
        let wasPaused = (job.state == .paused)
        let existingGID = job.engineTaskID

        let destURL = URL(fileURLWithPath: job.destinationDirectory, isDirectory: true)
        if let diskCheck = DiskSpaceGuard.check(
            directory: destURL,
            totalBytes: job.totalBytes,
            completedBytes: job.completedBytes
        ), !diskCheck.isSufficient {
            jobs[idx].state = .diskFull
            jobs[idx].lastError = diskCheck.userMessage
            await store.save(jobs[idx])
            await publishSnapshot(force: true)
            return
        }

        // Optimistic UI update: switch immediately to .probing so the button flips to pause without waiting on RPC/network
        let newAttempt = UUID()
        jobs[idx].attemptID = newAttempt
        jobs[idx].lastError = nil
        jobs[idx].state = .probing
        jobs[idx].speedBytesPerSec = 0
        await publishSnapshot(force: true)

        // Try aria2.unpause first only when previously paused and GID is still live in current aria2 session.
        // For failed/diskFull/cancelled jobs (e.g. expired presigned URL), re-resolve from the stable URL instead.
        if wasPaused, let gid = existingGID {
            do {
                try await engine.resume(engineTaskID: gid)
                guard let currentIdx = jobs.firstIndex(where: { $0.id == jobID }),
                      jobs[currentIdx].attemptID == newAttempt else {
                    try? await engine.pause(engineTaskID: gid)
                    return
                }
                jobs[currentIdx].state = .downloading
                await store.save(jobs[currentIdx])
                await publishSnapshot(force: true)
                return
            } catch {
                // GID expired (e.g., after app restart): fall through and re-submit with continue=true
            }
        }

        guard let stableURL = URL(string: job.urlString) else {
            if let currentIdx = jobs.firstIndex(where: { $0.id == jobID }),
               jobs[currentIdx].attemptID == newAttempt {
                jobs[currentIdx].state = .failed
                jobs[currentIdx].lastError = "无效的下载链接"
                await store.save(jobs[currentIdx])
                await publishSnapshot(force: true)
            }
            return
        }

        do {
            try await engine.startEngineIfNeeded()
            if globalSpeedLimitMBps > 0 {
                try? await engine.setGlobalSpeedLimit(bytesPerSec: Int64(globalSpeedLimitMBps) * 1_000_000)
            }
            let stagingDir = try FileVerifier.stagingDirectory(for: destURL)
            let effectiveURL = try await resolveDownloadURLIfNeeded(stableURL)

            // Re-check before submitting to aria2c in case the user paused/removed during probing
            guard let preSubmitIdx = jobs.firstIndex(where: { $0.id == jobID }),
                  jobs[preSubmitIdx].attemptID == newAttempt else {
                return
            }

            let gid = try await engine.addTask(
                jobID: jobID,
                attemptID: newAttempt,
                url: effectiveURL,
                stagingDirectory: stagingDir,
                fileName: job.fileName,
                maxConnections: job.maxConnections
            )

            guard let currentIdx = jobs.firstIndex(where: { $0.id == jobID }),
                  jobs[currentIdx].attemptID == newAttempt else {
                try? await engine.pause(engineTaskID: gid)
                return
            }

            jobs[currentIdx].engineTaskID = gid
            jobs[currentIdx].state = .downloading
            jobs[currentIdx].speedBytesPerSec = 0
            await store.save(jobs[currentIdx])
            engineStatusMessage = "aria2c 运行中"
        } catch {
            guard let currentIdx = jobs.firstIndex(where: { $0.id == jobID }),
                  jobs[currentIdx].attemptID == newAttempt else {
                return
            }
            if DiskSpaceGuard.isDiskFullSystemError(error) {
                jobs[currentIdx].state = .diskFull
                jobs[currentIdx].lastError = "目标磁盘空间不足，已保留断点文件，清理空间后可点击继续。"
            } else {
                jobs[currentIdx].state = .failed
                jobs[currentIdx].lastError = RedactedLog.sanitize(error.localizedDescription)
            }
            await store.save(jobs[currentIdx])
        }
        await publishSnapshot(force: true)
    }

    private func startPollingLoop() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self else { break }
                await self.pollActiveTasks()
            }
        }
    }

    private func pollActiveTasks() async {
        let activeSnapshot = jobs.filter {
            ($0.state == .downloading || $0.state == .queued) && $0.engineTaskID != nil
        }
        guard !activeSnapshot.isEmpty else { return }

        var changed = false
        for job in activeSnapshot {
            guard let gid = job.engineTaskID else { continue }
            do {
                let event = try await engine.pollStatus(jobID: job.id, attemptID: job.attemptID, engineTaskID: gid)
                await apply(event: event)
                changed = true
            } catch {
                // Transient RPC error; ignore single poll miss unless engine died
            }
        }

        if changed {
            await publishSnapshot(force: false)
        }
    }

    private func apply(event: TransferEvent) async {
        guard let idx = jobs.firstIndex(where: { $0.id == event.jobID }) else { return }
        // Discard stale events from an older attemptID
        guard jobs[idx].attemptID == event.attemptID else { return }

        jobs[idx].completedBytes = event.completedBytes
        if let total = event.totalBytes {
            jobs[idx].totalBytes = total
        }
        jobs[idx].speedBytesPerSec = event.speedBytesPerSec
        jobs[idx].connections = event.connections
        if let bf = event.bitfieldHex {
            jobs[idx].bitfieldHex = bf
        }
        if let sp = event.stagingPath {
            jobs[idx].stagingPath = sp
        }

        // Append speed sample (MB/s) to 60-point ring buffer
        let mbps = event.speedBytesPerSec / 1_000_000.0
        if jobs[idx].speedHistory.count >= 60 {
            jobs[idx].speedHistory.removeFirst()
        }
        jobs[idx].speedHistory.append(mbps)

        if let newState = event.state {
            if newState == .verifying && jobs[idx].state != .verifying && jobs[idx].state != .completed {
                jobs[idx].state = .verifying
                jobs[idx].speedBytesPerSec = 0
                jobs[idx].connections = 0
                await store.save(jobs[idx])
                await publishSnapshot(force: true)
                await verifyAndDeliver(jobID: event.jobID, attemptID: event.attemptID)
            } else if newState == .diskFull {
                jobs[idx].state = .diskFull
                jobs[idx].speedBytesPerSec = 0
                jobs[idx].connections = 0
                jobs[idx].lastError = event.error ?? "磁盘空间不足，已保留断点文件，清理空间后可点击继续。"
                await store.save(jobs[idx])
                await publishSnapshot(force: true)
            } else if newState == .failed {
                jobs[idx].state = .failed
                jobs[idx].speedBytesPerSec = 0
                jobs[idx].connections = 0
                jobs[idx].lastError = event.error ?? "下载失败"
                await store.save(jobs[idx])
            } else if jobs[idx].state != .verifying && jobs[idx].state != .completed {
                jobs[idx].state = newState
            }
        }
    }

    private func verifyAndDeliver(jobID: UUID, attemptID: UUID) async {
        guard let idx = jobs.firstIndex(where: { $0.id == jobID }),
              jobs[idx].attemptID == attemptID else { return }

        let job = jobs[idx]
        guard let stagingPath = job.stagingPath else {
            jobs[idx].state = .failed
            jobs[idx].lastError = "未找到临时文件路径"
            await store.save(jobs[idx])
            await publishSnapshot(force: true)
            return
        }

        let stagingURL = URL(fileURLWithPath: stagingPath)
        let destDir = URL(fileURLWithPath: job.destinationDirectory, isDirectory: true)

        do {
            // Run streaming SHA-256 verification on a background detached task
            let expected = job.expectedSHA256
            let computedHash = try await Task.detached(priority: .utility) {
                try FileVerifier.computeSHA256(at: stagingURL)
            }.value

            if let expected, !expected.isEmpty, computedHash.lowercased() != expected.lowercased() {
                throw FileVerificationError.hashMismatch(expected: expected, actual: computedHash)
            }

            let finalURL = try FileVerifier.deliverFile(
                from: stagingURL,
                toDirectory: destDir,
                fileName: job.fileName,
                overwrite: false
            )

            // Clean up leftover .aria2 metadata and completed aria2 download result
            try? FileManager.default.removeItem(atPath: stagingPath + ".aria2")
            if let gid = job.engineTaskID {
                await engine.removeDownloadResult(engineTaskID: gid)
            }

            if let currentIdx = jobs.firstIndex(where: { $0.id == jobID }) {
                jobs[currentIdx].fileName = finalURL.lastPathComponent
                jobs[currentIdx].stagingPath = finalURL.path
                jobs[currentIdx].engineTaskID = nil
                jobs[currentIdx].bitfieldHex = nil
                jobs[currentIdx].state = .completed
                jobs[currentIdx].expectedSHA256 = computedHash
                jobs[currentIdx].verifiedAt = Date()
                jobs[currentIdx].speedBytesPerSec = 0
                jobs[currentIdx].connections = 0
                if let total = jobs[currentIdx].totalBytes {
                    jobs[currentIdx].completedBytes = total
                }
                await store.save(jobs[currentIdx])
            }
        } catch {
            if let currentIdx = jobs.firstIndex(where: { $0.id == jobID }) {
                if DiskSpaceGuard.isDiskFullSystemError(error) {
                    jobs[currentIdx].state = .diskFull
                    jobs[currentIdx].lastError = "目标磁盘空间不足，已保留临时文件，清理空间后可点击继续。"
                } else {
                    jobs[currentIdx].state = .failed
                    jobs[currentIdx].lastError = RedactedLog.sanitize(error.localizedDescription)
                }
                await store.save(jobs[currentIdx])
            }
        }

        await publishSnapshot(force: true)
    }

    private func publishSnapshot(force: Bool) async {
        let now = ContinuousClock.now
        if !force, now - lastSnapshotPush < .milliseconds(250) {
            return
        }
        lastSnapshotPush = now
        let snapshot = jobs
        let statusMsg = engineStatusMessage
        await onSnapshot?(snapshot, statusMsg)
    }
}
