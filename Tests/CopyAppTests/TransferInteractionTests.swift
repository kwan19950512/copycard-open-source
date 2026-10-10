import XCTest
import AppKit
import CopyCore
@testable import CopyApp

final class TransferInteractionTests: XCTestCase {
    @MainActor func testExplicitExclusionRefreshesPreviewWithoutCopyingAnything() async throws {
        let (root, source, target) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let outside = root.appendingPathComponent("outside.command")
        try Data("generated".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(at: source.deletingLastPathComponent().appendingPathComponent("link.command"), withDestinationURL: outside)
        let app = AppModel(storage: root.appendingPathComponent("state"))
        app.prepare(sources: [source.deletingLastPathComponent()], destination: target)
        await app.preparationTask?.value
        XCTAssertEqual(app.draftPreflight?.canStart, false)
        app.excludeUnsupportedFromDraft(); await app.preparationTask?.value
        XCTAssertEqual(app.draftPreflight?.canStart, true)
        XCTAssertEqual(app.draft?.excludedCount, 1)
        XCTAssertEqual(app.draft?.manifest.fileCount, 1)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: target.path).isEmpty)
        app.cancelDraft(); XCTAssertNil(app.draft)
    }
    private func fixture() throws -> (URL, URL, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("CopyAppTests-" + UUID().uuidString)
        let source = root.appendingPathComponent("card/clip.mp4")
        let target = root.appendingPathComponent("target")
        try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try Data("abc".utf8).write(to: source)
        return (root, source, target)
    }
    func testPasteCreatesPendingJob() async throws {
        let (root, source, target) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let job = try await TransferActions().prepare(sources: [source], destination: target)
        XCTAssertEqual(job.state, .pending); XCTAssertEqual(job.manifest.totalBytes, 3)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: target.path).isEmpty)
    }
    func testPreparingNeverMovesSource() async throws {
        let (root, source, target) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        _ = try await TransferActions().prepare(sources: [source], destination: target)
        XCTAssertEqual(try String(contentsOf: source), "abc")
    }
    @MainActor func testCancelPreparationCannotRestorePreview() async throws {
        let (root, source, target) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let app = AppModel(storage: root.appendingPathComponent("state"))
        app.prepare(sources: [source], destination: target)
        let task = app.preparationTask
        app.cancelDraft()
        await task?.value
        XCTAssertNil(app.draft); XCTAssertNil(app.draftPreflight); XCTAssertFalse(app.preparing)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: target.path).isEmpty)
        let snapshot = await app.queue!.snapshot()
        XCTAssertTrue(snapshot.jobs.isEmpty)
    }
    @MainActor func testNewPreparationDoesNotReplaceCurrentPreview() async throws {
        let (root, source, target) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let app = AppModel(storage: root.appendingPathComponent("state"))
        app.queueExpanded = true
        app.prepare(sources: [source], destination: target)
        XCTAssertFalse(app.queueExpanded, "Do not crowd the browser with both preview and expanded history")
        await app.preparationTask?.value
        let id = try XCTUnwrap(app.draft?.id)
        app.prepare(sources: [source], destination: root)
        await app.preparationTask?.value
        XCTAssertEqual(app.draft?.id, id); XCTAssertEqual(app.draft?.destination, target)
        XCTAssertNotNil(app.error)
        app.cancelDraft()
        XCTAssertNil(app.draft)
    }
    @MainActor func testCancelRetargetCannotRestorePreviewOrChangeQueuedJob() async throws {
        let (root, source, target) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let app = AppModel(storage: root.appendingPathComponent("state"))
        let job = try await TransferActions().prepare(sources: [source], destination: target)
        try await app.queue!.enqueue(job)
        app.draft = job
        app.retargetDraft(to: root.appendingPathComponent("other"))
        let task = app.preparationTask
        app.cancelDraft(); await task?.value
        XCTAssertNil(app.draft)
        let saved = await app.queue!.snapshot()
        XCTAssertEqual(saved.jobs.first?.destination, target)
    }
    @MainActor func testCopiedSelectionSurvivesNavigation() async throws {
        let (root, source, target) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let app = AppModel(storage: root.appendingPathComponent("state"))
        let browser = BrowserModel(location: source.deletingLastPathComponent())
        browser.selected = [source]
        let pasteboard = NSPasteboard.withUniqueName()
        app.copySelection(browser, pasteboard: pasteboard)
        browser.navigate(target)
        XCTAssertEqual(app.copiedSources, [source]); XCTAssertTrue(browser.selected.isEmpty)
        app.clearCopiedSelection(pasteboard: pasteboard)
        XCTAssertTrue(app.copiedSources.isEmpty)
    }
    func testSameLocationPasteRejectedBeforePreview() async throws {
        let (root, source, _) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        do {
            _ = try await TransferActions().prepare(sources: [source], destination: source.deletingLastPathComponent())
            XCTFail("Pasting onto itself must not create a draft")
        } catch { XCTAssertTrue(error.localizedDescription.contains("原位置")) }
    }
    func testBatchConflictRetargetPreservesRelativePaths() async throws {
        let (root, source, target) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let job = try await TransferActions().prepare(sources: [source.deletingLastPathComponent()], destination: target)
        let new = try await TransferActions().retarget(job: job, destination: root.appendingPathComponent("new-target"))
        XCTAssertEqual(new.manifest.entries.map(\.relativePath), ["card", "card/clip.mp4"])
        XCTAssertEqual(new.destination.lastPathComponent, "new-target"); XCTAssertEqual(new.state, .pending)
    }
    @MainActor func testNewWindowObservesSameProgress() async throws {
        let (root, source, target) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let app = AppModel(storage: root.appendingPathComponent("state"))
        let queue = try XCTUnwrap(app.queue)
        let job = try await TransferActions().prepare(sources: [source], destination: target)
        try await queue.enqueue(job)
        let a = app.registry.create(location: target); let b = app.registry.create(location: target)
        for _ in 0..<100 where app.snapshot.jobs.isEmpty { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertEqual(app.snapshot.jobs.map(\.id), [job.id])
        XCTAssertFalse(a.left === b.left)
    }
    @MainActor func testCloseWindowKeepsTransfer() {
        XCTAssertFalse(AppDelegate().applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared))
    }
    func testQuitWaitsForCheckpoint() async throws {
        let (root, source, target) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let store = JobStore(directory: root.appendingPathComponent("state"))
        let queue = try TransferQueue(store: store)
        let job = try await TransferActions().prepare(sources: [source], destination: target)
        try await queue.enqueue(job); try await queue.start(ids: [job.id]); try await queue.pauseAllAndWait()
        let restored = try store.load()
        XCTAssertNotEqual(restored.first?.state, .running)
        XCTAssertNotEqual(restored.first?.state, .queued)
    }
}
