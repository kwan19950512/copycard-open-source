import AppKit
import CopyCore

extension AppModel {
    func copySelection(_ browser: BrowserModel) {
        guard !browser.selected.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(browser.selected.map { $0 as NSURL })
    }
    func paste(into destination: URL) {
        let urls = (NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        guard !urls.isEmpty else { error = "剪贴板里没有文件，请先选择文件并复制"; return }
        prepare(sources: urls, destination: destination)
    }
    func prepare(sources: [URL], destination: URL) {
        let token = UUID(); preparationID = token; preparing = true; draft = nil; draftPreflight = nil
        Task {
            do {
                let algorithm = HashAlgorithm(rawValue: UserDefaults.standard.string(forKey: "hashAlgorithm") ?? "") ?? .xxh64
                let candidate = try await TransferActions().prepare(sources: sources, destination: destination, algorithm: algorithm)
                guard token == preparationID else { return }
                draft = candidate; await refreshDraftPreflight()
            } catch { if token == preparationID { self.error = error.localizedDescription } }
            if token == preparationID { preparing = false }
        }
    }
    func refreshDraftPreflight() async {
        guard let candidate = draft else { return }
        let reserved = snapshot.jobs.filter { $0.id != candidate.id && $0.destinationVolume.id == candidate.destinationVolume.id && [.pending, .queued, .running, .paused].contains($0.state) }.reduce(Int64(0)) { $0 + $1.manifest.totalBytes }
        do {
            let check = try await Task.detached { try Preflight().check(manifest: candidate.manifest, destination: candidate.destination, reservedBytes: reserved) }.value
            if draft?.id == candidate.id && draft?.destination == candidate.destination { draftPreflight = check }
        } catch { self.error = error.localizedDescription }
    }
    func changeDraftDestination() {
        guard let candidate = draft else { return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            draftPreflight = nil
            Task {
                do { draft = try await TransferActions().retarget(job: candidate, destination: url); await refreshDraftPreflight() }
                catch { self.error = error.localizedDescription }
            }
        }
    }
    func acceptDraft(start: Bool) {
        guard let candidate = draft, draftPreflight?.canStart == true, let queue else { return }
        Task {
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
        draft = job; draftPreflight = nil; changeDraftDestination()
    }
    func eject(_ url: URL) {
        Task { do { try await VolumeActions.eject(url, jobs: snapshot.jobs) } catch { self.error = error.localizedDescription } }
    }
}
