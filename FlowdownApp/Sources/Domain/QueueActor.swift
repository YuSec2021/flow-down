import Foundation

/// Serial actor coordinating job state transitions, persistence, aria2 polling, and SHA-256 verification.
actor QueueActor {
    private let store: JobStore
    private let engine: Aria2Engine
    private var jobs: [DownloadJob] = []
    private var pollTask: Task<Void, Never>?
    private var lastSnapshotPush: ContinuousClock.Instant = .now
    private var onSnapshot: (@Sendable ([DownloadJob], String?) async -> Void)?
    private var globalSpeedLimitMBps: Int = 0
    private var engineStatusMessage: String?

    init(store: JobStore = JobStore(), engine: Aria2Engine = Aria2Engine()) {
        self.store = store
        self.engine = engine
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
        expectedSHA256: String?
    ) async throws -> DownloadJob {
        guard let rawURL = URL(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = rawURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw URLError(.badURL)
        }

        let resolved = HuggingFaceResolver.resolve(rawURL)
        let safeName = FileVerifier.sanitizeFilename(resolved.suggestedFileName)
        let expandedDir = (destinationDirectory as NSString).expandingTildeInPath
        let destURL = URL(fileURLWithPath: expandedDir, isDirectory: true)
        let stagingDir = try FileVerifier.stagingDirectory(for: destURL)

        let jobID = UUID()
        let attemptID = UUID()
        let cleanSHA = expectedSHA256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        var job = DownloadJob(
            id: jobID,
            engine: .aria2,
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
            totalBytes: nil,
            speedBytesPerSec: 0,
            connections: 0,
            maxConnections: max(1, min(16, maxConnections)),
            bitfieldHex: nil,
            expectedSHA256: (cleanSHA?.isEmpty == false) ? cleanSHA : nil,
            verifiedAt: nil,
            lastError: nil,
            createdAt: Date(),
            speedHistory: Array(repeating: 0, count: 60)
        )

        jobs.insert(job, at: 0)
        await store.save(job)
        await publishSnapshot(force: true)

        do {
            try await engine.startEngineIfNeeded()
            if globalSpeedLimitMBps > 0 {
                try? await engine.setGlobalSpeedLimit(bytesPerSec: Int64(globalSpeedLimitMBps) * 1_000_000)
            }
            let gid = try await engine.addTask(
                jobID: jobID,
                attemptID: attemptID,
                url: resolved.downloadURL,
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
            if let idx = jobs.firstIndex(where: { $0.id == jobID }) {
                jobs[idx].state = .failed
                jobs[idx].lastError = error.localizedDescription
                job = jobs[idx]
                await store.save(job)
            }
            engineStatusMessage = error.localizedDescription
        }

        await publishSnapshot(force: true)
        return job
    }

    func togglePause(jobID: UUID) async {
        guard let idx = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        let job = jobs[idx]
        if job.state == .downloading || job.state == .queued {
            await pauseJob(at: idx)
        } else if job.state == .paused || job.state == .failed || job.state == .cancelled {
            await resumeJob(at: idx)
        }
    }

    func toggleAll() async {
        let hasActive = jobs.contains(where: { $0.state == .downloading || $0.state == .queued })
        for idx in jobs.indices {
            if hasActive {
                if jobs[idx].state == .downloading || jobs[idx].state == .queued {
                    await pauseJob(at: idx)
                }
            } else {
                if jobs[idx].state == .paused || jobs[idx].state == .failed {
                    await resumeJob(at: idx)
                }
            }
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
        if let gid = jobs[idx].engineTaskID {
            try? await engine.pause(engineTaskID: gid)
        }
        jobs[idx].state = .paused
        jobs[idx].speedBytesPerSec = 0
        jobs[idx].connections = 0
        await store.save(jobs[idx])
        await publishSnapshot(force: true)
    }

    private func resumeJob(at idx: Int) async {
        guard idx < jobs.count else { return }
        let job = jobs[idx]
        jobs[idx].lastError = nil

        // Try aria2.unpause first if GID is still live in current aria2 session
        if let gid = job.engineTaskID {
            do {
                try await engine.resume(engineTaskID: gid)
                jobs[idx].state = .downloading
                await store.save(jobs[idx])
                await publishSnapshot(force: true)
                return
            } catch {
                // GID expired (e.g., after app restart): re-submit with continue=true
            }
        }

        guard let url = URL(string: job.urlString) else { return }
        let destURL = URL(fileURLWithPath: job.destinationDirectory, isDirectory: true)
        do {
            let stagingDir = try FileVerifier.stagingDirectory(for: destURL)
            let newAttempt = UUID()
            let gid = try await engine.addTask(
                jobID: job.id,
                attemptID: newAttempt,
                url: url,
                stagingDirectory: stagingDir,
                fileName: job.fileName,
                maxConnections: job.maxConnections
            )
            jobs[idx].attemptID = newAttempt
            jobs[idx].engineTaskID = gid
            jobs[idx].state = .downloading
            jobs[idx].speedBytesPerSec = 0
            await store.save(jobs[idx])
            engineStatusMessage = "aria2c 运行中"
        } catch {
            jobs[idx].state = .failed
            jobs[idx].lastError = error.localizedDescription
            await store.save(jobs[idx])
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

            // Clean up leftover .aria2 metadata if any
            try? FileManager.default.removeItem(atPath: stagingPath + ".aria2")

            if let currentIdx = jobs.firstIndex(where: { $0.id == jobID }) {
                jobs[currentIdx].fileName = finalURL.lastPathComponent
                jobs[currentIdx].stagingPath = finalURL.path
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
                jobs[currentIdx].state = .failed
                jobs[currentIdx].lastError = error.localizedDescription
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
