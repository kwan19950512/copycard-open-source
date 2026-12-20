import AppKit
import CopyCore

extension AppModel {
    func copySelection(_ browser: BrowserModel, pasteboard: NSPasteboard = .general) {
        guard !browser.selected.isEmpty, !acceptingDraft else { return }
        appendCopiedSources(Array(browser.selected))
        pasteboard.clearContents()
        if pasteboard.writeObjects(browser.selected.map { $0 as NSURL }) { copiedPasteboardChange = pasteboard.changeCount }
    }
    func appendCopiedSources(_ urls: [URL]) {
        guard !acceptingDraft else { return }
        var result: [URL] = []
        var roots = Set<String>()
        for url in urls.map(\.standardizedFileURL).sorted(by: { $0.path < $1.path }) {
            var ancestor = url; var covered = false
            while true {
                if roots.contains(ancestor.path) { covered = true; break }
                if ancestor.path == "/" || ancestor.path.isEmpty { break }
                let parent = ancestor.deletingLastPathComponent()
                if parent.path == ancestor.path { break }; ancestor = parent
            }
            if covered { continue }
            roots.insert(url.path); result.append(url)
        }
        guard !result.isEmpty else { return }
        if let existing = copiedBatches.first(where: { $0.sources == result }) { selectCopyBatch(existing.id); return }
        undoCopyBatches = []; notice = nil
        let batch = CopyShelfBatch(sources: result)
        copiedBatches.append(batch)
        selectCopyBatch(batch.id)
        Task {
            let bytes = try? await Task.detached { try ManifestBuilder().build(result.map { SourceSelection(root: $0) }).totalBytes }.value
            if let index = copiedBatches.firstIndex(where: { $0.id == batch.id }) {
                copiedBatches[index].bytes = bytes; copiedBatches[index].statisticsFailed = bytes == nil
                updateShelfStatistics()
            }
        }
        updateShelfStatistics()
    }
    func selectCopyBatch(_ id: UUID) {
        guard !preparing, !acceptingDraft, copiedBatches.contains(where: { $0.id == id }) else { return }
        if draft != nil && draftCopyBatchID == nil { error = "请先确认或取消当前预览；待拷贝批次已保留。"; return }
        let old = draftCopyBatchID, saved = draftJobs
        cancelDraft()
        if let old, let index = copiedBatches.firstIndex(where: { $0.id == old }) { copiedBatches[index].preview = saved }
        selectedCopyBatchID = id; draftCopyBatchID = id
        if let batch = copiedBatches.first(where: { $0.id == id }), !batch.preview.isEmpty {
            draft = batch.preview.first; additionalDrafts = Array(batch.preview.dropFirst()); recheckDraftSpace()
        }
    }
    func removeCopyBatch(_ id: UUID) {
        guard !preparing, !acceptingDraft else { return }
        if draftCopyBatchID == id { cancelDraft() }
        guard let removed = copiedBatches.first(where: { $0.id == id }) else { return }
        undoCopyBatches = [removed]
        copiedBatches.removeAll { $0.id == id }
        if selectedCopyBatchID == id { selectedCopyBatchID = nil; if let next = copiedBatches.first { selectCopyBatch(next.id) } }
        updateShelfStatistics()
        showNotice("已移除待拷贝批次 · ⌘Z 撤销")
    }
    func removeCopiedSource(_ url: URL) {
        guard !acceptingDraft else { return }
        for batch in copiedBatches where batch.sources.contains(url) { removeCopyBatch(batch.id) }
    }
    private func updateShelfStatistics() {
        copiedBytes = copiedBatches.allSatisfy { $0.bytes != nil } ? copiedBatches.reduce(0) { $0 + ($1.bytes ?? 0) } : nil
        copiedStatisticsFailed = copiedBatches.contains { $0.statisticsFailed }
    }
    func clearCopiedSelection(pasteboard: NSPasteboard = .general) {
        guard !preparing, !acceptingDraft else { return }
        cancelDraft()
        if !copiedBatches.isEmpty { undoCopyBatches = copiedBatches; showNotice("已清空待拷贝 · ⌘Z 撤销") }
        if pasteboard.changeCount == copiedPasteboardChange { pasteboard.clearContents() }
        copiedBatches = []; selectedCopyBatchID = nil; copiedPasteboardChange = -1; updateShelfStatistics()
    }
    func refreshClipboardSelection() {
        // App-owned multi-card shelf is independent of unrelated system clipboard changes.
    }
    func cancelDraft() {
        guard !acceptingDraft else { return }
        preparationID = UUID(); preparationTask?.cancel(); preparationTask = nil
        draft = nil; additionalDrafts = []; draftChecks = [:]; preflightID = UUID(); draftPreflight = nil; preparing = false
        if let id = draftCopyBatchID, let index = copiedBatches.firstIndex(where: { $0.id == id }) { copiedBatches[index].preview = [] }
        draftCopyBatchID = nil
    }
    func paste(into destination: URL) {
        let batch = copiedBatches.first { $0.id == selectedCopyBatchID }
        if !copiedBatches.isEmpty && batch == nil { error = "还没有可粘贴的拷贝批次：请先在来源选中文件并点『复制所选』，再到目标文件夹点『粘贴到这里』。"; return }
        let urls = batch?.sources ?? ((NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? [])
        guard !urls.isEmpty else { error = "剪贴板里没有文件，请先选择文件并复制"; return }
        guard !hasDraftActivity else { error = "当前批次已有预览，请确认、修改目标或取消预览。"; return }
        draftCopyBatchID = batch?.id
        prepare(sources: urls, destination: destination, enqueueWhenReady: true)
    }
    func prepare(sources: [URL], destination: URL, enqueueWhenReady: Bool = false) {
        guard !hasDraftActivity else { error = "已有一项拷贝预览，请先确认或取消，不会替换它。"; return }
        let normalized = sources.map(\.standardizedFileURL).sorted { $0.path < $1.path }
        draftCopyBatchID = copiedBatches.first(where: { $0.sources == normalized })?.id
        let token = UUID(); preparationID = token; preparationLabel = "正在准备拷贝预览，尚未写入文件…"; preparing = true; draft = nil; additionalDrafts = []; draftChecks = [:]; draftPreflight = nil
        preparationTask = Task {
            do {
                let algorithm = HashAlgorithm(rawValue: UserDefaults.standard.string(forKey: "hashAlgorithm") ?? "") ?? .xxh64
                let candidates = try await TransferActions().prepareBatch(sources: sources, destination: destination, algorithm: algorithm)
                guard token == preparationID, !Task.isCancelled else { return }
                draft = candidates.first; additionalDrafts = Array(candidates.dropFirst()); await refreshDraftPreflight()
            } catch { if token == preparationID { self.error = FileErrorMessage.describe(error) } }
            if token == preparationID {
                preparing = false; preparationTask = nil
                if enqueueWhenReady {
                    if draftPreflight?.canStart == true { acceptDraft(start: false) }
                    else if let check = draftPreflight { error = check.blockers.joined(separator: "\n") }
                }
            }
        }
    }
    func refreshDraftPreflight() async {
        let candidates = draftJobs
        guard !candidates.isEmpty else { return }
        let token = UUID(); preflightID = token
        let jobs = await queue?.snapshot().jobs ?? snapshot.jobs
        do {
            let checks = try await Task.detached { () -> [URL: PreflightResult] in
                var output: [URL: PreflightResult] = [:]
                let groups = Dictionary(grouping: candidates, by: \.destination)
                for (destination, group) in groups {
                    let first = group[0]
                    let manifest = CopyManifest(selections: group.flatMap { $0.manifest.selections }, entries: group.flatMap { $0.manifest.entries }, volumes: group.flatMap { $0.manifest.volumes })
                    var resumable: [UUID: Int64] = [:]
                    for job in group { resumable.merge(Preflight.resumablePartialBytes(job: job)) { max($0, $1) } }
                    let breakdown = try Preflight.reservedBreakdown(jobs: jobs.filter { job in !candidates.contains { $0.id == job.id } }, volumeID: first.destinationVolume.id)
                    let reserved = breakdown.bytes
                    let prefixOnConflict = group.contains { $0.effectiveCollisionPolicy == .prefix }
                    let verified = Set(group.flatMap { $0.confirmedVerifiedEntryIDs })
                    var verifiedTargets: [UUID: String] = [:]
                    for job in group { for (key, value) in job.verifiedTargetPaths { verifiedTargets[key] = value } }
                    var check = try Preflight().check(manifest: manifest, destination: destination, reservedBytes: reserved,
                                                      resumableBytes: resumable, reservedTasks: breakdown.tasks,
                                                      prefixOnConflict: prefixOnConflict, verifiedEntryIDs: verified, verifiedTargetPaths: verifiedTargets)
                    // Different target folders on the same volume still share available bytes.
                    let siblingBytes = try groups.filter { $0.key != destination && $0.value[0].destinationVolume.id == first.destinationVolume.id }.values.flatMap { $0 }.reduce(Int64(0)) { total, job in
                        let bytes = try Preflight.remainingWriteBytes(manifest: job.manifest, destination: job.destination,
                                                                      resumableBytes: Preflight.resumablePartialBytes(job: job),
                                                                      prefixOnConflict: job.effectiveCollisionPolicy == .prefix,
                                                                      verifiedEntryIDs: job.confirmedVerifiedEntryIDs,
                                                                      verifiedTargetPaths: job.verifiedTargetPaths)
                        let (sum, overflow) = total.addingReportingOverflow(bytes)
                        guard !overflow else { throw CopyProblem.invalid("批次容量超出可计算范围") }; return sum
                    }
                    let (allReserved, overflow) = reserved.addingReportingOverflow(siblingBytes)
                    guard !overflow else { throw CopyProblem.invalid("批次容量超出可计算范围") }
                    if siblingBytes > 0 { check = try Preflight().check(manifest: manifest, destination: destination, reservedBytes: allReserved,
                                                                         resumableBytes: resumable, reservedTasks: breakdown.tasks,
                                                                         prefixOnConflict: prefixOnConflict, verifiedEntryIDs: verified,
                                                                         verifiedTargetPaths: verifiedTargets) }
                    output[destination] = check
                }
                return output
            }.value
            guard preflightID == token, draftJobs.map(\.id) == candidates.map(\.id) else { return }
            draftChecks = checks
            var combined = checks.values.first!
            combined.blockers = checks.values.flatMap(\.blockers); combined.conflicts = checks.values.flatMap(\.conflicts)
            // A shortage on any target must keep the automatic re-check alive.
            combined.spaceShortfall = checks.values.reduce(0) { $0 + $1.spaceShortfall }
            draftPreflight = combined
        } catch {
            guard preflightID == token else { return }
            draftChecks = [:]
            draftPreflight = .failure("空间与路径检查失败，请重试：\(FileErrorMessage.describe(error))")
        }
    }
    func recheckDraftSpace() {
        guard draft != nil, !preparing, !acceptingDraft else { return }
        preparing = true; draftPreflight = nil; draftChecks = [:]
        refreshDiskCapacity()
        let token = UUID(); preparationID = token
        preparationTask = Task {
            await refreshDraftPreflight()
            if preparationID == token { preparing = false; preparationTask = nil }
        }
    }
    /// Returning from Finder after cleaning up space should re-read both the sidebar capacity and the preview.
    func recheckDraftSpaceIfNeeded() {
        guard draft != nil, !preparing, !acceptingDraft else { return }
        guard let check = draftPreflight else { recheckDraftSpace(); return }
        // Re-reading is only useful when the last result was stale: space ran out or the check itself failed.
        let spaceBlocked = check.spaceShortfall > 0 || check.blockers.contains { $0.contains("可用空间不足") || $0.contains("无法确定可用容量") }
        if spaceBlocked || check.blockers.contains(where: { $0.hasPrefix("空间与路径检查失败") }) {
            recheckDraftSpace()
        }
    }
    func refreshDiskCapacity() {
        for workspace in registry.workspaces {
            workspace.left.refreshFreeSpace()
            workspace.right?.refreshFreeSpace()
        }
    }
    /// Opens the Trash for the volume that actually holds the destination; external volumes use their own Trash.
    func openTrash(for destination: URL?) {
        if let destination,
           let volumeRoot = try? destination.resourceValues(forKeys: [.volumeURLKey]).volume,
           volumeRoot.standardizedFileURL.path != "/" {
            let volumeTrash = volumeRoot.appendingPathComponent(".Trashes").appendingPathComponent(String(getuid()))
            NSWorkspace.shared.open(FileManager.default.fileExists(atPath: volumeTrash.path) ? volumeTrash : volumeRoot)
            return
        }
        NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash"))
    }
    func releaseReservedTasks(_ tasks: [ReservedTask]) {
        guard let queue, !preparing, !acceptingDraft else { return }
        let releasable = tasks.filter { $0.state == .paused || $0.state == .needsAttention }
        guard !releasable.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = "取消这些未完成任务，释放空间预留？"
        alert.informativeText = "已复制的文件会保留，不会被删除；任务改为已取消，之后仍可重新开始或重新扫描。\n\n"
            + releasable.map { "- \($0.name)（\($0.state.label)，预留 \(ByteCountFormatter.string(fromByteCount: $0.bytes, countStyle: .file))）" }.joined(separator: "\n")
        alert.addButton(withTitle: "取消这些任务")
        alert.addButton(withTitle: "返回")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task {
            for task in releasable { try? await queue.cancel(id: task.id) }
            self.recheckDraftSpace()
        }
    }
    func excludeUnsupportedFromDraft() {
        guard draft != nil, !preparing, !acceptingDraft else { return }
        do {
            let candidates = try draftJobs.map { job -> TransferJob in var value = job; try value.excludeUnsupportedEntries(); return value }
            draft = candidates.first; additionalDrafts = Array(candidates.dropFirst()); draftChecks = [:]; draftPreflight = nil; preparing = true
            let token = UUID(); preparationID = token
            preparationTask = Task {
                await refreshDraftPreflight()
                if token == preparationID { preparing = false; preparationTask = nil }
            }
        } catch { self.error = FileErrorMessage.describe(error) }
    }
    func changeDraftDestination(jobID: UUID? = nil) {
        guard draft != nil, !preparing, !acceptingDraft else { return }
        chooseFolder(message: "选择新的目标文件夹。随后会重新检查路径与容量。", createDirectories: true) { [weak self] url in
            guard let self, self.draft != nil, !self.preparing, !self.acceptingDraft else { return }
            guard let url else {
                // Cancelling the panel must not leave a preview without any check.
                if self.draftPreflight == nil { self.recheckDraftSpace() }
                return
            }
            self.retargetDraft(to: url, jobID: jobID)
        }
    }
    func retargetDraft(to url: URL, jobID: UUID? = nil) {
        guard draft != nil, !preparing, !acceptingDraft else { return }
        let candidates = draftJobs
        let token = UUID(); preparationID = token; preparing = true; draftPreflight = nil
        preparationTask = Task {
            do {
                var updated: [TransferJob] = []
                for candidate in candidates {
                    updated.append(jobID == nil || candidate.id == jobID ? try await TransferActions().retarget(job: candidate, destination: url) : candidate)
                }
                guard token == preparationID, !Task.isCancelled else { return }
                draft = updated.first; additionalDrafts = Array(updated.dropFirst()); await refreshDraftPreflight()
            } catch {
                if token == preparationID {
                    self.error = FileErrorMessage.describe(error)
                    self.draftPreflight = .failure("目标未更新，空间与路径检查没有完成：\(FileErrorMessage.describe(error))")
                }
            }
            if token == preparationID { preparing = false; preparationTask = nil }
        }
    }
    func acceptDraft(start: Bool) {
        guard !preparing, !acceptingDraft, let candidate = draft, draftPreflight?.canStart == true, let queue else { return }
        acceptingDraft = true
        let candidates = draftJobs
        Task {
            defer { acceptingDraft = false }
            do {
                if snapshot.jobs.contains(where: { $0.id == candidate.id }) { try await queue.replacePending(candidate) }
                else { try await queue.enqueueValidatedBatch(candidates) }
                if let id = draftCopyBatchID {
                    copiedBatches.removeAll { $0.id == id }
                    if selectedCopyBatchID == id || selectedCopyBatchID == nil { selectedCopyBatchID = copiedBatches.last?.id }
                    draftCopyBatchID = nil; updateShelfStatistics()
                }
                draft = nil; additionalDrafts = []; draftChecks = [:]; draftPreflight = nil; queueExpanded = true
                if start { startJobs(candidates.map(\.id)) }
            } catch { self.error = FileErrorMessage.describe(error) }
        }
    }
    func resumeJob(_ job: TransferJob, skipVerified: Bool) {
        guard let queue else { return }
        guard !hasDraftActivity else { error = "请先完成或取消当前拷贝预览。"; return }
        Task { do { try await queue.start(ids: [job.id], skipVerified: skipVerified) } catch { self.error = FileErrorMessage.describe(error) } }
    }
    func finishJobNow(_ job: TransferJob) {
        guard let queue else { return }
        guard !hasDraftActivity else { error = "请先完成或取消当前拷贝预览。"; return }
        let alert = NSAlert()
        alert.messageText = "沿用上次校验记录完成？"
        alert.informativeText = "第一次复制时已经逐个读回并完整校验过；这次只是不再重新核对目标盘上已有的文件，直接按记录完成。只有你怀疑硬盘被拔插或文件被改动过时，才需要之后再用「复核」做二次确认——它是可选的保险，不是必须步骤。"
        alert.addButton(withTitle: "沿用记录完成")
        alert.addButton(withTitle: "返回")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task { do { try await queue.finishOnly(id: job.id) } catch { self.error = FileErrorMessage.describe(error) } }
    }
    func quickCheckJob(_ job: TransferJob) {
        guard let queue else { return }
        guard !hasDraftActivity else { error = "请先完成或取消当前拷贝预览。"; return }
        Task { do { try await queue.quickCheck(id: job.id) } catch { self.error = FileErrorMessage.describe(error) } }
    }
    func reverifyJob(_ job: TransferJob) {
        guard let queue else { return }
        guard !hasDraftActivity else { error = "请先完成或取消当前拷贝预览。"; return }
        Task { do { try await queue.reverify(id: job.id) } catch { self.error = FileErrorMessage.describe(error) } }
    }
    func setJobAlgorithm(_ job: TransferJob, _ algorithm: HashAlgorithm) {
        guard let queue else { return }
        Task { do { try await queue.setAlgorithm(id: job.id, algorithm: algorithm) } catch { self.error = FileErrorMessage.describe(error) } }
    }
    func setDraftAlgorithm(_ algorithm: HashAlgorithm) {
        guard draft != nil, !acceptingDraft else { return }
        draft?.algorithm = algorithm
        for index in additionalDrafts.indices { additionalDrafts[index].algorithm = algorithm }
    }
    func resolveConflicts(_ job: TransferJob) {
        guard let queue, !hasDraftActivity else { return }
        let alert = NSAlert()
        alert.messageText = "忽略同名冲突并完成这个任务？"
        alert.informativeText = "同名文件的内容不同，App 一直不会覆盖它们。忽略后这些文件会记为“未复制、未校验”，目标里的原文件保持不变；任务会标记为完成。\n\n建议先确认目标里的同名文件确实是你要保留的版本。"
        alert.addButton(withTitle: "忽略冲突并完成")
        alert.addButton(withTitle: "返回")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task { do { try await queue.resolveConflicts(id: job.id) } catch { self.error = FileErrorMessage.describe(error) } }
    }
    func startJobs(_ ids: [UUID], skipVerified: Bool = false) {
        guard let queue else { return }
        let fresh = ids.filter { !startingJobIDs.contains($0) }
        guard !fresh.isEmpty else { return }
        startingJobIDs.formUnion(fresh); sessionsStarted.formUnion(fresh); queueExpanded = true
        if Bundle.main.bundleIdentifier == "local.copycard.app" { notifications.requestPermission() }
        Task {
            do { try await queue.start(ids: fresh, skipVerified: skipVerified) } catch { self.error = FileErrorMessage.describe(error) }
            // Apply every pause/cancel requested while start was still running; a slow store sync gives
            // the user several seconds to click, so one pass can lose a later click.
            while true {
                var handled = false
                for id in fresh {
                    guard let action = pendingStartInterruptions[id] else { continue }
                    do {
                        if action == .cancelled { try await queue.cancel(id: id) }
                        else { try await queue.pause(id: id) }
                        pendingStartInterruptions[id] = nil; handled = true
                    } catch {
                        pendingStartInterruptions[id] = nil
                        self.error = FileErrorMessage.describe(error)
                    }
                }
                if !handled { break }
            }
            startingJobIDs.subtract(fresh)
            for id in fresh { pendingStartInterruptions[id] = nil }
        }
    }
    func pauseJob(_ id: UUID) {
        if startingJobIDs.contains(id) { if pendingStartInterruptions[id] != .cancelled { pendingStartInterruptions[id] = .paused }; return }
        perform { try await $0.pause(id: id) }
    }
    func cancelJob(_ id: UUID) {
        if startingJobIDs.contains(id) { pendingStartInterruptions[id] = .cancelled; return }
        perform { try await $0.cancel(id: id) }
    }
    func rescanAndContinue(_ job: TransferJob) {
        guard let queue, !hasDraftActivity else { error = "请先完成当前预览，再重新扫描任务。"; return }
        let token = UUID(); preparationID = token; preparationLabel = "正在重新扫描来源，尚未修改任务…"; preparing = true
        preparationTask = Task {
            defer { if preparationID == token { preparing = false; preparationTask = nil } }
            do {
                let scanned = try await Task.detached { try ManifestBuilder().build(job.manifest.selections) }.value
                guard preparationID == token, !Task.isCancelled else { return }
                let plan = try RescanPlan(job: job, scanned: scanned)
                let alert = NSAlert()
                alert.messageText = "重新扫描完成"
                alert.informativeText = "新增 \(plan.added.count) 项，已删除 \(plan.removed.count) 项，已变化 \(plan.changed.count) 项。\n继续后会重新核验已有文件，不覆盖不同的同名文件；已删除来源不再包含在本次范围。变化文件的旧临时数据会保留，但不会自动续用。"
                let groups: [(String, [String])] = [("新增", plan.added), ("删除", plan.removed), ("变化", plan.changed)]
                let details = groups.map { label, paths in "\(label)（\(paths.count) 项）\n" + (paths.isEmpty ? "无" : paths.joined(separator: "\n")) }.joined(separator: "\n\n")
                let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 520, height: 200))
                let textView = NSTextView(frame: scroll.bounds); textView.string = details; textView.isEditable = false
                textView.isVerticallyResizable = true; textView.maxSize = NSSize(width: 520, height: CGFloat.greatestFiniteMagnitude)
                textView.textContainer?.containerSize = NSSize(width: 520, height: CGFloat.greatestFiniteMagnitude)
                textView.textContainer?.widthTracksTextView = true; textView.sizeToFit()
                scroll.documentView = textView; scroll.hasVerticalScroller = true; alert.accessoryView = scroll
                alert.addButton(withTitle: "继续拷贝并校验"); alert.addButton(withTitle: "取消")
                guard alert.runModal() == .alertFirstButtonReturn, preparationID == token, !Task.isCancelled else { return }
                acceptingDraft = true
                defer { acceptingDraft = false }
                try await queue.applyRescan(id: job.id, plan: plan)
                guard preparationID == token, !Task.isCancelled else { return }
                startJobs([job.id]); queueExpanded = true
            } catch { if preparationID == token { self.error = "重新扫描未完成：\(FileErrorMessage.describe(error))" } }
        }
    }
    func excludeProblem(job: TransferJob, entry: ManifestEntry) {
        let alert = NSAlert(); alert.messageText = "排除此文件？"
        alert.informativeText = "\(entry.relativePath)\n\n此文件不会在本次任务中复制或校验；来源和目标文件都不会被删除。报告将明确记录此排除项，任务需重新开始核验其他文件。"
        alert.addButton(withTitle: "排除此文件"); alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        perform { try await $0.excludeProblem(jobID: job.id, entryID: entry.id) }
    }
    func perform(_ operation: @escaping (TransferQueue) async throws -> Void) {
        guard let queue else { return }
        Task { do { try await operation(queue) } catch { self.error = FileErrorMessage.describe(error) } }
    }
    func reviewDestination(_ job: TransferJob) {
        guard beginDestinationReview(job) else { return }
        changeDraftDestination()
    }
    @discardableResult func beginDestinationReview(_ job: TransferJob) -> Bool {
        guard !hasDraftActivity else { error = "请先确认或取消当前拷贝预览。"; return false }
        draftCopyBatchID = nil
        draft = job; additionalDrafts = []; draftChecks = [:]; draftPreflight = nil
        return true
    }
    func eject(_ url: URL) {
        Task { do { try await VolumeActions.eject(url, jobs: snapshot.jobs) } catch { self.error = FileErrorMessage.describe(error) } }
    }
}
