import Foundation
import Darwin

public actor TransferQueue {
    private var jobs: [TransferJob]
    private let store: JobStore
    private let storeLock: JobStoreLock
    private var closed = false
    private let inspect: (URL) throws -> VolumeInfo
    private var progress: [UUID: CopyProgress] = [:]
    private var controls: [UUID: TransferControl] = [:]
    private var runners: [UUID: Task<Void, Never>] = [:]
    private var subscribers: [UUID: AsyncStream<QueueSnapshot>.Continuation] = [:]
    private var persistenceError: String?
    private var maximumConcurrent = 2
    private var allowSharedDevice = false
    private var preparingJobs = Set<UUID>()
    private enum RunMode { case copy, skipVerified, verifyOnly, finishOnly, quickCheck }
    private var runModes: [UUID: RunMode] = [:]
    private var rescanRetries: [UUID: Int] = [:]
    public init(store: JobStore, inspect: @escaping (URL) throws -> VolumeInfo = VolumeInspector().inspect) throws {
        self.store = store; self.inspect = inspect; self.storeLock = try store.acquireLock(); jobs = try store.load()
        if try store.beginSession() {
            for i in jobs.indices where jobs[i].state == .completed || ([.paused, .needsAttention].contains(jobs[i].state) && !jobs[i].results.isEmpty) {
                if jobs[i].state == .completed { jobs[i].state = .needsAttention }
                jobs[i].requiresReverification = true; jobs[i].verificationStartedAt = nil
                jobs[i].message = "上次程序未正常退出：此前校验记录仅为历史结果，请手动继续重新核验目标文件。旧报告不是中断后的重新确认。"
            }
            try store.save(jobs)
        }
    }
    public func snapshot() -> QueueSnapshot { QueueSnapshot(jobs: jobs, progress: progress, persistenceError: persistenceError) }
    public func updates() -> AsyncStream<QueueSnapshot> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            subscribers[id] = continuation
            continuation.yield(snapshot())
            continuation.onTermination = { _ in Task { await self.unsubscribe(id) } }
        }
    }
    private func unsubscribe(_ id: UUID) { subscribers.removeValue(forKey: id) }
    private func emit() { let value = snapshot(); for s in subscribers.values { s.yield(value) } }
    private func persist() throws {
        guard !closed else { throw CopyProblem.invalid("任务库会话已关闭，请重新打开 App。") }
        do { try store.save(jobs); persistenceError = nil }
        catch {
            persistenceError = "无法保存任务进度：\(error.localizedDescription)"
            for control in controls.values { control.pause() }
            emit(); throw error
        }
        emit()
    }
    public func enqueue(_ job: TransferJob) throws {
        guard persistenceError == nil else { throw CopyProblem.invalid(persistenceError!) }
        guard !jobs.contains(where: { $0.id == job.id }) else { throw CopyProblem.invalid("任务已存在") }
        var pending = job; pending.state = .pending
        if pending.destinationAnchor == nil { pending.destinationAnchor = try DestinationAnchor.capture(pending.destination) }
        jobs.append(pending)
        do { try persist() } catch { jobs.removeAll { $0.id == job.id }; throw error }
    }
    public func enqueueBatch(_ batch: [TransferJob]) throws {
        guard persistenceError == nil else { throw CopyProblem.invalid(persistenceError!) }
        let ids = batch.map(\.id)
        guard Set(ids).count == ids.count, !jobs.contains(where: { ids.contains($0.id) }) else { throw CopyProblem.invalid("分组任务重复") }
        let previous = jobs
        let pending = try batch.map { job -> TransferJob in
            var pending = job; pending.state = .pending
            if pending.destinationAnchor == nil { pending.destinationAnchor = try DestinationAnchor.capture(pending.destination) }
            return pending
        }
        jobs.append(contentsOf: pending)
        do { try persist() } catch { jobs = previous; emit(); throw error }
    }
    public func enqueueValidatedBatch(_ batch: [TransferJob]) throws {
        try validateAdmission(batch, excluding: [])
        try enqueueBatch(batch)
    }
    private func validateAdmission(_ batch: [TransferJob], excluding: Set<UUID>) throws {
        let existing = jobs.filter { !excluding.contains($0.id) }
        for (destination, group) in Dictionary(grouping: batch, by: \.destination) {
            let job = group[0]
            let volume = try inspect(job.destination)
            guard group.allSatisfy({ $0.destinationVolume.id == volume.id }) else { throw CopyProblem.invalid("目标设备已变化，请重新检查目标") }
            let peers = batch.filter { $0.destination != destination && $0.destinationVolume.id == volume.id }
            var reserved = try Preflight.reservedBytes(jobs: existing, volumeID: volume.id)
            for peer in peers {
                let (sum, overflow) = reserved.addingReportingOverflow(try Preflight.remainingWriteBytes(manifest: peer.manifest, destination: peer.destination,
                                                                                                         prefixOnConflict: peer.effectiveCollisionPolicy == .prefix,
                                                                                                         verifiedEntryIDs: peer.confirmedVerifiedEntryIDs,
                                                                                                         verifiedTargetPaths: peer.verifiedTargetPaths))
                guard !overflow else { throw CopyProblem.invalid("批次容量超出可计算范围") }; reserved = sum
            }
            let manifest = CopyManifest(selections: group.flatMap { $0.manifest.selections }, entries: group.flatMap { $0.manifest.entries }, volumes: group.flatMap { $0.manifest.volumes })
            var resumable: [UUID: Int64] = [:]
            for job in group { resumable.merge(Preflight.resumablePartialBytes(job: job)) { max($0, $1) } }
            let prefixOnConflict = group.contains { $0.effectiveCollisionPolicy == .prefix }
            let verified = Set(group.flatMap { $0.confirmedVerifiedEntryIDs })
            var verifiedTargets: [UUID: String] = [:]
            for job in group { for (key, value) in job.verifiedTargetPaths { verifiedTargets[key] = value } }
            let check = try Preflight(inspect: inspect).check(manifest: manifest, destination: destination, reservedBytes: reserved, resumableBytes: resumable,
                                                              prefixOnConflict: prefixOnConflict, verifiedEntryIDs: verified, verifiedTargetPaths: verifiedTargets)
            guard check.canStart else { throw CopyProblem.invalid(check.blockers.joined(separator: "；")) }
        }
    }
    public func start(ids: [UUID], skipVerified: Bool = false) throws {
        guard persistenceError == nil else { throw CopyProblem.invalid(persistenceError!) }
        let batch = UUID()
        for i in jobs.indices where ids.contains(jobs[i].id) && runners[jobs[i].id] == nil && jobs[i].state != .completed {
            jobs[i].state = .queued; jobs[i].batchID = batch; jobs[i].message = nil; jobs[i].endedAt = nil
            runModes[jobs[i].id] = skipVerified ? .skipVerified : .copy
        }
        try persist(); pump()
    }
    /// Re-reads both source and target for every file of a finished task and appends a new report.
    public func reverify(id: UUID) throws {
        guard persistenceError == nil else { throw CopyProblem.invalid(persistenceError!) }
        guard let i = jobs.firstIndex(where: { $0.id == id }), runners[id] == nil,
              [.completed, .needsAttention, .paused, .cancelled].contains(jobs[i].state) else {
            throw CopyProblem.invalid("当前状态不能重新校验，请先停止任务")
        }
        jobs[i].state = .queued; jobs[i].batchID = UUID(); jobs[i].message = "准备重新校验…"; jobs[i].endedAt = nil
        runModes[id] = .verifyOnly
        try persist(); pump()
    }
    /// Finish immediately by trusting results of already verified entries; no re-reading of existing files.
    public func finishOnly(id: UUID) throws {
        guard persistenceError == nil else { throw CopyProblem.invalid(persistenceError!) }
        guard let i = jobs.firstIndex(where: { $0.id == id }), runners[id] == nil,
              [.paused, .needsAttention, .cancelled].contains(jobs[i].state) else {
            throw CopyProblem.invalid("当前状态不能直接完成，请先停止任务")
        }
        jobs[i].state = .queued; jobs[i].batchID = UUID(); jobs[i].message = "准备直接完成…"; jobs[i].endedAt = nil
        runModes[id] = .finishOnly
        try persist(); pump()
    }
    /// Post-completion quick check: destination existence and size only, no content read.
    public func quickCheck(id: UUID) throws {
        guard persistenceError == nil else { throw CopyProblem.invalid(persistenceError!) }
        guard let i = jobs.firstIndex(where: { $0.id == id }), runners[id] == nil,
              [.completed, .needsAttention, .paused, .cancelled].contains(jobs[i].state) else {
            throw CopyProblem.invalid("当前状态不能快速复核，请先停止任务")
        }
        jobs[i].state = .queued; jobs[i].batchID = UUID(); jobs[i].message = "准备快速复核…"; jobs[i].endedAt = nil
        runModes[id] = .quickCheck
        try persist(); pump()
    }
    /// Task-level algorithm choice is allowed only before the first byte is written.
    public func setAlgorithm(id: UUID, algorithm: HashAlgorithm) throws {
        guard persistenceError == nil else { throw CopyProblem.invalid(persistenceError!) }
        guard let i = jobs.firstIndex(where: { $0.id == id }), runners[id] == nil, jobs[i].state == .pending else {
            throw CopyProblem.invalid("只能在任务开始前选择校验算法")
        }
        jobs[i].algorithm = algorithm; try persist()
    }
    /// Choose how same-name files with different content are handled before the task starts.
    public func setCollisionPolicy(id: UUID, policy: CollisionPolicy) throws {
        guard persistenceError == nil else { throw CopyProblem.invalid(persistenceError!) }
        guard let i = jobs.firstIndex(where: { $0.id == id }), runners[id] == nil, jobs[i].state == .pending else {
            throw CopyProblem.invalid("只能在任务开始前选择同名文件处理方式")
        }
        jobs[i].collisionPolicy = policy; try persist()
    }
    /// Explicitly accept same-name files that differ and complete the task; original target files stay untouched.
    public func resolveConflicts(id: UUID) throws {
        guard persistenceError == nil else { throw CopyProblem.invalid(persistenceError!) }
        guard let i = jobs.firstIndex(where: { $0.id == id }), runners[id] == nil,
              [.needsAttention, .paused, .cancelled].contains(jobs[i].state) else {
            throw CopyProblem.invalid("请先停止任务，再忽略同名冲突")
        }
        let conflicts = jobs[i].manifest.entries.filter { jobs[i].results[$0.id]?.status == .conflict }
        guard !conflicts.isEmpty else { throw CopyProblem.invalid("没有需要忽略的同名冲突") }
        let unresolved = jobs[i].manifest.entries.filter { entry in
            guard let result = jobs[i].results[entry.id] else { return true }
            return !result.status.verified && result.status != .conflict
        }
        guard unresolved.isEmpty else { throw CopyProblem.invalid("还有其他未完成或未校验的文件，请先继续处理") }
        var excluded = jobs[i].excludedEntries ?? []
        for var entry in conflicts {
            entry.unsupportedReason = "你确认忽略同名冲突；目标原文件已保留，未复制、未校验"
            excluded.append(entry)
        }
        jobs[i].excludedEntries = excluded
        jobs[i].manifest.entries.removeAll { entry in conflicts.contains { $0.id == entry.id } }
        jobs[i].state = .completed
        jobs[i].message = "已忽略 \(conflicts.count) 个同名冲突；其余文件校验通过，目标原文件已保留。"
        jobs[i].endedAt = Date(); jobs[i].requiresReverification = false
        try persist()
        try? regenerateReport(id: id)
    }
    public func pause(id: UUID) throws {
        if let control = controls[id] { control.pause() }
        else if let i = jobs.firstIndex(where: { $0.id == id }), jobs[i].state != .completed { jobs[i].state = .paused }
        try persist()
    }
    public func cancel(id: UUID) throws {
        if let control = controls[id] { control.cancel() }
        else if let i = jobs.firstIndex(where: { $0.id == id }), jobs[i].state != .completed { jobs[i].state = .cancelled; jobs[i].endedAt = Date() }
        try persist()
    }
    public func retry(id: UUID) throws { try start(ids: [id]) }
    public func applyRescan(id: UUID, plan: RescanPlan) throws {
        guard persistenceError == nil else { throw CopyProblem.invalid(persistenceError!) }
        guard let i = jobs.firstIndex(where: { $0.id == id }), runners[id] == nil,
              [.needsAttention, .paused, .cancelled].contains(jobs[i].state), jobs[i].manifest.entries.map(\.id) == plan.originalIDs,
              jobs[i].destination.standardizedFileURL == plan.originalDestination else {
            throw CopyProblem.invalid("任务已变化，请重新扫描")
        }
        let previous = jobs[i]
        guard Set(previous.manifest.volumes.map(\.id)) == Set(plan.manifest.volumes.map(\.id)),
              !plan.manifest.volumes.contains(where: { $0.id.hasPrefix("unverified-") }) else { throw CopyProblem.invalid("来源磁盘身份变化，请重新选择") }
        try previous.destinationAnchor?.validate()
        guard previous.destinationAnchor != nil else { throw CopyProblem.invalid("任务缺少目标目录身份，请重新选择目标") }
        var updated = previous
        var nextManifest = plan.manifest
        if previous.adoptsSourceAdditions == false {
            // AI-grouped jobs keep their confirmed folder scope even after a manual rescan.
            let allowed = Set(previous.manifest.entries.map { $0.sourceURL.standardizedFileURL.path + "\0" + $0.relativePath })
            nextManifest.entries = nextManifest.entries.filter { allowed.contains($0.sourceURL.standardizedFileURL.path + "\0" + $0.relativePath) }
        }
        updated.manifest = nextManifest
        let retained = Set(nextManifest.entries.map(\.id))
        updated.results = previous.results.filter { retained.contains($0.key) }
        updated.requiresReverification = true; updated.verificationStartedAt = nil
        updated.state = .pending; updated.message = nil; updated.endedAt = nil
        updated.reportStatus = .pending; updated.reportPaths = []; updated.reportMessage = nil
        try validateAdmission([updated], excluding: [id])
        jobs[i] = updated
        do { try persist() } catch { jobs[i] = previous; emit(); throw error }
    }
    public func clearTask(id: UUID) throws {
        guard persistenceError == nil else { throw CopyProblem.invalid(persistenceError!) }
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        guard runners[id] == nil, jobs[index].state != .running, jobs[index].state != .queued else {
            throw CopyProblem.invalid("请先暂停或取消任务，再清除记录；文件不会被删除")
        }
        let previous = jobs
        jobs.remove(at: index)
        do { try persist() } catch { jobs = previous; emit(); throw error }
    }
    public func excludeProblem(jobID: UUID, entryID: UUID) throws {
        guard persistenceError == nil else { throw CopyProblem.invalid(persistenceError!) }
        guard let i = jobs.firstIndex(where: { $0.id == jobID }), runners[jobID] == nil,
              [.needsAttention, .paused, .cancelled].contains(jobs[i].state),
              let entry = jobs[i].manifest.entries.first(where: { $0.id == entryID && $0.kind == .file }),
              let result = jobs[i].results[entryID], !result.status.verified else {
            throw CopyProblem.invalid("只能排除已停止任务中的待处理文件")
        }
        let previous = jobs[i]
        var excluded = entry; excluded.unsupportedReason = "用户明确排除，未复制、未校验"
        jobs[i].excludedEntries = (jobs[i].excludedEntries ?? []) + [excluded]
        jobs[i].manifest.entries.removeAll { $0.id == entryID }
        jobs[i].results.removeValue(forKey: entryID)
        jobs[i].requiresReverification = true; jobs[i].verificationStartedAt = nil
        jobs[i].state = .pending; jobs[i].message = nil; jobs[i].endedAt = nil
        jobs[i].reportStatus = .pending; jobs[i].reportPaths = []; jobs[i].reportMessage = nil
        do { try persist() } catch { jobs[i] = previous; emit(); throw error }
    }
    public func replacePending(_ job: TransferJob) throws {
        guard let i = jobs.firstIndex(where: { $0.id == job.id }), runners[job.id] == nil else { throw CopyProblem.invalid("请先暂停任务再修改目标") }
        try validateAdmission([job], excluding: [job.id])
        let previous = jobs[i]
        jobs[i] = job; jobs[i].state = .pending
        do { try persist() } catch { jobs[i] = previous; emit(); throw error }
    }
    public func regenerateReport(id: UUID) throws {
        guard let i = jobs.firstIndex(where: { $0.id == id }), jobs[i].state != .running else { return }
        do {
            guard let anchor = jobs[i].destinationAnchor else { throw CopyProblem.invalid("旧任务缺少目录身份，不能直接向目标补存报告") }
            try anchor.validate()
            let currentTarget = try inspect(jobs[i].destination)
            guard currentTarget.id == jobs[i].destinationVolume.id, !currentTarget.id.hasPrefix("unverified-") else {
                throw CopyProblem.invalid("目标设备身份已变化，报告仅保留在本机任务记录中")
            }
            let paths = try ReportWriter().write(job: jobs[i], directory: jobs[i].destination)
            jobs[i].reportPaths = paths.all; jobs[i].reportStatus = .saved; jobs[i].reportMessage = nil
            try persist()
        } catch {
            jobs[i].reportStatus = .failed; jobs[i].reportMessage = error.localizedDescription
            try? persist(); throw error
        }
    }
    public func reorder(ids: [UUID]) throws {
        guard ids.count == jobs.count, Set(ids) == Set(jobs.map(\.id)) else { throw CopyProblem.invalid("队列顺序无效") }
        let byID = Dictionary(uniqueKeysWithValues: jobs.map { ($0.id, $0) })
        jobs = ids.compactMap { byID[$0] }; try persist(); pump()
    }
    public func configureConcurrency(limit: Int, allowSharedDevice: Bool) {
        maximumConcurrent = min(2, max(1, limit)); self.allowSharedDevice = allowSharedDevice; pump()
    }
    public func pauseAllAndWait() async throws {
        for i in jobs.indices where jobs[i].state == .queued { jobs[i].state = .paused }
        for control in controls.values { control.pause() }
        let running = Array(runners.values)
        for task in running { await task.value }
        try persist()
    }
    public func closeSession() async throws {
        guard !closed else { return }
        try await pauseAllAndWait()
        try store.endSession()
        closed = true
        storeLock.release()
    }
    private func pump() {
        guard persistenceError == nil else { return }
        let active = jobs.filter { runners[$0.id] != nil }
        for id in DeviceScheduler.eligibleJobs(jobs: jobs, active: active, limit: maximumConcurrent, allowSharedDevice: allowSharedDevice) {
            guard let i = jobs.firstIndex(where: { $0.id == id }) else { continue }
            let control = TransferControl(); controls[id] = control
            jobs[i].state = .running
            // The queued state is already durable; running jobs are persisted again before any file write.
            // After an interruption both states restore as paused, so a second full-store sync here adds no recovery value.
            emit()
            let mode = runModes[id] ?? .copy
            runners[id] = Task { await self.run(id: id, control: control, mode: mode) }
        }
    }
    private func run(id: UUID, control: TransferControl, mode: RunMode) async {
        defer { preparingJobs.remove(id); runners[id] = nil; controls[id] = nil; progress[id] = nil; rateSamples[id] = nil; lastProgressEmission[id] = nil; emit(); pump() }
        guard let initial = jobs.first(where: { $0.id == id }) else { return }
        runModes[id] = nil
        let manifestTotalBytes = initial.manifest.totalBytes
        let manifestFileCount = initial.manifest.fileCount
        do {
            preparingJobs.insert(id)
            if let i = jobs.firstIndex(where: { $0.id == id }) {
                switch mode {
                case .verifyOnly: jobs[i].message = "正在检查来源与目标设备…"
                case .quickCheck: jobs[i].message = "正在检查目标设备…"
                case .finishOnly: jobs[i].message = "正在准备直接完成…"
                default: jobs[i].message = "正在检查来源设备…"
                }
                emit()
            }
            let active = jobs.filter { $0.state == .running }, inspectVolume = inspect
            try await Task.detached {
                switch mode {
                case .verifyOnly, .quickCheck:
                    try StartupPreparation.validateIdentity(job: initial, inspect: inspectVolume, control: control) { stage in
                        Task { await self.reportPreparation(id: id, stage: stage) }
                    }
                default:
                    try StartupPreparation.check(job: initial, activeJobs: active, inspect: inspectVolume, control: control) { stage in
                        Task { await self.reportPreparation(id: id, stage: stage) }
                    }
                }
            }.value
            preparingJobs.remove(id)
            if let interruption = control.interruption {
                try finish(id: id, state: interruption == .cancelled ? .cancelled : .paused); return
            }
            if let i = jobs.firstIndex(where: { $0.id == id }) {
                if mode == .quickCheck {
                    jobs[i].message = "正在快速复核…"; emit()
                } else if mode == .finishOnly {
                    jobs[i].message = "正在按上次记录完成…"; emit()
                } else {
                    jobs[i].message = mode == .verifyOnly ? "正在重新校验…" : nil
                    jobs[i].requiresReverification = true; jobs[i].verificationStartedAt = Date(); try persist()
                }
            }
            // "Trust the record" mode must be instant: no per-file loop, no target access.
            if mode == .finishOnly {
                guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
                var job = jobs[i]
                let unresolved = job.manifest.entries.filter { job.results[$0.id]?.status.verified != true }
                let conflicts = unresolved.filter { job.results[$0.id]?.status == .conflict }
                if !conflicts.isEmpty, conflicts.count == unresolved.count,
                   conflicts.allSatisfy({ Self.isMacMetadata($0.relativePath) }) {
                    var excluded = job.excludedEntries ?? []
                    for var entry in conflicts {
                        entry.unsupportedReason = "macOS 系统元数据（如 .DS_Store）同名内容不同，已保留目标原文件；未复制、未校验"
                        excluded.append(entry)
                    }
                    job.excludedEntries = excluded
                    job.manifest.entries.removeAll { entry in conflicts.contains { $0.id == entry.id } }
                }
                job.requiresReverification = false
                jobs[i] = job
                if job.manifest.entries.allSatisfy({ job.results[$0.id]?.status.verified == true }) {
                    jobs[i].completedWithoutVerification = true
                    try persist()
                    try finish(id: id, state: .completed, message: nil, writeReport: false)
                } else {
                    try finish(id: id, state: .needsAttention, message: "仍有未完成的文件，请继续处理。")
                }
                return
            }
            let engine = CopyEngine()
            var processedBytes: Int64 = 0, verifiedFiles = 0
            var quickProblems: [String] = []
            var checkpoint = ProgressCheckpoint()
            for entry in initial.manifest.entries {
                if let interruption = control.interruption {
                    try finish(id: id, state: interruption == .cancelled ? .cancelled : .paused); return
                }
                // Fast resume: trust a previously verified entry but still require the target object to exist
                // with the same size. The UI labels this as a quick check, not a full read-back verification.
                if mode == .finishOnly, let previous = initial.results[entry.id], previous.status.verified {
                    processedBytes += entry.size
                    if entry.kind == .file { verifiedFiles += 1 }
                    let value = CopyProgress(phase: .checkingExisting, relativePath: entry.relativePath, bytes: entry.size, total: max(1, entry.size))
                        .inJob(completedBytes: processedBytes, totalBytes: manifestTotalBytes, verifiedFiles: verifiedFiles, totalFiles: manifestFileCount)
                    reportProgress(id: id, value: value)
                    continue
                }
                if mode == .quickCheck {
                    let targetRelative = initial.results[entry.id]?.targetRelativePath
                    let ok = Self.quickTargetMatches(entry, destination: initial.destination, relativePath: targetRelative)
                    processedBytes += entry.size
                    if entry.kind == .file { if ok { verifiedFiles += 1 } else { quickProblems.append(entry.relativePath) } }
                    else if !ok { quickProblems.append(entry.relativePath) }
                    if !ok, let i = jobs.firstIndex(where: { $0.id == id }) {
                        let message = entry.kind == .directory ? "快速复核：目标文件夹不存在" : "快速复核：目标文件不存在或大小不一致"
                        jobs[i].results[entry.id] = FileCopyResult(entryID: entry.id, status: .failed, message: message)
                    }
                    let value = CopyProgress(phase: .checkingExisting, relativePath: entry.relativePath, bytes: entry.size, total: max(1, entry.size))
                        .inJob(completedBytes: processedBytes, totalBytes: manifestTotalBytes, verifiedFiles: verifiedFiles, totalFiles: manifestFileCount)
                    reportProgress(id: id, value: value)
                    continue
                }
                if mode == .skipVerified, let previous = initial.results[entry.id], previous.status.verified,
                   Self.quickTargetMatches(entry, destination: initial.destination, relativePath: previous.targetRelativePath) {
                    if let i = jobs.firstIndex(where: { $0.id == id }) {
                        jobs[i].results[entry.id] = FileCopyResult(entryID: entry.id, status: previous.status, digest: previous.digest,
                                                                   message: previous.message, targetRelativePath: previous.targetRelativePath,
                                                                   contentVerifiedAt: previous.contentVerifiedAt ?? previous.completedAt)
                    }
                    processedBytes += entry.size
                    if entry.kind == .file { verifiedFiles += 1 }
                    let value = CopyProgress(phase: .checkingExisting, relativePath: entry.relativePath, bytes: entry.size, total: max(1, entry.size))
                        .inJob(completedBytes: processedBytes, totalBytes: manifestTotalBytes, verifiedFiles: verifiedFiles, totalFiles: manifestFileCount)
                    reportProgress(id: id, value: value)
                    if checkpoint.shouldSave(now: ProcessInfo.processInfo.systemUptime) { try persist() }
                    continue
                }
                try jobs.first(where: { $0.id == id })?.destinationAnchor?.validate()
                let processedBefore = processedBytes, verifiedBefore = verifiedFiles
                var result: FileCopyResult
                if mode == .verifyOnly {
                    let targetRelative = initial.results[entry.id]?.targetRelativePath
                    if entry.kind == .directory {
                        // Directory inodes can change across ExFAT remounts; children are the authoritative
                        // content comparison, so only require the source directory to still be a directory.
                        let sourceOK = (try? FileFingerprint.read(entry.sourceURL).0) == .directory
                        result = sourceOK && Self.quickTargetMatches(entry, destination: initial.destination)
                            ? FileCopyResult(entryID: entry.id, status: .directoryCreated)
                            : FileCopyResult(entryID: entry.id, status: .failed, message: "重新校验时目标文件夹不存在或来源目录已变化")
                    } else if !Self.targetFileExists(entry, destination: initial.destination, relativePath: targetRelative) {
                        result = FileCopyResult(entryID: entry.id, status: .failed, message: "重新校验时目标文件不存在")
                    } else {
                        var effective = entry
                        if let targetRelative { effective.relativePath = targetRelative }
                        result = await engine.copy(entry: effective, destination: initial.destination, algorithm: initial.algorithm, control: control, previousTemporaryName: nil) { value in
                            let combined = value.inJob(completedBytes: processedBefore, totalBytes: manifestTotalBytes, verifiedFiles: verifiedBefore, totalFiles: manifestFileCount)
                            Task { self.reportProgress(id: id, value: combined) }
                        }
                        if let targetRelative { result.targetRelativePath = targetRelative }
                    }
                } else {
                    result = await engine.copy(entry: entry, destination: initial.destination, algorithm: initial.algorithm, control: control, previousTemporaryName: initial.results[entry.id]?.temporaryName) { value in
                        let combined = value.inJob(completedBytes: processedBefore, totalBytes: manifestTotalBytes, verifiedFiles: verifiedBefore, totalFiles: manifestFileCount)
                        Task { self.reportProgress(id: id, value: combined) }
                    }
                }
                processedBytes += entry.size
                if entry.kind == .file && result.status.verified { verifiedFiles += 1 }
                // Preserve a previous prefixed attempt's target path and partial file name whenever a
                // non-verified result (conflict, pause while checking, cancel, or failure) overwrites it.
                if let previous = initial.results[entry.id], previous.targetRelativePath != nil,
                   !result.status.verified, result.targetRelativePath == nil {
                    result.targetRelativePath = previous.targetRelativePath
                    if result.temporaryName == nil { result.temporaryName = previous.temporaryName }
                }
                guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
                jobs[i].results[entry.id] = result
                if result.status.verified, let anchor = jobs[i].destinationAnchor {
                    try anchor.validate()
                    let current = try DestinationAnchor.capture(initial.destination)
                    if current.path != anchor.path { jobs[i].destinationAnchor = current }
                }
                if checkpoint.shouldSave(now: ProcessInfo.processInfo.systemUptime, urgent: [.paused, .cancelled, .failed].contains(result.status)) {
                    try persist()
                }
                if result.status == .paused || result.status == .cancelled {
                    try finish(id: id, state: result.status == .paused ? .paused : .cancelled, message: result.message); return
                }
                // Device loss/space failure ends this job; other independent jobs continue.
                if result.status == .failed {
                    if mode == .verifyOnly { continue }
                    try finish(id: id, state: .needsAttention, message: result.message); return
                }
            }
            if mode == .quickCheck, let job = jobs.first(where: { $0.id == id }) {
                let allVerified = job.manifest.entries.allSatisfy { job.results[$0.id]?.status.verified == true }
                let success = quickProblems.isEmpty && allVerified
                let checkedAt = Date()
                let message = success
                    ? "快速复核通过：\(job.manifest.fileCount) 个文件存在且大小一致（未读取内容）。"
                    : "快速复核未通过：\(quickProblems.count) 个目标文件不存在或大小不一致。"
                if let i = jobs.firstIndex(where: { $0.id == id }) {
                    jobs[i].lastQuickVerificationAt = checkedAt
                    jobs[i].completedWithoutVerification = false
                }
                try finish(id: id, state: success ? .completed : .needsAttention, message: message, writeReport: false)
                if let current = jobs.first(where: { $0.id == id }),
                   let url = try? ReportWriter().writeQuickCheck(job: current, checkedAt: checkedAt, problems: quickProblems),
                   let i = jobs.firstIndex(where: { $0.id == id }) {
                    jobs[i].reportPaths = [url] + jobs[i].reportPaths
                    try persist()
                }
                return
            }
            // Same-name collisions can be kept side by side by prefixing the incoming file with the
            // source volume name (for example "Untitled 1_"). Done after the main pass so the existing
            // file is never touched and a resumed task can reuse its previous prefixed target.
            if (mode == .copy || mode == .skipVerified), let snapshot = jobs.first(where: { $0.id == id }), snapshot.effectiveCollisionPolicy == .prefix {
                let conflicts = snapshot.manifest.entries.filter {
                    snapshot.confirmedResult(for: $0.id)?.status == .conflict && !Self.isMacMetadata($0.relativePath)
                }
                for entry in conflicts {
                    if let interruption = control.interruption {
                        try finish(id: id, state: interruption == .cancelled ? .cancelled : .paused); return
                    }
                    let prefix = Self.collisionPrefix(for: entry, manifest: snapshot.manifest)
                    guard let altPath = Self.alternateRelativePath(entry: entry, destination: snapshot.destination, prefix: prefix) else { continue }
                    var alt = entry; alt.relativePath = altPath
                    let priorTemp = snapshot.results[entry.id]?.temporaryName
                    let processedBefore = processedBytes, verifiedBefore = verifiedFiles
                    let result = await engine.copy(entry: alt, destination: snapshot.destination, algorithm: snapshot.algorithm,
                                                   control: control, previousTemporaryName: priorTemp) { value in
                        let combined = value.inJob(completedBytes: processedBefore, totalBytes: manifestTotalBytes, verifiedFiles: verifiedBefore, totalFiles: manifestFileCount)
                        Task { self.reportProgress(id: id, value: combined) }
                    }
                    processedBytes += entry.size
                    if result.status.verified { verifiedFiles += 1 }
                    guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
                    if result.status.verified {
                        var updated = result
                        updated.targetRelativePath = altPath
                        updated.message = "同名文件内容不同，已加来源前缀另存为 \(altPath)"
                        jobs[i].results[entry.id] = updated
                    }
                    if result.status == .paused || result.status == .cancelled {
                        // Keep the prefixed target path and partial-file name so a later resume can continue it.
                        var interrupted = result
                        interrupted.targetRelativePath = altPath
                        jobs[i].results[entry.id] = interrupted
                        try persist()
                        try finish(id: id, state: result.status == .paused ? .paused : .cancelled, message: result.message); return
                    }
                    if checkpoint.shouldSave(now: ProcessInfo.processInfo.systemUptime) { try persist() }
                }
                try persist()
            }
            // macOS metadata (for example .DS_Store) often differs between source and target; it must not
            // block an otherwise complete task. Keep target files untouched and record them as excluded.
            if let i = jobs.firstIndex(where: { $0.id == id }) {
                var job = jobs[i]
                let unresolved = job.manifest.entries.filter { job.confirmedResult(for: $0.id)?.status.verified != true }
                let conflicts = unresolved.filter { job.confirmedResult(for: $0.id)?.status == .conflict }
                if !conflicts.isEmpty, conflicts.count == unresolved.count,
                   conflicts.allSatisfy({ Self.isMacMetadata($0.relativePath) }) {
                    var excluded = job.excludedEntries ?? []
                    for var entry in conflicts {
                        entry.unsupportedReason = "macOS 系统元数据（如 .DS_Store）同名内容不同，已保留目标原文件；未复制、未校验"
                        excluded.append(entry)
                    }
                    job.excludedEntries = excluded
                    job.manifest.entries.removeAll { entry in conflicts.contains { $0.id == entry.id } }
                    jobs[i] = job
                    try persist()
                }
            }
            guard let job = jobs.first(where: { $0.id == id }) else { return }
            let unverified = job.manifest.entries.filter { job.confirmedResult(for: $0.id)?.status.verified != true }
            let success = unverified.isEmpty
            if success && job.excludedCount > 0 && job.manifest.fileCount == 0 {
                try finish(id: id, state: .needsAttention, message: "没有文件通过校验；\(job.excludedCount) 项未复制、未校验。")
                return
            }
            if success {
                if let i = jobs.firstIndex(where: { $0.id == id }) { jobs[i].completedWithoutVerification = false }
            }
            if success && mode == .verifyOnly {
                if let i = jobs.firstIndex(where: { $0.id == id }) { jobs[i].message = "正在确认来源是否新增素材…"; emit() }
                let current = try await Task.detached { try ManifestBuilder().build(job.manifest.selections) }.value
                if let interruption = control.interruption {
                    try finish(id: id, state: interruption == .cancelled ? .cancelled : .paused); return
                }
                let diff = SourceSnapshot.diff(original: job.manifest, current: current, excluded: job.excludedEntries ?? [])
                if !diff.added.isEmpty, jobs.first(where: { $0.id == id })?.adoptsSourceAdditions != false {
                    try finish(id: id, state: .needsAttention,
                               message: "原所选文件已重新校验一致；来源新增了 \(diff.added.count) 项，不在本次任务范围内，请重新扫描处理。")
                    return
                }
            }
            if success && mode != .verifyOnly {
                if let i = jobs.firstIndex(where: { $0.id == id }) { jobs[i].message = "正在复查来源是否新增、删除或变化…"; emit() }
                let current = try await Task.detached { try ManifestBuilder().build(job.manifest.selections) }.value
                if let interruption = control.interruption {
                    try finish(id: id, state: interruption == .cancelled ? .cancelled : .paused); return
                }
                let diff = SourceSnapshot.diff(original: job.manifest, current: current, excluded: job.excludedEntries ?? [])
                if diff.blocksCompletion {
                    var details: [String] = []
                    if diff.volumesChanged { details.append("来源磁盘身份发生变化") }
                    if !diff.removed.isEmpty { details.append("删除了 \(diff.removed.count) 项") }
                    if !diff.changed.isEmpty { details.append("更改了 \(diff.changed.count) 项") }
                    if !diff.added.isEmpty { details.append("新增了 \(diff.added.count) 项") }
                    try finish(id: id, state: .needsAttention, message: "来源在拷贝期间\(details.joined(separator: "、"))；本次不能标记全部完成，请重新扫描处理。")
                    return
                }
                if !diff.added.isEmpty, jobs.first(where: { $0.id == id })?.adoptsSourceAdditions != false {
                    // The selected source folders gained files after the initial scan (for example a card
                    // that finished mounting). Do not claim success with an incomplete copy: adopt the new
                    // entries, keep every verified result, and continue in a fresh run.
                    let attempts = rescanRetries[id, default: 0]
                    if attempts >= 2 {
                        try finish(id: id, state: .needsAttention, message: "来源在拷贝期间持续新增文件（共 \(diff.added.count) 项未复制）；请检查来源后重新扫描。")
                        return
                    }
                    guard let i = jobs.firstIndex(where: { $0.id == id }), let currentJob = jobs.first(where: { $0.id == id }) else { return }
                    let plan = try RescanPlan(job: currentJob, scanned: current)
                    jobs[i].manifest = plan.manifest
                    jobs[i].requiresReverification = true
                    jobs[i].verificationStartedAt = nil
                    jobs[i].state = .queued
                    jobs[i].endedAt = nil
                    jobs[i].message = "来源新增了 \(diff.added.count) 项，正在继续复制…"
                    rescanRetries[id] = attempts + 1
                    runModes[id] = .skipVerified
                    try persist(); emit()
                    return
                }
            }
            let message: String?
            if success {
                let prefixed = job.results.values.filter { $0.status.verified && $0.targetRelativePath != nil }.count
                if mode == .verifyOnly {
                    message = "重新校验完成：全部文件与来源一致"
                } else if prefixed > 0 {
                    message = "\(prefixed) 个同名文件已加来源前缀另存，原文件保留。"
                } else {
                    message = nil
                }
            } else {
                let failed = unverified.filter { job.confirmedResult(for: $0.id)?.status != .conflict }.count
                let conflicts = unverified.count - failed
                message = "\(mode == .verifyOnly ? "重新校验未通过" : "部分文件未通过校验")：\(failed) 个不一致或缺失，\(conflicts) 个同名冲突未覆盖。目标原文件未被删除。"
            }
            try finish(id: id, state: success ? .completed : .needsAttention, message: message)
        } catch {
            if let interruption = control.interruption {
                try? finish(id: id, state: interruption == .cancelled ? .cancelled : .paused); return
            }
            try? failWithoutTargetWrites(id: id, message: error.localizedDescription)
        }
    }
    private static func relativeTarget(_ entry: ManifestEntry, destination: URL) -> URL {
        destination.appendingPathComponent(entry.relativePath)
    }
    private static func quickTargetMatches(_ entry: ManifestEntry, destination: URL, relativePath: String? = nil) -> Bool {
        var info = stat()
        let url = relativePath.map { destination.appendingPathComponent($0) } ?? relativeTarget(entry, destination: destination)
        guard lstat(url.path, &info) == 0 else { return false }
        switch entry.kind {
        case .file: return info.st_mode & S_IFMT == S_IFREG && info.st_size == entry.fingerprint.size
        case .directory: return info.st_mode & S_IFMT == S_IFDIR
        case .unsupported: return false
        }
    }
    private static func targetFileExists(_ entry: ManifestEntry, destination: URL, relativePath: String? = nil) -> Bool {
        var info = stat()
        let url = relativePath.map { destination.appendingPathComponent($0) } ?? relativeTarget(entry, destination: destination)
        guard lstat(url.path, &info) == 0 else { return false }
        return info.st_mode & S_IFMT == S_IFREG
    }
    static func collisionPrefix(for entry: ManifestEntry, manifest: CopyManifest) -> String {
        let volume = manifest.volumes.first { PathSafety.contains($0.root, entry.sourceURL) } ?? manifest.volumes.first
        var name = volume?.name ?? ""
        if name.isEmpty { name = volume?.root.lastPathComponent ?? "来源" }
        name = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return name.isEmpty ? "来源_" : name + "_"
    }
    static func alternateRelativePath(entry: ManifestEntry, destination: URL, prefix: String) -> String? {
        let path = entry.relativePath as NSString
        let directory = path.deletingLastPathComponent
        let name = path.lastPathComponent
        for attempt in 1...100 {
            let candidateName = attempt == 1 ? prefix + name : prefix + name + " (\(attempt))"
            let candidate = directory.isEmpty ? candidateName : directory + "/" + candidateName
            guard (try? PathSafety.validateRelative(candidate)) != nil else { continue }
            if !FileManager.default.fileExists(atPath: destination.appendingPathComponent(candidate).path) { return candidate }
        }
        return nil
    }
    static func isMacMetadata(_ relativePath: String) -> Bool {
        let name = relativePath.split(separator: "/").last.map(String.init) ?? relativePath
        if name == ".DS_Store" || name.hasPrefix("._") { return true }
        return [".Spotlight-V100", ".fseventsd", ".Trashes", ".TemporaryItems", ".DocumentRevisions-V100"].contains(name)
    }
    private func finish(id: UUID, state: JobState, message: String? = nil, writeReport: Bool = true) throws {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        if [.completed, .needsAttention, .cancelled].contains(state) { rescanRetries[id] = nil }
        jobs[i].state = state; jobs[i].message = message
        if [.completed, .needsAttention, .cancelled].contains(state) { jobs[i].endedAt = Date() }
        try persist()
        if state == .completed { jobs[i].requiresReverification = false; try persist() }
        if writeReport && (state == .completed || state == .needsAttention) { try? regenerateReport(id: id) }
    }
    private func failWithoutTargetWrites(id: UUID, message: String) throws {
        // Preparation failures happen before any target file exists; do not create report files there.
        try finish(id: id, state: .needsAttention, message: message,
                   writeReport: !(jobs.first(where: { $0.id == id })?.results.isEmpty ?? true))
    }
    private var lastProgressEmission: [UUID: Date] = [:]
    private var rateSamples: [UUID: TransferRateEstimator] = [:]
    private func reportPreparation(id: UUID, stage: String) {
        guard preparingJobs.contains(id), let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[i].message = stage; emit()
    }
    private func reportProgress(id: UUID, value: CopyProgress) {
        guard runners[id] != nil else { return }
        let measured = rateSamples[id, default: TransferRateEstimator()].measure(value, at: ProcessInfo.processInfo.systemUptime)
        progress[id] = measured
        if Date().timeIntervalSince(lastProgressEmission[id] ?? .distantPast) >= 0.1 {
            lastProgressEmission[id] = Date(); emit()
        }
    }
}

struct ProgressCheckpoint {
    private var items = 0
    private var lastSave = ProcessInfo.processInfo.systemUptime
    mutating func shouldSave(now: TimeInterval, urgent: Bool = false) -> Bool {
        items += 1
        guard urgent || items >= 64 || now - lastSave >= 5 else { return false }
        items = 0; lastSave = now; return true
    }
}
