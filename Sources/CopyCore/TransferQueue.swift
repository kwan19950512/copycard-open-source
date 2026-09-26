import Foundation

public actor TransferQueue {
    private var jobs: [TransferJob]
    private let store: JobStore
    private let inspect: (URL) throws -> VolumeInfo
    private var progress: [UUID: CopyProgress] = [:]
    private var controls: [UUID: TransferControl] = [:]
    private var runners: [UUID: Task<Void, Never>] = [:]
    private var subscribers: [UUID: AsyncStream<QueueSnapshot>.Continuation] = [:]
    private var persistenceError: String?
    private var maximumConcurrent = 2
    private var allowSharedDevice = false
    public init(store: JobStore, inspect: @escaping (URL) throws -> VolumeInfo = VolumeInspector().inspect) throws {
        self.store = store; self.inspect = inspect; jobs = try store.load()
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
    public func start(ids: [UUID]) throws {
        guard persistenceError == nil else { throw CopyProblem.invalid(persistenceError!) }
        let batch = UUID()
        for i in jobs.indices where ids.contains(jobs[i].id) && runners[jobs[i].id] == nil && jobs[i].state != .completed {
            jobs[i].state = .queued; jobs[i].batchID = batch; jobs[i].message = nil
        }
        try persist(); pump()
    }
    public func pause(id: UUID) throws {
        if let control = controls[id] { control.pause() }
        else if let i = jobs.firstIndex(where: { $0.id == id }), jobs[i].state != .completed { jobs[i].state = .paused }
        try persist()
    }
    public func cancel(id: UUID) throws {
        if let control = controls[id] { control.cancel() }
        else if let i = jobs.firstIndex(where: { $0.id == id }), jobs[i].state != .completed { jobs[i].state = .cancelled }
        try persist()
    }
    public func retry(id: UUID) throws { try start(ids: [id]) }
    public func replacePending(_ job: TransferJob) throws {
        guard let i = jobs.firstIndex(where: { $0.id == job.id }), runners[job.id] == nil else { throw CopyProblem.invalid("请先暂停任务再修改目标") }
        jobs[i] = job; jobs[i].state = .pending; try persist()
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
        maximumConcurrent = min(8, max(1, limit)); self.allowSharedDevice = allowSharedDevice; pump()
    }
    public func pauseAllAndWait() async throws {
        for i in jobs.indices where jobs[i].state == .queued { jobs[i].state = .paused }
        for control in controls.values { control.pause() }
        let running = Array(runners.values)
        for task in running { await task.value }
        try persist()
    }
    private func pump() {
        guard persistenceError == nil else { return }
        let active = jobs.filter { runners[$0.id] != nil }
        for id in DeviceScheduler.eligibleJobs(jobs: jobs, active: active, limit: maximumConcurrent, allowSharedDevice: allowSharedDevice) {
            guard let i = jobs.firstIndex(where: { $0.id == id }) else { continue }
            let control = TransferControl(); controls[id] = control
            jobs[i].state = .running
            do { try persist() } catch { jobs[i].state = .paused; controls[id] = nil; return }
            runners[id] = Task { await self.run(id: id, control: control) }
        }
    }
    private func run(id: UUID, control: TransferControl) async {
        defer { runners[id] = nil; controls[id] = nil; progress[id] = nil; emit(); pump() }
        guard let initial = jobs.first(where: { $0.id == id }) else { return }
        do {
            // Older pre-release snapshots have no anchor; require explicit retarget instead of trusting them.
            guard let anchor = initial.destinationAnchor else { throw CopyProblem.invalid("旧任务缺少目录身份记录，请更换目标并重新确认") }
            try anchor.validate()
            let currentTarget = try inspect(initial.destination)
            guard currentTarget.id == initial.destinationVolume.id else { throw CopyProblem.invalid("目标设备与原任务不一致，请重新定位") }
            for selection in initial.manifest.selections {
                let current = try inspect(selection.root)
                guard initial.manifest.volumes.contains(where: { $0.id == current.id }), !current.id.hasPrefix("unverified-") else {
                    throw CopyProblem.invalid("来源设备身份无法确认，请重新选择")
                }
            }
            let reserved = try Preflight.reservedBytes(jobs: jobs, volumeID: initial.destinationVolume.id, excluding: id)
            let preflight = try Preflight(inspect: inspect).check(manifest: initial.manifest, destination: initial.destination, reservedBytes: reserved)
            guard preflight.canStart else { throw CopyProblem.invalid(preflight.blockers.joined(separator: "；")) }
            let engine = CopyEngine()
            var processedBytes: Int64 = 0, verifiedFiles = 0
            for entry in initial.manifest.entries {
                if let interruption = control.interruption {
                    try finish(id: id, state: interruption == .cancelled ? .cancelled : .paused); return
                }
                try jobs.first(where: { $0.id == id })?.destinationAnchor?.validate()
                let processedBefore = processedBytes, verifiedBefore = verifiedFiles
                let result = await engine.copy(entry: entry, destination: initial.destination, algorithm: initial.algorithm, control: control) { value in
                    let combined = value.inJob(completedBytes: processedBefore, totalBytes: initial.manifest.totalBytes, verifiedFiles: verifiedBefore, totalFiles: initial.manifest.fileCount)
                    Task { self.reportProgress(id: id, value: combined) }
                }
                processedBytes += entry.size
                if entry.kind == .file && result.status.verified { verifiedFiles += 1 }
                guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
                jobs[i].results[entry.id] = result
                if result.status.verified, let anchor = jobs[i].destinationAnchor {
                    try anchor.validate()
                    let current = try DestinationAnchor.capture(initial.destination)
                    if current.path != anchor.path { jobs[i].destinationAnchor = current }
                }
                try persist()
                if result.status == .paused || result.status == .cancelled {
                    try finish(id: id, state: result.status == .paused ? .paused : .cancelled); return
                }
                // Device loss/space failure ends this job; other independent jobs continue.
                if result.status == .failed {
                    try finish(id: id, state: .needsAttention, message: result.message); return
                }
            }
            guard let job = jobs.first(where: { $0.id == id }) else { return }
            let success = job.manifest.entries.allSatisfy { job.results[$0.id]?.status.verified == true }
            try finish(id: id, state: success ? .completed : .needsAttention)
        } catch {
            try? finish(id: id, state: .needsAttention, message: error.localizedDescription)
        }
    }
    private func finish(id: UUID, state: JobState, message: String? = nil) throws {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[i].state = state; jobs[i].message = message; try persist()
        if state == .completed || state == .needsAttention { try? regenerateReport(id: id) }
    }
    private var lastProgressEmission: [UUID: Date] = [:]
    private func reportProgress(id: UUID, value: CopyProgress) {
        guard runners[id] != nil else { return }
        progress[id] = value
        if Date().timeIntervalSince(lastProgressEmission[id] ?? .distantPast) >= 0.1 {
            lastProgressEmission[id] = Date(); emit()
        }
    }
}
