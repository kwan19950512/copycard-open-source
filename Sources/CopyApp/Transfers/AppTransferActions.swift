import AppKit
import CopyCore

extension AppModel {
    func copySelection(_ browser: BrowserModel, pasteboard: NSPasteboard = .general) {
        guard !browser.selected.isEmpty else { return }
        let sources = browser.selected.sorted { $0.path < $1.path }
        pasteboard.clearContents()
        if pasteboard.writeObjects(sources.map { $0 as NSURL }) {
            copiedSources = sources; copiedPasteboardChange = pasteboard.changeCount
        }
    }
    func clearCopiedSelection(pasteboard: NSPasteboard = .general) {
        if pasteboard.changeCount == copiedPasteboardChange { pasteboard.clearContents() }
        copiedSources = []; copiedPasteboardChange = -1
    }
    func refreshClipboardSelection() {
        if NSPasteboard.general.changeCount != copiedPasteboardChange { copiedSources = [] }
    }
    func cancelDraft() {
        guard !acceptingDraft else { return }
        preparationID = UUID(); preparationTask?.cancel(); preparationTask = nil
        draft = nil; draftPreflight = nil; preparing = false
    }
    func paste(into destination: URL) {
        let urls = (NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        guard !urls.isEmpty else { error = "剪贴板里没有文件，请先选择文件并复制"; return }
        prepare(sources: urls, destination: destination)
    }
    func prepare(sources: [URL], destination: URL) {
        guard !hasDraftActivity else { error = "已有一项拷贝预览，请先确认或取消，不会替换它。"; return }
        queueExpanded = false
        let token = UUID(); preparationID = token; preparing = true; draft = nil; draftPreflight = nil
        preparationTask = Task {
            do {
                let algorithm = HashAlgorithm(rawValue: UserDefaults.standard.string(forKey: "hashAlgorithm") ?? "") ?? .xxh64
                let candidate = try await TransferActions().prepare(sources: sources, destination: destination, algorithm: algorithm)
                guard token == preparationID, !Task.isCancelled else { return }
                draft = candidate; await refreshDraftPreflight()
            } catch { if token == preparationID { self.error = error.localizedDescription } }
            if token == preparationID { preparing = false; preparationTask = nil }
        }
    }
    func refreshDraftPreflight() async {
        guard let candidate = draft else { return }
        let jobs = snapshot.jobs
        do {
            let check = try await Task.detached {
                let reserved = try Preflight.reservedBytes(jobs: jobs, volumeID: candidate.destinationVolume.id, excluding: candidate.id)
                return try Preflight().check(manifest: candidate.manifest, destination: candidate.destination, reservedBytes: reserved)
            }.value
            if draft?.id == candidate.id && draft?.destination == candidate.destination && draft?.manifest.entries.map(\.id) == candidate.manifest.entries.map(\.id) { draftPreflight = check }
        } catch { if draft?.id == candidate.id { self.error = error.localizedDescription } }
    }
    func excludeUnsupportedFromDraft() {
        guard var candidate = draft, !preparing, !acceptingDraft else { return }
        do {
            try candidate.excludeUnsupportedEntries()
            draft = candidate; draftPreflight = nil; preparing = true
            let token = UUID(); preparationID = token
            preparationTask = Task {
                await refreshDraftPreflight()
                if token == preparationID { preparing = false; preparationTask = nil }
            }
        } catch { self.error = error.localizedDescription }
    }
    func changeDraftDestination() {
        guard draft != nil, !preparing, !acceptingDraft else { return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            retargetDraft(to: url)
        }
    }
    func retargetDraft(to url: URL) {
        guard let candidate = draft, !preparing, !acceptingDraft else { return }
        let token = UUID(); preparationID = token; preparing = true; draftPreflight = nil
        preparationTask = Task {
            do {
                let updated = try await TransferActions().retarget(job: candidate, destination: url)
                guard token == preparationID, !Task.isCancelled else { return }
                draft = updated; await refreshDraftPreflight()
            } catch { if token == preparationID { self.error = error.localizedDescription } }
            if token == preparationID { preparing = false; preparationTask = nil }
        }
    }
    func acceptDraft(start: Bool) {
        guard !preparing, !acceptingDraft, let candidate = draft, draftPreflight?.canStart == true, let queue else { return }
        acceptingDraft = true
        Task {
            defer { acceptingDraft = false }
            do {
                if snapshot.jobs.contains(where: { $0.id == candidate.id }) { try await queue.replacePending(candidate) }
                else { try await queue.enqueue(candidate) }
                draft = nil; draftPreflight = nil; queueExpanded = true
                if start { startJobs([candidate.id]) }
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
        draft = job; draftPreflight = nil; changeDraftDestination()
    }
    func eject(_ url: URL) {
        Task { do { try await VolumeActions.eject(url, jobs: snapshot.jobs) } catch { self.error = error.localizedDescription } }
    }
}
