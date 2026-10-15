import AppKit
import CopyCore

extension AppModel {
    func copySelection(_ browser: BrowserModel, pasteboard: NSPasteboard = .general) {
        guard !browser.selected.isEmpty, !acceptingDraft else { return }
        appendCopiedSources(Array(browser.selected))
        pasteboard.clearContents()
        if pasteboard.writeObjects(copiedSources.map { $0 as NSURL }) { copiedPasteboardChange = pasteboard.changeCount }
    }
    func appendCopiedSources(_ urls: [URL]) {
        guard !acceptingDraft else { return }
        var result = copiedSources
        for url in urls.map(\.standardizedFileURL).sorted(by: { $0.path < $1.path }) {
            if result.contains(where: { PathSafety.contains($0, url) }) { continue }
            result.removeAll { PathSafety.contains(url, $0) }; result.append(url)
        }
        guard result != copiedSources else { return }
        cancelDraft(); copiedSources = result; updateShelfStatistics()
    }
    func removeCopiedSource(_ url: URL) {
        guard !acceptingDraft else { return }
        cancelDraft(); copiedSources.removeAll { $0 == url }; updateShelfStatistics()
    }
    private func updateShelfStatistics() {
        let urls = copiedSources, token = UUID(); shelfStatisticsID = token
        copiedBytes = urls.isEmpty ? 0 : nil; copiedStatisticsFailed = false
        guard !urls.isEmpty else { return }
        Task {
            let bytes = try? await Task.detached { try ManifestBuilder().build(urls.map { SourceSelection(root: $0) }).totalBytes }.value
            if shelfStatisticsID == token { copiedBytes = bytes; copiedStatisticsFailed = bytes == nil }
        }
    }
    func clearCopiedSelection(pasteboard: NSPasteboard = .general) {
        guard !acceptingDraft else { return }
        cancelDraft()
        if pasteboard.changeCount == copiedPasteboardChange { pasteboard.clearContents() }
        copiedSources = []; copiedPasteboardChange = -1; updateShelfStatistics()
    }
    func refreshClipboardSelection() {
        // App-owned multi-card shelf is independent of unrelated system clipboard changes.
    }
    func cancelDraft() {
        guard !acceptingDraft else { return }
        preparationID = UUID(); preparationTask?.cancel(); preparationTask = nil
        draft = nil; additionalDrafts = []; draftChecks = [:]; preflightID = UUID(); draftPreflight = nil; preparing = false
    }
    func paste(into destination: URL) {
        let urls = copiedSources.isEmpty ? ((NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []) : copiedSources
        guard !urls.isEmpty else { error = "剪贴板里没有文件，请先选择文件并复制"; return }
        prepare(sources: urls, destination: destination)
    }
    func prepare(sources: [URL], destination: URL) {
        guard !hasDraftActivity else { error = "已有一项拷贝预览，请先确认或取消，不会替换它。"; return }
        queueExpanded = false
        let token = UUID(); preparationID = token; preparing = true; draft = nil; additionalDrafts = []; draftChecks = [:]; draftPreflight = nil
        preparationTask = Task {
            do {
                let algorithm = HashAlgorithm(rawValue: UserDefaults.standard.string(forKey: "hashAlgorithm") ?? "") ?? .xxh64
                let candidates = try await TransferActions().prepareBatch(sources: sources, destination: destination, algorithm: algorithm)
                guard token == preparationID, !Task.isCancelled else { return }
                draft = candidates.first; additionalDrafts = Array(candidates.dropFirst()); await refreshDraftPreflight()
            } catch { if token == preparationID { self.error = error.localizedDescription } }
            if token == preparationID { preparing = false; preparationTask = nil }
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
                    let reserved = try Preflight.reservedBytes(jobs: jobs.filter { job in !candidates.contains { $0.id == job.id } }, volumeID: first.destinationVolume.id)
                    var check = try Preflight().check(manifest: manifest, destination: destination, reservedBytes: reserved)
                    // Different target folders on the same volume still share available bytes.
                    let siblingBytes = try groups.filter { $0.key != destination && $0.value[0].destinationVolume.id == first.destinationVolume.id }.values.flatMap { $0 }.reduce(Int64(0)) { total, job in
                        let bytes = try Preflight.remainingWriteBytes(manifest: job.manifest, destination: job.destination)
                        let (sum, overflow) = total.addingReportingOverflow(bytes)
                        guard !overflow else { throw CopyProblem.invalid("批次容量超出可计算范围") }; return sum
                    }
                    let (allReserved, overflow) = reserved.addingReportingOverflow(siblingBytes)
                    guard !overflow else { throw CopyProblem.invalid("批次容量超出可计算范围") }
                    if siblingBytes > 0 { check = try Preflight().check(manifest: manifest, destination: destination, reservedBytes: allReserved) }
                    output[destination] = check
                }
                return output
            }.value
            guard preflightID == token, draftJobs.map(\.id) == candidates.map(\.id) else { return }
            draftChecks = checks
            var combined = checks.values.first!
            combined.blockers = checks.values.flatMap(\.blockers); combined.conflicts = checks.values.flatMap(\.conflicts)
            draftPreflight = combined
        } catch { if preflightID == token { draftPreflight = nil; self.error = error.localizedDescription } }
    }
    func recheckDraftSpace() {
        guard draft != nil, !preparing, !acceptingDraft else { return }
        preparing = true; draftPreflight = nil; draftChecks = [:]
        let token = UUID(); preparationID = token
        preparationTask = Task {
            await refreshDraftPreflight()
            if preparationID == token { preparing = false; preparationTask = nil }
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
        } catch { self.error = error.localizedDescription }
    }
    func changeDraftDestination(jobID: UUID? = nil) {
        guard draft != nil, !preparing, !acceptingDraft else { return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            retargetDraft(to: url, jobID: jobID)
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
            } catch { if token == preparationID { self.error = error.localizedDescription } }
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
                else { try await queue.enqueueBatch(candidates) }
                draft = nil; additionalDrafts = []; draftChecks = [:]; draftPreflight = nil; queueExpanded = true
                if start { startJobs(candidates.map(\.id)) }
            } catch { self.error = error.localizedDescription }
        }
    }
    func startJobs(_ ids: [UUID]) {
        guard let queue else { return }; sessionsStarted.formUnion(ids)
        if Bundle.main.bundleIdentifier == "local.copycard.app" { notifications.requestPermission() }
        Task { do { try await queue.start(ids: ids) } catch { self.error = error.localizedDescription } }
    }
    func perform(_ operation: @escaping (TransferQueue) async throws -> Void) {
        guard let queue else { return }
        Task { do { try await operation(queue) } catch { self.error = error.localizedDescription } }
    }
    func reviewDestination(_ job: TransferJob) {
        guard !hasDraftActivity else { error = "请先确认或取消当前拷贝预览。"; return }
        queueExpanded = false
        draft = job; additionalDrafts = []; draftChecks = [:]; draftPreflight = nil; changeDraftDestination()
    }
    func eject(_ url: URL) {
        Task { do { try await VolumeActions.eject(url, jobs: snapshot.jobs) } catch { self.error = error.localizedDescription } }
    }
}
